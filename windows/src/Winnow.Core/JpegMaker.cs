using System.Buffers.Binary;
namespace Winnow.Core;

/// <summary>What Copy to Folder puts in the destination: the files as shot, or a JPG of each photo.</summary>
public abstract record CopyFormat
{
    private CopyFormat() { }
    public sealed record OriginalFiles : CopyFormat;
    /// <param name="LongEdge">Pixels on the longer side; null for the photo's own size.</param>
    public sealed record Jpeg(int? LongEdge) : CopyFormat;

    public static readonly CopyFormat Originals = new OriginalFiles();

    /// <summary>The sizes on offer. 0 is the photo's own size, which is also how it is saved in the settings.</summary>
    public static readonly IReadOnlyList<int> Edges = new[] { 1080, 2048, 3000, 4096, 0 };
    public const int DefaultEdge = 2048;

    /// <summary>A saved size that is no longer offered (or was edited by hand) falls back to the default.</summary>
    public static int KnownEdge(int edge) => Edges.Contains(edge) ? edge : DefaultEdge;

    public static CopyFormat From(bool asJpeg, int edge) =>
        !asJpeg ? Originals : new Jpeg(KnownEdge(edge) is var e && e == 0 ? null : e);

    public static string EdgeName(int edge) => edge == 0 ? "Full" : edge.ToString(System.Globalization.CultureInfo.InvariantCulture);

    /// <summary>Said in the dialog before any JPG is made from a RAW.</summary>
    public const string RawNote =
        "Winnow can't develop RAW files on Windows. Each JPG is made from the JPG your camera saved beside the RAW, or else "
        + "from the preview picture inside it. A RAW without a big enough one comes out smaller than the size you pick.";

    /// <summary>One line on what a size is good for.</summary>
    public static string EdgeDetail(int edge) => edge switch
    {
        0 => "As large as each photo is.",
        1080 => "1080 pixels on the long side. Quick to make and small to send.",
        2048 => "2048 pixels on the long side. Good for messages and posting.",
        3000 => "3000 pixels on the long side. Good for small prints.",
        _ => $"{EdgeName(edge)} pixels on the long side. Sharp on a 4K screen.",
    };
}

/// <summary>How to turn one stored picture into the pixels of the finished JPG. All sizes are upright.
/// The steps: decode, turn by <paramref name="Orientation"/>, scale the whole picture to
/// <paramref name="ScaledWidth"/> x <paramref name="ScaledHeight"/>, then keep the middle
/// <paramref name="Width"/> x <paramref name="Height"/> (the same, unless the camera added black bars).</summary>
/// <param name="Orientation">EXIF orientation of the stored pixels, 1 to 8.</param>
/// <param name="AdobeRgb">The colors are Adobe RGB, unless the picture carries a color profile of its own.</param>
public readonly record struct JpegPlan(int Orientation, int ScaledWidth, int ScaledHeight, int Width, int Height, bool AdobeRgb);

/// <summary>The picture work Winnow.Core can't do by itself. The app does it with Windows imaging; tests use a fake.</summary>
public interface IJpegRenderer
{
    /// <summary>Pixel size as stored, or null when the bytes are not a picture this PC can open.</summary>
    (int Width, int Height)? Measure(byte[] image);

    /// <summary>A finished JPEG in sRGB, following <paramref name="plan"/>; null when it can't be made.
    /// Capture details are added afterwards.</summary>
    byte[]? Render(byte[] image, JpegPlan plan);
}

/// <summary>Makes a sized JPG of a photo. Winnow can't develop RAW files on Windows, so for a RAW the picture comes from
/// the JPG the camera saved beside it, else from the largest preview inside it, and may be smaller than asked.</summary>
internal static class JpegMaker
{
    /// <param name="IsSmaller">Fewer pixels than asked for, although the photo itself has them (or may have them).</param>
    internal sealed record Made(byte[] Data, bool IsSmaller);

    private sealed record Picture(byte[] Bytes, int StoredWidth, int StoredHeight, int Orientation, bool AdobeRgb)
    {
        private bool Turned => Orientation is >= 5 and <= 8;
        public int Width => Turned ? StoredHeight : StoredWidth;
        public int Height => Turned ? StoredWidth : StoredHeight;
        public long Area => (long)Width * Height;
    }

