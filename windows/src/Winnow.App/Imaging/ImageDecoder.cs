using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Winnow.App.Imaging;

/// <summary>Turns JPEG bytes / image files into frozen, display-oriented WPF bitmaps.
/// All results are frozen so they can be created on worker threads and drawn on the UI thread.</summary>
public static class ImageDecoder
{
    /// <summary>Decodes an in-memory JPEG (the preview pulled out of a RAW). <paramref name="maxPixel"/> limits the long
    /// edge (0 = native); WIC scales while decoding, which is far cheaper than decoding full size and shrinking.</summary>
    public static BitmapSource? FromJpegBytes(byte[] jpeg, int orientation, int storedWidth, int storedHeight, int maxPixel)
    {
        try
        {
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            // No IgnoreImageCache: WPF's image cache is keyed by UriSource, and with a StreamSource (no Uri)
            // that flag throws ArgumentNullException("key") on .NET 11, so every decode failed.
            bmp.StreamSource = new MemoryStream(jpeg, writable: false);
            if (maxPixel > 0 && Math.Max(storedWidth, storedHeight) > maxPixel)
            {
                if (storedWidth >= storedHeight) bmp.DecodePixelWidth = maxPixel;
                else bmp.DecodePixelHeight = maxPixel;
            }
            bmp.EndInit();
            bmp.Freeze();
            return Oriented(bmp, orientation);
        }
        catch
        {
            return null;
        }
    }

    /// <summary>Decodes an image file (JPEG, PNG, TIFF, HEIC if Windows has the codec…). Never keeps the file open.</summary>
    public static BitmapSource? FromFile(string path, int maxPixel, int orientation)
    {
        try
        {
            if (!File.Exists(path)) return null;
            // Read through a stream rather than a Uri: a path like "Shoot #3" or "100%" is not a valid Uri
            // string, and a stream is never left holding the file open.
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);

            int width = 0, height = 0;
            if (maxPixel > 0)
            {
                var frame = BitmapFrame.Create(stream, BitmapCreateOptions.DelayCreation,BitmapCacheOption.None);
                width = frame.PixelWidth;
                height = frame.PixelHeight;
                stream.Position = 0;
            }

            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.StreamSource = stream;                  // no IgnoreImageCache: see FromJpegBytes
            if (maxPixel > 0 && Math.Max(width, height) > maxPixel)
            {
                if (width >= height) bmp.DecodePixelWidth = maxPixel;
                else bmp.DecodePixelHeight = maxPixel;
            }
            bmp.EndInit();
            bmp.Freeze();
            return Oriented(bmp, orientation);
        }
        catch
        {
            return null;
        }
    }

    /// <summary>Applies an EXIF orientation (1–8) and bakes the pixels so the result draws fast.</summary>
    public static BitmapSource Oriented(BitmapSource source, int orientation)
    {
        if (orientation is < 2 or > 8) return source;
        Transform transform = orientation switch
        {
            2 => new ScaleTransform(-1, 1),
            3 => new RotateTransform(180),
            4 => new ScaleTransform(1, -1),
            5 => Group(new ScaleTransform(-1, 1), new RotateTransform(270)),      // transpose
            6 => new RotateTransform(90),
            7 => Group(new ScaleTransform(-1, 1), new RotateTransform(90)),       // transverse
            _ => new RotateTransform(270),
        };
        var transformed = new TransformedBitmap(source, transform);
        var baked = new CachedBitmap(transformed, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        baked.Freeze();
        return baked;
    }

    private static Transform Group(params Transform[] transforms)
    {
        var group = new TransformGroup();
        foreach (var t in transforms) group.Children.Add(t);
        return group;
    }

    public static long Cost(BitmapSource image) => (long)image.PixelWidth * image.PixelHeight * 4;

    /// <summary>A frozen copy that holds only its own 32-bit pixels. A decoded <see cref="BitmapImage"/> keeps its
    /// StreamSource (the whole embedded preview JPEG) and a rotated one keeps its decode chain, so a cached thumbnail
    /// really cost about 4x what <see cref="Cost"/> counts: 3,000 RAWs left the app near 1.6 GB.</summary>
    public static BitmapSource Detached(BitmapSource source)
    {
        BitmapSource bgr = source.Format == PixelFormats.Bgr32 || source.Format == PixelFormats.Bgra32 || source.Format == PixelFormats.Pbgra32
            ? source
            : new FormatConvertedBitmap(source, PixelFormats.Bgr32, null, 0);
        int stride = bgr.PixelWidth * 4;
        var pixels = new byte[stride * bgr.PixelHeight];
        bgr.CopyPixels(pixels, stride, 0);
        var copy = BitmapSource.Create(bgr.PixelWidth, bgr.PixelHeight, source.DpiX, source.DpiY, bgr.Format, null, pixels, stride);
        copy.Freeze();
        return copy;
    }

    /// <summary>Writes a thumbnail as a compact JPEG (used for the on-disk cache).</summary>
    public static void SaveJpeg(BitmapSource image, string path, int quality = 82)
    {
        var encoder = new JpegBitmapEncoder { QualityLevel = quality };
        encoder.Frames.Add(BitmapFrame.Create(image));
        var tmp = path + ".tmp";
        using (var stream = File.Create(tmp)) encoder.Save(stream);
        File.Move(tmp, path, overwrite: true);
    }
}
