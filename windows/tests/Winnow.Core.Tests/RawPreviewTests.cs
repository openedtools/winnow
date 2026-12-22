using System.Buffers.Binary;
using System.Text;
using Winnow.Core;

namespace Winnow.Core.Tests;

public class JpegScannerTests
{
    [Fact]
    public void MeasuresABaselineJpegThroughStuffingAndRestartMarkers()
    {
        var jpeg = Fake.Jpeg(1616, 1080);
        var status = JpegScanner.Probe(jpeg, 0, out var info);
        Assert.Equal(JpegScanner.Status.Ok, status);
        Assert.Equal((1616, 1080), (info.Width, info.Height));
        Assert.Equal(jpeg.Length, info.End);
    }

    [Fact]
    public void RejectsLosslessJpegBlocksThatHoldCompressedRawData()
    {
        Assert.Equal(JpegScanner.Status.Invalid, JpegScanner.Probe(Fake.Jpeg(6000, 4000, lossless: true), 0, out _));
    }

    [Fact]
    public void ReportsTruncationWhenTheStreamRunsOffTheWindow()
    {
        var jpeg = Fake.Jpeg(100, 100, entropyPadding: 500);
        Assert.Equal(JpegScanner.Status.Truncated, JpegScanner.Probe(jpeg.AsSpan(0, jpeg.Length - 40), 0, out _));
    }

    [Fact]
    public void ScanFindsEveryJpegAndSkipsThumbnailsNestedInsideOne()
    {
        var thumb = Fake.Jpeg(160, 120);
        var exif = Fake.Tiff(Fake.CameraIfd0(), preview: null, thumbnail: thumb);
        var big = Fake.Jpeg(4000, 3000, exifTiff: exif);
        var file = Fake.Concat(Fake.Junk(300), Fake.Jpeg(200, 100), Fake.Junk(50), big, Fake.Junk(80));
        var found = JpegScanner.Scan(file, out var truncated);
        Assert.False(truncated);
        Assert.Equal(new[] { 200 * 100L, 4000 * 3000L }, found.Select(f => f.Area));   // the nested 160x120 is not listed
    }

    [Fact]
    public void FindsTheExifBlockOfAJpeg()
    {
        var tiff = Fake.Tiff(Fake.CameraIfd0("NIKON CORPORATION", "NIKON Z 6"));
        var jpeg = Fake.Jpeg(100, 100, exifTiff: tiff);
        var range = JpegScanner.FindExif(jpeg);
        Assert.NotNull(range);
        Assert.Equal((byte)'I', jpeg[range!.Value.Start]);
    }

    /// <summary>Two buffers made of nothing but false starts, one hiding each start inside the last one's segment.
    /// The scan runs on its own task, so a slow one fails the test instead of hanging the run.</summary>
    [Theory]
    [InlineData(new byte[] { 0xFF, 0xD8 })]
    [InlineData(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04 })]
    public async Task AFileFullOfFalseStartsIsGivenUpOnQuickly(byte[] pattern)
    {
        var path = Path.Combine(Path.GetTempPath(), "winnow-" + Guid.NewGuid().ToString("N") + ".ARW");
        try
        {
            File.WriteAllBytes(path, Enumerable.Repeat(pattern, 2_000_000 / pattern.Length).SelectMany(b => b).ToArray());
            var extract = Task.Run(() => RawPreview.Extract(path));
            Assert.Same(extract, await Task.WhenAny(extract, Task.Delay(TimeSpan.FromSeconds(20))));
            Assert.Null(await extract);
        }
        finally { try { File.Delete(path); } catch { } }
    }

    /// <summary>A JPEG cut short right before the real preview must not swallow it.</summary>
    [Fact]
    public void AStartInsideAnUnfinishedJpegEndsIt()
    {
        var file = Fake.Concat(new byte[] { 0xFF, 0xD8 }, Fake.Jpeg(1616, 1080));
        Assert.Equal(JpegScanner.Status.Invalid, JpegScanner.Probe(file, 0, out _));
        Assert.Equal(1616 * 1080L, Assert.Single(JpegScanner.Scan(file, out _)).Area);
    }
}