    /// <summary>Null when no picture can be made. Throws when the photo itself can't be read.</summary>
    public static Made? Make(Photo photo, int? longEdge, IJpegRenderer renderer)
    {
        int asked = longEdge ?? int.MaxValue;
        if (!photo.IsRaw)
        {
            var bytes = File.ReadAllBytes(photo.Path);
            if (Open(photo.Path, bytes, renderer, mustBeWhole: false) is not { } own) return null;
            return Render(own, (own.Width, own.Height), Math.Min(asked, Math.Max(own.Width, own.Height)),
                          ExifCopy.From(bytes, bytes.Length), renderer);
        }

        var details = ExifCopy.FromFile(photo.Path);
        // A Fujifilm RAF has no size of its own to read here: what looks like it belongs to the JPEG inside.
        var size = FileKinds.Ext(photo.Path).Equals("raf", StringComparison.OrdinalIgnoreCase)
            ? (0, 0) : ExifReader.Read(photo.Path)?.Size ?? (0, 0);
        int Wanted() => size.Item1 > 0 && size.Item2 > 0 ? Math.Min(asked, Math.Max(size.Item1, size.Item2)) : asked;

        var rest = new List<Picture>();
        foreach (var picture in Pictures(photo, details, renderer))
        {
            // A JPEG larger than its RAW means the size read from the RAW is really some small preview's.
            if (Math.Max(picture.Width, picture.Height) > Math.Max(size.Item1, size.Item2) * 1.02) size = (0, 0);
            if (Matching((picture.Width, picture.Height), size) is { } shape && IsEnough(Math.Max(shape.Width, shape.Height), Wanted()))
            {
                if (Render(picture, shape, Wanted(), details, renderer) is { } made) return made;
            }
            else rest.Add(picture);
        }
        // Nothing has both the photo's shape and the size asked for: the largest there is.
        foreach (var picture in rest.OrderByDescending(p => p.Area))
        {
            var shape = Matching((picture.Width, picture.Height), size) ?? (picture.Width, picture.Height);
            if (Render(picture, shape, Wanted(), details, renderer) is { } made) return made;
        }
        return null;
    }

