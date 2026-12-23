using System.Buffers;
using System.Buffers.Binary;
using System.Globalization;
using System.Text;

namespace Winnow.Core;

/// <summary>Light metadata read during the background scan (sort order + real pixel size).</summary>
public readonly record struct PhotoMeta(DateTime? Captured, (int Width, int Height) Size);

/// <summary>Everything the inspector and loupe HUD show.</summary>
public sealed class ExifDetail
{
    public string? Make { get; set; }
    public string? Model { get; set; }
    public string? Lens { get; set; }
    public double? FocalLength { get; set; }
    public double? Aperture { get; set; }
    public double? Shutter { get; set; }
    public int? Iso { get; set; }
    public double? ExposureBias { get; set; }
    public DateTime? Captured { get; set; }
    /// <summary>EXIF orientation 1–8 (1 = upright).</summary>
    public int Orientation { get; set; } = 1;
    /// <summary>Pixel size as stored, before orientation is applied.</summary>
    public (int Width, int Height) StoredSize { get; set; }

    /// <summary>Pixel size as displayed (width and height swap for 90° orientations).</summary>
    public (int Width, int Height) Size =>
        Orientation is >= 5 and <= 8 ? (StoredSize.Height, StoredSize.Width) : StoredSize;

    public string? Camera
    {
        get
        {
            var parts = new[] { Make, Model }.Select(s => s?.Trim() ?? "").Where(s => s.Length > 0).ToList();
            if (parts.Count == 0) return null;
            // "SONY ILCE-7M2" reads better than "SONY SONY ILCE-7M2"
            if (parts.Count == 2 && parts[1].StartsWith(parts[0], StringComparison.OrdinalIgnoreCase)) return parts[1];
            return string.Join(' ', parts);
        }
    }

    public string? ShutterText
    {
        get
        {
            if (Shutter is not { } s || s <= 0) return null;
            if (s >= 1) return string.Create(CultureInfo.InvariantCulture, $"{Math.Round(s * 10) / 10:0.#} s");
            return $"1/{(int)Math.Round(1 / s)} s";
        }
    }

    public string? ApertureText => Aperture is { } a ? string.Create(CultureInfo.InvariantCulture, $"ƒ/{a:0.0}") : null;
    public string? FocalText => FocalLength is { } f ? string.Create(CultureInfo.InvariantCulture, $"{Math.Round(f):0} mm") : null;
    public string? IsoText => Iso is { } i ? $"ISO {i}" : null;

    public string? BiasText
    {
        get
        {
            if (ExposureBias is not { } b || Math.Abs(b) <= 0.01) return null;
            return string.Create(CultureInfo.InvariantCulture, $"{(b >= 0 ? "+" : "-")}{Math.Abs(b):0.0} EV");
        }
    }

    /// <summary>"1/250 s  ·  ƒ/2.8  ·  ISO 400  ·  50 mm"</summary>
    public string Summary => string.Join("  ·  ", new[] { ShutterText, ApertureText, IsoText, FocalText }.Where(s => s is not null));

    public PhotoMeta ToMeta() => new(Captured, Size);
}

/// <summary>A pooled read of the start of a file.</summary>
internal sealed class FileWindow : IDisposable
{
    public byte[] Buffer { get; }
    public int Length { get; }
    public long FileLength { get; }

    private FileWindow(byte[] buffer, int length, long fileLength) { Buffer = buffer; Length = length; FileLength = fileLength; }

    public static FileStream OpenStream(string path) =>
        new(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, bufferSize: 1);

    public static FileWindow Read(FileStream fs, long offset, int max)
    {
        long fileLength = fs.Length;
        int n = (int)Math.Max(0, Math.Min(fileLength - offset, max));
        var buf = ArrayPool<byte>.Shared.Rent(Math.Max(n, 1));
        fs.Seek(offset, SeekOrigin.Begin);
        int read = 0;
        while (read < n)
        {
            int r = fs.Read(buf, read, n - read);
            if (r <= 0) break;
            read += r;
        }
        return new FileWindow(buf, read, fileLength);
    }

    public static FileWindow Read(string path, int max)
    {
        using var fs = OpenStream(path);
        return Read(fs, 0, max);
    }

    public void Dispose() => ArrayPool<byte>.Shared.Return(Buffer);
}

public static class ExifReader
{
    private const int FirstWindow = 1 << 20;
    private const int BigWindow = 8 << 20;

