using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Winnow.Core;

namespace Winnow.App.Imaging;

/// <summary>Makes the pixels of a "Copy as JPG" with Windows imaging. Which picture to use, its size and the capture
/// details are decided in Winnow.Core. Runs on the copy job's own thread, one photo at a time.</summary>
public sealed class JpegRenderer : IJpegRenderer
{
    private const int Quality = 90;

    public (int Width, int Height)? Measure(byte[] image)
    {
        try
        {
            var frame = Frame(image);
            return (frame.PixelWidth, frame.PixelHeight);
        }
        catch (Exception e) { App.Log(e); return null; }
    }

    public byte[]? Render(byte[] image, JpegPlan plan)
    {
        try
        {
            bool turned = plan.Orientation is >= 5 and <= 8;
            var decoded = new BitmapImage();
            decoded.BeginInit();
            decoded.CacheOption = BitmapCacheOption.OnLoad;
            decoded.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;     // converted below, once
            decoded.StreamSource = new MemoryStream(image, writable: false);
            decoded.DecodePixelWidth = turned ? plan.ScaledHeight : plan.ScaledWidth;
            decoded.DecodePixelHeight = turned ? plan.ScaledWidth : plan.ScaledHeight;
            decoded.EndInit();
            decoded.Freeze();

            var profile = Frame(image).ColorContexts?.FirstOrDefault();
            // Windows invents an sRGB profile for a camera's Adobe RGB JPEG, which has none of its own.
            if (plan.AdobeRgb && image.AsSpan().StartsWith<byte>([0xFF, 0xD8]) && !JpegScanner.HasColorProfile(image)) profile = null;
            var picture = ImageDecoder.Oriented(ToSrgb(decoded, profile), plan.Orientation);
            if (picture.PixelWidth > plan.Width || picture.PixelHeight > plan.Height)
            {
                int width = Math.Min(plan.Width, picture.PixelWidth), height = Math.Min(plan.Height, picture.PixelHeight);
                picture = new CroppedBitmap(picture, new Int32Rect((picture.PixelWidth - width) / 2, (picture.PixelHeight - height) / 2, width, height));
            }
            if (plan.AdobeRgb && profile is null) picture = FromAdobeRgb(picture);

            var encoder = new JpegBitmapEncoder { QualityLevel = Quality };
            encoder.Frames.Add(BitmapFrame.Create(picture, null, null, null));
            using var made = new MemoryStream();
            encoder.Save(made);
            return made.ToArray();
        }
        catch (Exception e) { App.Log(e); return null; }
    }

    private static BitmapFrame Frame(byte[] image) =>
        BitmapDecoder.Create(new MemoryStream(image, writable: false),
                             BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None).Frames[0];

    private static BitmapSource ToSrgb(BitmapSource source, ColorContext? profile)
    {
        if (profile is not null)
        {
            try
            {
                var converted = new ColorConvertedBitmap(source, profile, new ColorContext(PixelFormats.Bgra32), PixelFormats.Bgra32);
                return Frozen(new FormatConvertedBitmap(converted, PixelFormats.Bgr24, null, 0));
            }
            catch (Exception e) { App.Log(e); }         // a damaged profile: show the colors as they are, as viewers do
        }
        return Frozen(new FormatConvertedBitmap(source, PixelFormats.Bgr24, null, 0));
    }

    private static BitmapSource FromAdobeRgb(BitmapSource source)
    {
        int width = source.PixelWidth, height = source.PixelHeight, stride = (width * 3 + 3) & ~3;
        var pixels = new byte[stride * height];
        source.CopyPixels(pixels, stride, 0);
        AdobeRgb.ToSrgb(pixels, width, height, stride);
        return Frozen(BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgr24, null, pixels, stride));
    }

    private static BitmapSource Frozen(BitmapSource source)
    {
        // Baked here, so a profile Windows can't use fails now and not while the file is being written.
        var baked = new CachedBitmap(source, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        baked.Freeze();
        return baked;
    }
}