public class ExifReaderTests : TempDirTests
{
    private string WriteFile(string name, byte[] bytes)
    {
        var path = Path.Combine(Dir, name);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    [Fact]
    public void ReadsExposureAndCameraFromATiffBasedRaw()
    {
        var raw = Fake.Tiff(Fake.CameraIfd0(orientation: 1), Fake.CameraExif(), Fake.Jpeg(1616, 1080), Fake.Jpeg(160, 120), Fake.Junk(5000));
        var d = ExifReader.Read(WriteFile("A.ARW", raw))!;

        Assert.Equal("SONY", d.Make);
        Assert.Equal("ILCE-7M2", d.Model);
        Assert.Equal("SONY ILCE-7M2", d.Camera);
        Assert.Equal("FE 50mm F1.8", d.Lens);
        Assert.Equal(1 / 250.0, d.Shutter!.Value, 6);
        Assert.Equal(2.8, d.Aperture!.Value, 6);
        Assert.Equal(400, d.Iso);
        Assert.Equal(50, d.FocalLength!.Value, 6);
        Assert.Equal(-0.7, d.ExposureBias!.Value, 6);
        Assert.Equal(new DateTime(2026, 10, 11, 5, 51, 25), d.Captured);
        Assert.Equal((6000, 4000), d.Size);
        Assert.Equal("1/250 s  ·  ƒ/2.8  ·  ISO 400  ·  50 mm", d.Summary);
        Assert.Equal("-0.7 EV", d.BiasText);
    }

    [Fact]
    public void QuarterTurnOrientationsSwapTheDisplaySize()
    {
        var raw = Fake.Tiff(Fake.CameraIfd0(orientation: 6), Fake.CameraExif(6000, 4000), Fake.Jpeg(1616, 1080));
        var d = ExifReader.Read(WriteFile("P.ARW", raw))!;
        Assert.Equal(6, d.Orientation);
        Assert.Equal((4000, 6000), d.Size);
        Assert.Equal((6000, 4000), d.StoredSize);
        Assert.Equal(new PhotoMeta(d.Captured, (4000, 6000)), ExifReader.Meta(WriteFile("P2.ARW", raw)));
    }

    [Fact]
    public void ReadsExifFromAnOrdinaryJpeg()
    {
        var tiff = Fake.Tiff(Fake.CameraIfd0("Canon", "Canon EOS R6"), Fake.CameraExif(5472, 3648));
        var d = ExifReader.Read(WriteFile("A.jpg", Fake.Jpeg(5472, 3648, exifTiff: tiff)))!;
        Assert.Equal("Canon EOS R6", d.Camera);
        Assert.Equal((5472, 3648), d.Size);
    }

    [Fact]
    public void JpegWithoutExifDimensionsFallsBackToTheFrameHeader()
    {
        var tiff = Fake.Tiff(Fake.CameraIfd0());                      // no ExifIFD at all
        var d = ExifReader.Read(WriteFile("B.jpg", Fake.Jpeg(1200, 800, exifTiff: tiff)))!;
        Assert.Equal((1200, 800), d.Size);
    }

    [Fact]
    public void ReadsFujifilmRafThroughItsEmbeddedJpeg()
    {
        var tiff = Fake.Tiff(Fake.CameraIfd0("FUJIFILM", "X-T4"), Fake.CameraExif(6240, 4160));
        var jpeg = Fake.Jpeg(1920, 1280, exifTiff: tiff);
        var raf = Fake.RafFile(jpeg);
        var path = WriteFile("A.RAF", raf);
        var d = ExifReader.Read(path)!;
        Assert.Equal("FUJIFILM X-T4", d.Camera);
        Assert.Equal((6240, 4160), d.Size);

        var preview = RawPreview.Extract(path)!;
        Assert.Equal(jpeg, preview.Jpeg);
    }

    [Fact]
    public void ReadsCanonCr3ThroughItsMetadataBoxes()
    {
        var cmt1 = Fake.Tiff(Fake.CameraIfd0("Canon", "Canon EOS R5", orientation: 8));
        // Canon's CMT2 is a TIFF whose first IFD *is* the EXIF IFD.
        var cmt2 = Fake.Tiff(Fake.CameraExif(8192, 5464));
        var cr3 = Fake.Cr3File(cmt1, cmt2, Fake.Jpeg(1620, 1080));
        var path = WriteFile("A.CR3", cr3);

        var d = ExifReader.Read(path)!;
        Assert.Equal("Canon EOS R5", d.Camera);
        Assert.Equal(8, d.Orientation);
        Assert.Equal(400, d.Iso);
        Assert.Equal((5464, 8192), d.Size);                           // rotated

        var preview = RawPreview.Extract(path)!;
        Assert.Equal((1620, 1080), (preview.Width, preview.Height));
        Assert.Equal(8, preview.Orientation);
    }

    [Fact]
    public void GarbageNeverThrows()
    {
        Assert.Null(ExifReader.Read(WriteFile("junk.ARW", Fake.Junk(5000))));
        Assert.Null(ExifReader.Read(Path.Combine(Dir, "missing.ARW")));
        Assert.Null(RawPreview.Extract(WriteFile("junk2.ARW", Fake.Junk(5000))));
        Assert.Null(RawPreview.Extract(Path.Combine(Dir, "missing.ARW")));
        var truncated = Fake.Tiff(Fake.CameraIfd0(), Fake.CameraExif(), Fake.Jpeg(100, 100));
        Assert.Null(RawPreview.Extract(WriteFile("cut.ARW", truncated[..30])));
    }

    [Fact]
    public void DescriptionHelpersFormatLikeTheMacApp()
    {
        var d = new ExifDetail { Shutter = 2.5, Aperture = 11, FocalLength = 24.4, Iso = 100, ExposureBias = 0.3, Make = "Canon", Model = "Canon EOS R6" };
        Assert.Equal("2.5 s", d.ShutterText);
        Assert.Equal("ƒ/11.0", d.ApertureText);
        Assert.Equal("24 mm", d.FocalText);
        Assert.Equal("ISO 100", d.IsoText);
        Assert.Equal("+0.3 EV", d.BiasText);
        Assert.Equal("Canon EOS R6", d.Camera);
        Assert.Null(new ExifDetail { ExposureBias = 0.0 }.BiasText);
        Assert.Equal("30 s", new ExifDetail { Shutter = 30 }.ShutterText);
        Assert.Equal("1/4000 s", new ExifDetail { Shutter = 0.00025 }.ShutterText);
    }
}

public class RawPreviewTests : TempDirTests
{
    private string WriteFile(string name, byte[] bytes)
    {
        var path = Path.Combine(Dir, name);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    [Fact]
    public void PicksTheLargestJpegAdvertisedByTheTiffStructure()
    {
        var preview = Fake.Jpeg(1616, 1080, entropyPadding: 400);
        var raw = Fake.Tiff(Fake.CameraIfd0(orientation: 6), Fake.CameraExif(), preview, Fake.Jpeg(160, 120), Fake.Junk(20_000));
        var result = RawPreview.Extract(WriteFile("A.ARW", raw))!;

        Assert.Equal((1616, 1080), (result.Width, result.Height));
        Assert.Equal(6, result.Orientation);                          // from the RAW's IFD0, not the JPEG
        Assert.Equal(preview, result.Jpeg);
    }

    [Fact]
    public void IgnoresLosslessJpegRawDataEvenWhenItIsHuge()
    {
        var preview = Fake.Jpeg(1616, 1080);
        var rawData = Fake.Concat(Fake.Junk(100), Fake.Jpeg(6000, 4000, lossless: true), Fake.Junk(100));
        var raw = Fake.Tiff(Fake.CameraIfd0(), Fake.CameraExif(), preview, null, rawData);
        var result = RawPreview.Extract(WriteFile("B.CR2", raw))!;
        Assert.Equal((1616, 1080), (result.Width, result.Height));
    }

    [Fact]
    public void ScansForJpegsWhenTheContainerIsUnfamiliar()
    {
        var big = Fake.Jpeg(3000, 2000, entropyPadding: 300);
        var file = Fake.Concat(Fake.Junk(4000), Fake.Jpeg(160, 120), Fake.Junk(900), big, Fake.Junk(2000));
        var result = RawPreview.Extract(WriteFile("C.RW2", file))!;
        Assert.Equal((3000, 2000), (result.Width, result.Height));
        Assert.Equal(big, result.Jpeg);
        Assert.Equal(1, result.Orientation);
    }

    [Fact]
    public void FindsAPreviewThatSitsBeyondTheFirstMegabyte()
    {
        var big = Fake.Jpeg(2400, 1600, entropyPadding: 1000);
        var file = Fake.Concat(Fake.Junk(2_000_000), big, Fake.Junk(500_000));
        var result = RawPreview.Extract(WriteFile("D.ORF", file))!;
        Assert.Equal((2400, 1600), (result.Width, result.Height));
        Assert.Equal(big, result.Jpeg);
    }

    [Fact]
    public void ReturnsNothingWhenOnlyLosslessDataExists()
    {
        var file = Fake.Concat(Fake.Junk(100), Fake.Jpeg(6000, 4000, lossless: true));
        Assert.Null(RawPreview.Extract(WriteFile("E.DNG", file)));
    }

    /// <summary>Opt-in: point WINNOW_TEST_RAW_DIR at a folder of real RAW files to check the extractor against actual cameras.</summary>
    [Fact]
    public void RealRawFilesYieldAFullSizePreviewAndExif()
    {
        var dir = Environment.GetEnvironmentVariable("WINNOW_TEST_RAW_DIR");
        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) return;

        var files = Directory.EnumerateFiles(dir).Where(f => FileKinds.IsRaw(Path.GetExtension(f))).Take(40).ToList();
        Assert.NotEmpty(files);
        foreach (var file in files)
        {
            var preview = RawPreview.Extract(file);
            Assert.True(preview is not null, $"no preview in {Path.GetFileName(file)}");
            Assert.True(Math.Max(preview!.Width, preview.Height) >= 1000, $"{Path.GetFileName(file)} preview is only {preview.Width}x{preview.Height}");
            Assert.True(preview.Jpeg[0] == 0xFF && preview.Jpeg[1] == 0xD8 && preview.Jpeg[^2] == 0xFF && preview.Jpeg[^1] == 0xD9);

            var exif = ExifReader.Read(file);
            Assert.True(exif is not null, $"no EXIF in {Path.GetFileName(file)}");
            Assert.False(string.IsNullOrEmpty(exif!.Make));
            Assert.NotNull(exif.Captured);
            Assert.True(exif.Size.Width > 1000 && exif.Size.Height > 1000, $"{Path.GetFileName(file)} size {exif.Size}");
            Assert.NotNull(exif.Shutter);
            Assert.NotNull(exif.Iso);
        }
    }
}