    /// <summary>Quick read for the scan: capture time and pixel size. Null if the file can't be parsed.</summary>
    public static PhotoMeta? Meta(string path) => Read(path)?.ToMeta();

    /// <summary>Full EXIF for a photo. Handles TIFF-based RAWs (ARW, CR2, NEF, DNG, ORF, RW2, PEF…),
    /// Fujifilm RAF, Canon CR3, JPEG and TIFF. Null if nothing readable is found.</summary>
    public static ExifDetail? Read(string path)
    {
        try
        {
            using var fs = FileWindow.OpenStream(path);
            using (var win = FileWindow.Read(fs, 0, FirstWindow))
            {
                var d = FromBuffer(win.Buffer, win.Length);
                if (d is not null && (d.Captured is not null || d.Make is not null)) return d;
                if (win.FileLength <= win.Length) return d;
            }
            using var big = FileWindow.Read(fs, 0, BigWindow);
            return FromBuffer(big.Buffer, big.Length);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    /// <summary>Parses whatever metadata container sits at the start of <paramref name="buf"/>.</summary>
    internal static ExifDetail? FromBuffer(byte[] buf, int length)
    {
        if (length < 16) return null;

        // TIFF-based (ARW/CR2/NEF/DNG/ORF/RW2/PEF/TIFF…)
        if (TiffReader.TryOpen(buf, 0, length) is { } tiff)
            return Parse(tiff, null, firstIfdIsExif: false);

        // Fujifilm RAF or a plain JPEG
        if (JpegStart(buf, length) is { } soi) return FromJpeg(buf, length, soi);

        // Canon CR3 (ISO-BMFF): CMT1 = IFD0, CMT2 = EXIF IFD, each a little TIFF of its own.
        if (length > 12 && buf[4] == (byte)'f' && buf[5] == (byte)'t' && buf[6] == (byte)'y' && buf[7] == (byte)'p')
            return FromCr3(buf, length);

        return null;
    }

    /// <summary>Where the JPEG whose APP1 holds the EXIF starts: 0 for a plain JPEG; in a Fujifilm RAF, where the
    /// header points. Null for anything else.</summary>
    internal static int? JpegStart(byte[] buf, int length)
    {
        if (StartsWith(buf, "FUJIFILMCCD-RAW") && length > 92)
        {
            uint off = BinaryPrimitives.ReadUInt32BigEndian(buf.AsSpan(84, 4));
            return (long)off + 4 < length ? (int)off : null;
        }
        return length > 1 && buf[0] == 0xFF && buf[1] == 0xD8 ? 0 : null;
    }

    private static ExifDetail? FromJpeg(byte[] buf, int length, int soi)
    {
        if (JpegScanner.FindExif(buf.AsSpan(0, length), soi) is not { } range) return null;
        var tiff = TiffReader.TryOpen(buf, range.Start, range.End);
        var detail = tiff is null ? null : Parse(tiff, null, firstIfdIsExif: false);
        if (detail is not null && detail.StoredSize.Width == 0)
        {
            // JPEGs without EXIF dimensions: read them from the frame header.
            if (JpegScanner.Probe(buf.AsSpan(0, length), soi, out var info) == JpegScanner.Status.Ok)
                detail.StoredSize = (info.Width, info.Height);
        }
        return detail;
    }

    private static ExifDetail? FromCr3(byte[] buf, int length)
    {
        var cmt1 = FindBox(buf, length, "CMT1");
        var cmt2 = FindBox(buf, length, "CMT2");
        ExifDetail? d = null;
        if (cmt1 is { } c1 && TiffReader.TryOpen(buf, c1.Start, c1.End) is { } t1)
            d = Parse(t1, null, firstIfdIsExif: false);
        if (cmt2 is { } c2 && TiffReader.TryOpen(buf, c2.Start, c2.End) is { } t2)
            d = Parse(t2, d ?? new ExifDetail(), firstIfdIsExif: true);
        return d;
    }

    internal static (int Start, int End)? FindBox(byte[] buf, int length, string name)
    {
        var needle = Encoding.ASCII.GetBytes(name);
        int from = 4;
        while (from < length - 8)
        {
            int i = buf.AsSpan(from, length - from).IndexOf(needle);
            if (i < 0) return null;
            int at = from + i;
            uint size = BinaryPrimitives.ReadUInt32BigEndian(buf.AsSpan(at - 4, 4));
            int s = at + 4;
            int e = (int)Math.Min((long)at - 4 + size, length);
            if (size >= 16 && e - s >= 8 &&
                ((buf[s] == (byte)'I' && buf[s + 1] == (byte)'I') || (buf[s] == (byte)'M' && buf[s + 1] == (byte)'M')))
                return (s, e);
            from = at + 4;
        }
        return null;
    }

    private static bool StartsWith(byte[] buf, string text)
    {
        if (buf.Length < text.Length) return false;
        for (int i = 0; i < text.Length; i++) if (buf[i] != (byte)text[i]) return false;
        return true;
    }

    internal static DateTime? ParseDate(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        s = s.Trim();
        if (s.Length >= 19) s = s[..19];
        return DateTime.TryParseExact(s, "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d) ? d : null;
    }

    /// <summary>Reads IFD0 (or, for CR3's CMT2, the EXIF IFD itself) plus the EXIF sub-IFD and SubIFDs.</summary>
    private static ExifDetail? Parse(TiffReader t, ExifDetail? into, bool firstIfdIsExif)
    {
        var d = into ?? new ExifDetail();
        var ifd0 = t.ReadIfd(t.FirstIfd, out _);
        if (ifd0 is null) return into;

        DateTime? original = null, plain = null;
        (int W, int H) best = (0, 0);
        void Consider(int w, int h) { if ((long)w * h > (long)best.W * best.H) best = (w, h); }

        void ReadExifEntries(List<TiffReader.Entry> entries)
        {
            int? isoSpeed = null;
            int ew = 0, eh = 0;
            foreach (var e in entries)
            {
                switch (e.Tag)
                {
                    case 0x829A: d.Shutter = t.Rational(e); break;
                    case 0x829D: d.Aperture = t.Rational(e); break;
                    case 0x8827: if (t.UInt(e) is { } iso) d.Iso = (int)iso; break;
                    case 0x8833: if (t.UInt(e) is { } iso2) isoSpeed = (int)iso2; break;
                    case 0x9003: original = ParseDate(t.Ascii(e)); break;
                    case 0x9204: d.ExposureBias = t.Rational(e); break;
                    case 0x920A: d.FocalLength = t.Rational(e); break;
                    case 0xA002: ew = (int)(t.UInt(e) ?? 0); break;
                    case 0xA003: eh = (int)(t.UInt(e) ?? 0); break;
                    case 0xA434: d.Lens = t.Ascii(e) ?? d.Lens; break;
                }
            }
            if (d.Iso is null or 0 && isoSpeed is { } s) d.Iso = s;
            if (ew > 0 && eh > 0) d.StoredSize = (ew, eh);
        }

        if (firstIfdIsExif)
        {
            ReadExifEntries(ifd0);
            if (original is not null) d.Captured = original;
            return d;
        }

        uint? exifPtr = null;
        var subIfds = new List<uint>();
        int w0 = 0, h0 = 0;
        foreach (var e in ifd0)
        {
            switch (e.Tag)
            {
                case 0x0100: w0 = (int)(t.UInt(e) ?? 0); break;
                case 0x0101: h0 = (int)(t.UInt(e) ?? 0); break;
                case 0x010F: d.Make = t.Ascii(e) ?? d.Make; break;
                case 0x0110: d.Model = t.Ascii(e) ?? d.Model; break;
                case 0x0112: { int o = (int)(t.UInt(e) ?? 1); d.Orientation = o is >= 1 and <= 8 ? o : 1; break; }
                case 0x0132: plain = ParseDate(t.Ascii(e)); break;
                case 0x8769: exifPtr = t.UInt(e); break;
                case 0x014A:
                    for (int i = 0; i < Math.Min(e.Count, 8u); i++)
                        if (t.UInt(e, i) is { } sub) subIfds.Add(sub);
                    break;
            }
        }
        Consider(w0, h0);

        if (exifPtr is { } xp && t.ReadIfd(xp, out _) is { } exifEntries)
            ReadExifEntries(exifEntries);

        foreach (var sub in subIfds)
        {
            if (t.ReadIfd(sub, out _) is not { } entries) continue;
            int w = 0, h = 0;
            foreach (var e in entries)
            {
                if (e.Tag == 0x0100) w = (int)(t.UInt(e) ?? 0);
                else if (e.Tag == 0x0101) h = (int)(t.UInt(e) ?? 0);
            }
            Consider(w, h);
        }

        if (d.StoredSize.Width == 0 && best.W > 0) d.StoredSize = best;
        d.Captured = original ?? plain ?? d.Captured;
        return d;
    }
}