    /// <summary>The pictures that can stand in for a RAW, best first. Each is read only when it is needed.</summary>
    private static IEnumerable<Picture> Pictures(Photo photo, ExifCopy? details, IJpegRenderer renderer)
    {
        foreach (var pair in photo.Companions)
        {
            Picture? picture = null;
            try { picture = Open(pair, File.ReadAllBytes(pair), renderer, mustBeWhole: true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }       // the preview may still do
            if (picture is not null) yield return picture;
        }
        if (RawPreview.Extract(photo.Path) is { } preview)
            yield return new Picture(preview.Jpeg, preview.Width, preview.Height, preview.Orientation, details?.AdobeRgb ?? false);
    }

    /// <param name="mustBeWhole">Turn down a JPEG that was cut short, which would come out part gray.</param>
    private static Picture? Open(string path, byte[] bytes, IJpegRenderer renderer, bool mustBeWhole)
    {
        (int Width, int Height)? size;
        bool isJpeg = bytes.Length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
        if (isJpeg && JpegScanner.Probe(bytes, 0, out var info) == JpegScanner.Status.Ok) size = (info.Width, info.Height);
        else if (isJpeg && mustBeWhole) return null;
        else size = renderer.Measure(bytes);
        if (size is not { Width: > 0, Height: > 0 } s) return null;

        // The same rule as the loupe: Windows turns the other formats itself.
        bool turnedByUs = FileKinds.Ext(path).ToLowerInvariant() is "jpg" or "jpeg" or "tif" or "tiff";
        int orientation = turnedByUs ? ExifReader.FromBuffer(bytes, bytes.Length)?.Orientation ?? 1 : 1;
        return new Picture(bytes, s.Width, s.Height, orientation, ExifCopy.From(bytes, bytes.Length)?.AdobeRgb ?? false);
    }

    private static Made? Render(Picture picture, (int Width, int Height) shape, int wanted, ExifCopy? details, IJpegRenderer renderer)
    {
        var jpeg = renderer.Render(picture.Bytes, Plan(picture, shape, wanted));
        // Measured, never assumed, and never a broken file.
        if (jpeg is null || jpeg.Length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8
            || JpegScanner.Probe(jpeg, 0, out var info) != JpegScanner.Status.Ok) return null;
        return new Made(ExifCopy.AddTo(jpeg, details, info.Width, info.Height), !IsEnough(Math.Max(info.Width, info.Height), wanted));
    }

    private static JpegPlan Plan(Picture p, (int Width, int Height) shape, int wanted)
    {
        double scale = Math.Min(1, (double)wanted / Math.Max(shape.Width, shape.Height));               // never enlarges
        int width = Scaled(shape.Width, scale), height = Scaled(shape.Height, scale);
        return new JpegPlan(p.Orientation, Math.Max(width, Scaled(p.Width, scale)), Math.Max(height, Scaled(p.Height, scale)),
                            width, height, p.AdobeRgb);
    }

    private static int Scaled(int pixels, double scale) => Math.Max(1, (int)Math.Round(pixels * scale, MidpointRounding.AwayFromZero));

    /// <summary>Within 2% counts: cameras trim a few pixels off the edges of the JPEGs they make. When neither the size
    /// asked for nor the photo's own is known, nothing is sure to be enough.</summary>
    internal static bool IsEnough(int edge, int wanted) => wanted != int.MaxValue && edge >= wanted * 0.98;

    /// <summary>Some cameras pad the preview with thin black bars to reach a round size (1616 x 1080 for a 3:2 photo).
    /// This is the picture's size without them; null when the shape is really different, such as a 16:9 JPEG beside a
    /// 3:2 RAW.</summary>
    internal static (int Width, int Height)? Matching((int Width, int Height) picture, (int Width, int Height) photo)
    {
        if (photo.Width <= 0 || photo.Height <= 0) return picture;
        double shape = (double)photo.Width / photo.Height;
        double ratio = (double)picture.Width / picture.Height / shape;
        if (Math.Abs(ratio - 1) < 0.001) return picture;
        if (Math.Abs(ratio - 1) >= 0.02) return null;
        return ratio > 1 ? (Scaled(1, picture.Height * shape), picture.Height) : (picture.Width, Scaled(1, picture.Width / shape));
    }
}

/// <summary>Adobe RGB pixels to sRGB, for camera JPEGs that say they are Adobe RGB but carry no color profile.</summary>
public static class AdobeRgb
{
    /// <summary>A color profile is really inside this JPEG. Windows makes one up (sRGB) for an Adobe RGB photo that only
    /// says so in its EXIF, so its answer can't be trusted.</summary>
    public static bool HasColorProfile(ReadOnlySpan<byte> b)
    {
        int p = 2;
        while (p + 4 <= b.Length && b[p] == 0xFF)
        {
            byte m = b[p + 1];
            if (m == 0xFF) { p++; continue; }
            if (m is 0xDA or 0xD9) return false;                    // the picture itself: profiles come before it
            int len = BinaryPrimitives.ReadUInt16BigEndian(b.Slice(p + 2, 2));
            if (len < 2) return false;
            if (m == 0xE2 && b.Slice(p + 4).StartsWith("ICC_PROFILE\0"u8)) return true;
            p += 2 + len;
        }
        return false;
    }

    private const int Steps = 16_383;
    private static readonly double[] ToLight = Enumerable.Range(0, 256).Select(i => Math.Pow(i / 255.0, 563 / 256.0)).ToArray();
    private static readonly byte[] FromLight = Enumerable.Range(0, Steps + 1).Select(i =>
    {
        double v = (double)i / Steps;
        return (byte)Math.Round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * Math.Pow(v, 1 / 2.4) - 0.055));
    }).ToArray();

    /// <summary>Converts in place. <paramref name="bgr"/> holds 3 bytes a pixel, blue first, rows
    /// <paramref name="stride"/> bytes apart.</summary>
    public static void ToSrgb(byte[] bgr, int width, int height, int stride)
    {
        for (int y = 0; y < height; y++)
            for (int i = y * stride, end = i + width * 3; i < end; i += 3)
            {
                double b = ToLight[bgr[i]], g = ToLight[bgr[i + 1]], r = ToLight[bgr[i + 2]];
                bgr[i] = Pixel(-0.04292 * g + 1.04292 * b);
                bgr[i + 1] = Pixel(g);
                bgr[i + 2] = Pixel(1.39836 * r - 0.39836 * g);
            }
    }

    private static byte Pixel(double light) => FromLight[(int)(Math.Clamp(light, 0, 1) * Steps + 0.5)];
}
