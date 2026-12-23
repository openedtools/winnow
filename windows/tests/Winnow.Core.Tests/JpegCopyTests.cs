using Winnow.Core;

namespace Winnow.Core.Tests;

/// <summary>Copy to Folder as JPGs of a chosen size: which picture is used, how big it comes out, and the copy safety
/// rules. The real picture work needs Windows, so a fake stands in for it.</summary>
public class JpegCopyTests : TempDirTests
{
    /// <summary>Answers with a structurally valid JPEG of exactly the planned size, and remembers what it was asked.</summary>
    private sealed class FakeRenderer : IJpegRenderer
    {
        public List<(byte[] Image, JpegPlan Plan)> Calls { get; } = new();
        public (int Width, int Height)? Measured { get; init; }
        public Func<byte[], JpegPlan, byte[]?> Make { get; init; } = (_, plan) => Fake.Jpeg(plan.Width, plan.Height);

        public (int Width, int Height)? Measure(byte[] image) => Measured;
        public byte[]? Render(byte[] image, JpegPlan plan) { Calls.Add((image, plan)); return Make(image, plan); }
    }

    private string Card => Path.Combine(Dir, "card");
    private string Out => Path.Combine(Dir, "out");
    private static readonly DateTime Shot = new(2026, 10, 11, 5, 51, 26, DateTimeKind.Utc);

    private static byte[] Raw(byte[] preview, int orientation = 1, IEnumerable<Fake.E>? moreExif = null) =>
        Fake.Tiff(Fake.CameraIfd0(orientation: orientation), Fake.CameraExif().Concat(moreExif ?? Array.Empty<Fake.E>()), preview);

    private string Put(string name, byte[] bytes)
    {
        var path = Path.Combine(Card, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    private Photo PhotoOf(string name, byte[] bytes, params string[] companions) => new()
    {
        Id = 0, Path = Put(name, bytes), FileSize = bytes.Length, Modified = Shot,
        IsRaw = FileKinds.IsRaw(FileKinds.Ext(name)), Companions = companions.ToList(),
    };

    private async Task<ExportJob> Run(int? longEdge, IJpegRenderer renderer, string dest, params Photo[] photos)
    {
        var job = new ExportJob(renderer);
        await job.StartAsync(photos, dest, new ExportJob.Options { Format = new CopyFormat.Jpeg(longEdge) });
        return job;
    }

    private static string?[] Names(string folder) => Directory.GetFiles(folder).Select(Path.GetFileName).Order(StringComparer.Ordinal).ToArray();

    private static (int, int) SizeOf(string jpeg)
    {
        Assert.Equal(JpegScanner.Status.Ok, JpegScanner.Probe(File.ReadAllBytes(jpeg), 0, out var info));
        return (info.Width, info.Height);
    }

    // MARK: Which picture, and how big

    [Fact]
    public async Task MakesAJpegOfTheChosenSizeWithItsLabelAndLeavesTheCardAlone()
    {
        var original = Fake.Jpeg(1800, 1200, exifTiff: Fake.Tiff(Fake.CameraIfd0(orientation: 6), Fake.CameraExif(1800, 1200)));
        var p = PhotoOf("DSC00001.JPG", original);
        p.Label = ColorLabel.Green;
        var renderer = new FakeRenderer();
        var job = await Run(900, renderer, Out, p);

        Assert.Equal(ExportJob.JobState.Finished, job.State);
        Assert.Equal((1, 0, 0), (job.Copied, job.Skipped, job.Smaller));
        Assert.Empty(job.Failures);
        var made = Path.Combine(Out, "DSC00001.jpg");
        Assert.Equal((600, 900), SizeOf(made));
        Assert.Equal(new JpegPlan(6, 600, 900, 600, 900, false), Assert.Single(renderer.Calls).Plan);
        Assert.Equal(ColorLabel.Green, XmpSidecar.Read(Path.Combine(Out, "DSC00001.xmp"))?.Label);
        Assert.Equal(Shot, File.GetLastWriteTimeUtc(made));
        Assert.Equal(original, File.ReadAllBytes(p.Path));
        Assert.Equal(new[] { "DSC00001.JPG" }, Names(Card));
    }

    [Fact]
    public async Task NeverEnlargesAPhotoAndDoesNotCallItSmaller()
    {
        var p = PhotoOf("A.JPG", Fake.Jpeg(600, 400));
        foreach (var edge in new int?[] { null, 4096 })
        {
            var dest = Path.Combine(Out, $"{edge}");
            var job = await Run(edge, new FakeRenderer(), dest, p);
            Assert.Equal((600, 400), SizeOf(Path.Combine(dest, "A.jpg")));
            Assert.Equal(0, job.Smaller);
        }
    }

    [Fact]
    public async Task UsesTheCamerasOwnJpegAndDoesNotCopyItToo()
    {
        var pair = Put("DSC00001.JPG", Fake.Jpeg(6000, 4000, entropyPadding: 7));
        var renderer = new FakeRenderer();
        var job = await Run(3000, renderer, Out, PhotoOf("DSC00001.ARW", Raw(Fake.Jpeg(1616, 1080)), pair));
        Assert.Equal((1, 0), (job.Copied, job.Smaller));
        Assert.Null(job.SmallerNote);
        Assert.Equal(new[] { "DSC00001.jpg" }, Names(Out));
        Assert.Equal((3000, 2000), SizeOf(Path.Combine(Out, "DSC00001.jpg")));
        Assert.Equal(File.ReadAllBytes(pair), Assert.Single(renderer.Calls).Image);
    }

    [Fact]   // turned as the RAW says, black bars trimmed off, scaled in one go
    public async Task APreviewBigEnoughIsUsedUprightAndWithoutItsBlackBars()
    {
        var preview = Fake.Jpeg(1616, 1080);
        var renderer = new FakeRenderer();
        var job = await Run(1080, renderer, Out, PhotoOf("A.ARW", Raw(preview, orientation: 8)));
        Assert.Equal(0, job.Smaller);
        var (image, plan) = Assert.Single(renderer.Calls);
        Assert.Equal(preview, image);
        Assert.Equal(new JpegPlan(8, 722, 1080, 720, 1080, false), plan);
    }

    [Fact]
    public async Task ARawWithOnlyASmallPreviewComesOutSmallerAndIsCounted()
    {
        var small = PhotoOf("A.ARW", Raw(Fake.Jpeg(1616, 1080)));
        var fine = PhotoOf("B.ARW", Raw(Fake.Jpeg(6000, 4000)));
        foreach (var edge in new int?[] { 2048, null })
        {
            var dest = Path.Combine(Out, $"{edge}");
            var job = await Run(edge, new FakeRenderer(), dest, small, fine);
            Assert.Equal((2, 1), (job.Copied, job.Smaller));
            Assert.Contains("1 JPG came out smaller", job.SmallerNote);
            Assert.Equal((1616, 1077), SizeOf(Path.Combine(dest, "A.jpg")));
            Assert.Equal(edge ?? 6000, SizeOf(Path.Combine(dest, "B.jpg")).Item1);
            Assert.Equal(1, (await Run(edge, new FakeRenderer(), dest, small, fine)).Smaller);     // still true when skipped
        }
    }

    [Fact]   // a small camera JPEG beside a bigger preview
    public async Task TheLargestPictureWinsWhenNoneIsBigEnough()
    {
        var pair = Put("A.JPG", Fake.Jpeg(1200, 800));
        var job = await Run(4096, new FakeRenderer(), Out, PhotoOf("A.ARW", Raw(Fake.Jpeg(3000, 2000)), pair));
        Assert.Equal((3000, 2000), SizeOf(Path.Combine(Out, "A.jpg")));
        Assert.Equal(1, job.Smaller);
    }

    [Fact]   // camera set to 16:9: the preview with the whole photo is used while it is big enough
    public async Task ACroppedPairIsUsedOnlyWhenThePreviewIsTooSmall()
    {
        var pair = Put("A.JPG", Fake.Jpeg(6000, 3376));
        var p = PhotoOf("A.ARW", Raw(Fake.Jpeg(1616, 1080)), pair);
        await Run(1080, new FakeRenderer(), Path.Combine(Out, "s"), p);
        Assert.Equal((1080, 720), SizeOf(Path.Combine(Out, "s", "A.jpg")));
        var job = await Run(3000, new FakeRenderer(), Path.Combine(Out, "l"), p);
        Assert.Equal((3000, 1688), SizeOf(Path.Combine(Out, "l", "A.jpg")));
        Assert.Equal(0, job.Smaller);
    }

    [Theory]   // a JPEG cut short would come out part gray; one the decoder refuses is no use either
    [InlineData(true)]
    [InlineData(false)]
    public async Task ADamagedPairFallsBackToThePreview(bool cutShort)
    {
        var bytes = Fake.Jpeg(6000, 4000, entropyPadding: 500);
        var pair = Put("A.JPG", cutShort ? bytes[..^100] : bytes);
        var renderer = new FakeRenderer { Make = (image, plan) => image.Length == bytes.Length ? null : Fake.Jpeg(plan.Width, plan.Height) };
        var job = await Run(2048, renderer, Out, PhotoOf("A.ARW", Raw(Fake.Jpeg(1616, 1080)), pair));
        Assert.Empty(job.Failures);
        Assert.Equal((1616, 1077), SizeOf(Path.Combine(Out, "A.jpg")));
        Assert.Equal(1, job.Smaller);
    }

    [Fact]   // the size in a RAF is the inner JPEG's, so "as large as the photo" can't be promised
    public async Task AFujifilmPreviewIsNotTakenForTheFullSize()
    {
        var inner = Fake.Jpeg(1920, 1280, exifTiff: Fake.Tiff(Fake.CameraIfd0("FUJIFILM", "X-T4"), Fake.CameraExif(1920, 1280)));
        var p = PhotoOf("A.RAF", Fake.RafFile(inner));
        Assert.Equal(1, (await Run(4096, new FakeRenderer(), Path.Combine(Out, "a"), p)).Smaller);
        Assert.Equal(1, (await Run(null, new FakeRenderer(), Path.Combine(Out, "b"), p)).Smaller);
        Assert.Equal(0, (await Run(1080, new FakeRenderer(), Path.Combine(Out, "c"), p)).Smaller);
        Assert.Equal("FUJIFILM X-T4", ExifReader.Read(Path.Combine(Out, "c", "A.jpg"))?.Camera);
    }

    [Fact]   // some RAWs give a thumbnail's size as their own
    public async Task ARawSmallerThanItsOwnPreviewIsNotBelieved()
    {
        var raw = Fake.Tiff(Fake.CameraIfd0(), Fake.CameraExif(256, 171), Fake.Jpeg(6000, 4000));
        await Run(2048, new FakeRenderer(), Out, PhotoOf("A.DNG", raw));
        Assert.Equal((2048, 1365), SizeOf(Path.Combine(Out, "A.jpg")));
    }

    [Fact]
    public async Task OtherPicturesAreMeasuredByTheApp()
    {
        var renderer = new FakeRenderer { Measured = (4000, 3000) };
        await Run(2048, renderer, Out, PhotoOf("A.HEIC", Fake.Junk(5000)));
        Assert.Equal(new JpegPlan(1, 2048, 1536, 2048, 1536, false), Assert.Single(renderer.Calls).Plan);
    }

    [Fact]
    public void BlackBarsAreTrimmedButAnotherShapeIsRefused()
    {
        Assert.Equal((1616, 1077), JpegMaker.Matching((1616, 1080), (6000, 4000)));
        Assert.Null(JpegMaker.Matching((1616, 1080), (6000, 3376)));
        Assert.Equal((1616, 1080), JpegMaker.Matching((1616, 1080), (0, 0)));
    }

    // MARK: Copy safety

    [Fact]   // even a perfect run must never lead to an offer to delete originals
    public async Task AJpegIsNeverABackup()
    {
        var p = PhotoOf("A.ARW", Raw(Fake.Jpeg(6000, 4000)));
        for (int run = 0; run < 2; run++)
        {
            var job = await Run(null, new FakeRenderer(), Out, p);
            Assert.Equal(1, job.Copied + job.Skipped);
            Assert.True(job.MadeJpegs);
            Assert.False(job.AllSafe);
        }
        var originals = new ExportJob(new FakeRenderer());
        await originals.StartAsync(new[] { p }, Path.Combine(Dir, "backup"));
        Assert.True(originals.AllSafe);
    }

    [Fact]
    public async Task RunningTwiceSkipsAndAnotherSizeGetsItsOwnName()
    {
        var p = PhotoOf("DSC00001.ARW", Raw(Fake.Jpeg(1500, 1000)));
        Assert.Equal(1, (await Run(900, new FakeRenderer(), Out, p)).Copied);
        Assert.Equal((0, 1), (await Run(900, new FakeRenderer(), Out, p)) is var again ? (again.Copied, again.Skipped) : default);
        Assert.Equal(1, (await Run(600, new FakeRenderer(), Out, p)).Copied);
        Assert.Equal(new[] { "DSC00001-1.jpg", "DSC00001.jpg" }, Names(Out));
        Assert.Equal(1, (await Run(600, new FakeRenderer(), Out, p)).Skipped);         // found again under its "-1" name
    }

    [Fact]
    public async Task AnotherFileUnderThatNameIsKept()
    {
        Directory.CreateDirectory(Out);
        File.WriteAllText(Path.Combine(Out, "A.jpg"), "someone else's");
        var job = await Run(900, new FakeRenderer(), Out, PhotoOf("A.ARW", Raw(Fake.Jpeg(1500, 1000))));
        Assert.Equal(1, job.Copied);
        Assert.Equal("someone else's", File.ReadAllText(Path.Combine(Out, "A.jpg")));
        Assert.Equal((900, 600), SizeOf(Path.Combine(Out, "A-1.jpg")));
    }

    [Fact]
    public async Task RefusesAnyChosenPhotosOwnFolder()
    {
        var a = PhotoOf(Path.Combine("100", "A.ARW"), Raw(Fake.Jpeg(1500, 1000)));
        var b = PhotoOf(Path.Combine("101", "B.ARW"), Raw(Fake.Jpeg(1500, 1000)));
        var stale = Path.Combine(b.Directory, ".X.jpg.12345678" + ExportJob.PartialSuffix);
        File.WriteAllText(stale, "");
        File.SetLastWriteTimeUtc(stale, DateTime.UtcNow.AddHours(-1));
        var renderer = new FakeRenderer();
        var job = await Run(900, renderer, b.Directory + Path.DirectorySeparatorChar, a, b);
        Assert.Contains("where the originals already are", job.StopReason);
        Assert.Equal((0, 0), (job.Copied, job.Done));
        Assert.Empty(renderer.Calls);
        Assert.Equal(new[] { Path.GetFileName(stale), "B.ARW" }, Names(b.Directory));           // nothing there was touched
    }

    [Fact]   // Windows needs a special right to make links, so this only runs where it can
    public async Task RefusesTheOriginalsFolderThroughALink()
    {
        var p = PhotoOf(Path.Combine("DCIM", "A.ARW"), Raw(Fake.Jpeg(1500, 1000)));
        var link = Path.Combine(Dir, "link");
        try { Directory.CreateSymbolicLink(link, Card); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; }
        var there = Path.Combine(link, "DCIM");
        Assert.NotNull((await Run(900, new FakeRenderer(), there, p)).StopReason);
        Assert.Equal(new[] { "A.ARW" }, Names(p.Directory));

        // The same trap for originals: "already there" would be the original itself, and the job would look safe.
        var copy = new ExportJob();
        await copy.StartAsync(new[] { p }, there);
        Assert.NotNull(copy.StopReason);
        Assert.False(copy.AllSafe);
    }

    [Fact]
    public async Task AnUnreadablePhotoIsReportedAndLeavesNothingBehind()
    {
        var good = PhotoOf("B.ARW", Raw(Fake.Jpeg(1500, 1000)));
        var job = await Run(900, new FakeRenderer(), Out, PhotoOf("A.ARW", Fake.Junk(5000)), good);
        Assert.Contains("A.ARW", Assert.Single(job.Failures));
        Assert.Equal(1, job.Copied);
        Assert.Equal(new[] { "B.jpg" }, Names(Out));
    }

    [Theory]   // the picture code fails, throws, or hands back something that is not a whole JPEG
    [InlineData("null")]
    [InlineData("throw")]
    [InlineData("broken")]
    public async Task APictureThatCannotBeMadeIsAFailureNotACrash(string how)
    {
        var renderer = new FakeRenderer
        {
            Make = (_, plan) => how switch { "null" => null, "throw" => throw new InvalidOperationException("no codec"), _ => Fake.Jpeg(plan.Width, plan.Height)[..^2] },
        };
        var job = await Run(900, renderer, Out, PhotoOf("A.JPG", Fake.Jpeg(1500, 1000)));
        Assert.Single(job.Failures);
        Assert.Equal((0, 0), (job.Copied, job.Smaller));
        Assert.Empty(Names(Out));
    }

    [Fact]   // half a photo read off a card that is gone must not pass for "this RAW only has a small preview"
    public async Task ACardPulledWhileAJpegIsMadeStopsTheJob()
    {
        var a = PhotoOf("A.ARW", Raw(Fake.Jpeg(1616, 1080)));
        var b = PhotoOf("B.ARW", Raw(Fake.Jpeg(1616, 1080)));
        var renderer = new FakeRenderer { Make = (_, plan) => { Directory.Delete(Card, true); return Fake.Jpeg(plan.Width, plan.Height); } };
        var job = await Run(4096, renderer, Out, a, b);
        Assert.Contains("removed", job.StopReason);
        Assert.Empty(job.Failures);
        Assert.Equal((0, 0), (job.Copied, job.Smaller));
        Assert.Empty(Names(Out));
    }

    [Fact]
    public async Task ADestinationThatDisappearsStopsTheJob()
    {
        var renderer = new FakeRenderer { Make = (_, plan) => { Directory.Delete(Out, true); return Fake.Jpeg(plan.Width, plan.Height); } };
        var job = await Run(900, renderer, Out, PhotoOf("A.ARW", Raw(Fake.Jpeg(1500, 1000))), PhotoOf("B.ARW", Raw(Fake.Jpeg(1500, 1000))));
        Assert.Contains("no longer there", job.StopReason);
        Assert.Empty(job.Failures);
    }

    [Fact]
    public async Task SidecarsStayBehindWhenNotWanted()
    {
        var p = PhotoOf("A.ARW", Raw(Fake.Jpeg(1500, 1000)));
        p.Label = ColorLabel.Red;
        var job = new ExportJob(new FakeRenderer());
        await job.StartAsync(new[] { p }, Out, new ExportJob.Options { Format = new CopyFormat.Jpeg(900), IncludeSidecars = false, EmbedMarks = false });
        Assert.Equal(new[] { "A.jpg" }, Names(Out));
    }

    [Fact]
    public async Task AJpegCopyWithoutAnythingToMakeItIsRefusedAtOnce() =>
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            new ExportJob().StartAsync(Array.Empty<Photo>(), Out, new ExportJob.Options { Format = new CopyFormat.Jpeg(900) }));

    // MARK: Capture details and color

    [Theory]
    [InlineData("A.ARW")]
    [InlineData("A.JPG")]
    [InlineData("A.CR3")]
    public async Task KeepsCaptureDetailsButNotTheOldSizeOrRotation(string name)
    {
        var tiff = Fake.Tiff(Fake.CameraIfd0(orientation: 6), Fake.CameraExif());
        var bytes = name switch
        {
            "A.ARW" => Raw(Fake.Jpeg(1500, 1000), orientation: 6),
            "A.JPG" => Fake.Jpeg(6000, 4000, exifTiff: tiff),
            _ => Fake.Cr3File(Fake.Tiff(Fake.CameraIfd0(orientation: 6)), Fake.Tiff(Fake.CameraExif()), Fake.Jpeg(1500, 1000)),
        };
        await Run(900, new FakeRenderer(), Out, PhotoOf(name, bytes));
        var d = ExifReader.Read(Path.Combine(Out, "A.jpg"))!;
        Assert.Equal("SONY ILCE-7M2", d.Camera);
        Assert.Equal("FE 50mm F1.8", d.Lens);
        Assert.Equal(new DateTime(2026, 10, 11, 5, 51, 25), d.Captured);
        Assert.Equal("1/250 s  ·  ƒ/2.8  ·  ISO 400  ·  50 mm", d.Summary);
        Assert.Equal("-0.7 EV", d.BiasText);
        Assert.Equal(1, d.Orientation);
        Assert.Equal((600, 900), d.Size);
    }

    [Fact]
    public void KeepsThePlaceAndLeavesOutTheMakerNote()
    {
        // A big-endian TIFF by hand: IFD0 with a maker name and a GPS pointer; the GPS IFD with one latitude.
        byte[] tiff =
        {
            (byte)'M', (byte)'M', 0, 42, 0, 0, 0, 8,
            0, 2, 0x01, 0x0F, 0, 2, 0, 0, 0, 4, (byte)'A', (byte)'B', (byte)'C', 0, 0x88, 0x25, 0, 4, 0, 0, 0, 1, 0, 0, 0, 38, 0, 0, 0, 0,
            0, 2, 0, 1, 0, 2, 0, 0, 0, 2, (byte)'N', 0, 0, 0, 0, 2, 0, 5, 0, 0, 0, 1, 0, 0, 0, 68, 0, 0, 0, 0,
            0, 0, 0, 48, 0, 0, 0, 1,
        };
        var made = ExifCopy.AddTo(Fake.Jpeg(90, 60), ExifCopy.From(tiff, tiff.Length), 90, 60);
        var range = JpegScanner.FindExif(made)!.Value;
        var t = TiffReader.TryOpen(made, range.Start, range.End)!;
        Assert.False(t.Little);
        var first = t.ReadIfd(t.FirstIfd, out _)!;
        Assert.Equal("ABC", t.Ascii(first.Single(e => e.Tag == 0x010F)));
        var gps = t.ReadIfd(t.UInt(first.Single(e => e.Tag == 0x8825))!.Value, out _)!;
        Assert.Equal(48, t.Rational(gps.Single(e => e.Tag == 2)));

        var noted = Raw(Fake.Jpeg(1500, 1000), moreExif: new[] { new Fake.E(0x927C, 7, 9, "SECRETNOT"u8.ToArray()) });
        var without = ExifCopy.AddTo(Fake.Jpeg(90, 60), ExifCopy.From(noted, noted.Length), 90, 60);
        Assert.True(without.AsSpan().IndexOf("SECRETNOT"u8) < 0);
        Assert.True(without.AsSpan().IndexOf("ILCE-7M2"u8) > 0);
    }

    [Fact]
    public void APhotoWithoutDetailsStillSaysItIsUprightAndSrgb()
    {
        var made = ExifCopy.AddTo(Fake.Jpeg(90, 60), null, 90, 60);
        Assert.Equal(JpegScanner.Status.Ok, JpegScanner.Probe(made, 0, out var info));
        Assert.Equal((90, 60, made.Length), (info.Width, info.Height, info.End));
        var range = JpegScanner.FindExif(made)!.Value;
        Assert.Equal((90, 60), ExifReader.FromBuffer(made, made.Length)!.Size);
        Assert.Null(ExifCopy.From(Fake.Junk(100), 100));
        Assert.NotNull(TiffReader.TryOpen(made, range.Start, range.End));
    }

    [Fact]
    public async Task ACameraSetToAdobeRgbIsNoticed()
    {
        var renderer = new FakeRenderer();
        await Run(900, renderer, Out, PhotoOf("A.ARW", Raw(Fake.Jpeg(1500, 1000), moreExif: new[] { Fake.E.Short(0xA001, 2) })));
        Assert.True(Assert.Single(renderer.Calls).Plan.AdobeRgb);
        Assert.False(ExifCopy.FromFile(Path.Combine(Out, "A.jpg"))!.AdobeRgb);           // the JPG itself is sRGB
    }

    [Fact]
    public void AdobeRgbColorsBecomeTheSameColorsInSrgb()
    {
        // Two pixels a row, padded to 8 bytes; blue comes first. Expected values are ColorSync's, to within 1.
        byte[] px = { 128, 128, 128, 50, 100, 200, 9, 9, 100, 200, 50, 180, 30, 20, 9, 9 };
        AdobeRgb.ToSrgb(px, 2, 2, 8);
        byte[] expected = { 129, 129, 129, 42, 100, 227, 9, 9, 92, 201, 0, 185, 24, 5, 9, 9 };
        for (int i = 0; i < px.Length; i++) Assert.InRange(px[i], expected[i] - 1, expected[i] + 1);
        Assert.Equal(new byte[] { 9, 9 }, px[6..8]);                                  // padding untouched
    }

    // MARK: Choices

    [Fact]
    public void SavedChoicesBecomeAFormat()
    {
        Assert.Equal(CopyFormat.Originals, CopyFormat.From(false, 1080));
        Assert.Equal(new CopyFormat.Jpeg(1080), CopyFormat.From(true, 1080));
        Assert.Equal(new CopyFormat.Jpeg(null), CopyFormat.From(true, 0));
        Assert.Equal(new CopyFormat.Jpeg(2048), CopyFormat.From(true, -7));           // a settings file edited by hand
        Assert.Equal(new[] { "1080", "2048", "3000", "4096", "Full" }, CopyFormat.Edges.Select(CopyFormat.EdgeName));
    }

    /// <summary>A JPG called DSC00001 beside another shoot's DSC00001.ARW would write its marks into that photo's file.</summary>
    [Fact]
    public async Task AnotherPhotosMarksAndNameAreLeftAlone()
    {
        Directory.CreateDirectory(Out);
        File.WriteAllBytes(Path.Combine(Out, "dsc00001.ARW"), new byte[500]);
        var theirs = Path.Combine(Out, "dsc00001.xmp");
        XmpSidecar.Write(theirs, ColorLabel.Red, 5, false);
        var marks = File.ReadAllBytes(theirs);
        var p = PhotoOf("DSC00001.ARW", Raw(Fake.Jpeg(1500, 1000)));
        p.Label = ColorLabel.Green;
        Assert.Equal(1, (await Run(900, new FakeRenderer(), Out, p)).Copied);
        Assert.Equal(1, (await Run(900, new FakeRenderer(), Out, p)).Skipped);      // found again under its new name
        Assert.Equal(marks, File.ReadAllBytes(theirs));
        Assert.Equal(new[] { "DSC00001-1.jpg", "DSC00001-1.xmp", "dsc00001.ARW", "dsc00001.xmp" }, Names(Out));
    }

    [Fact]
    public void HeicKeepsItsCaptureDetails()
    {
        var tiff = Fake.Tiff(Fake.CameraIfd0(), Fake.CameraExif());
        byte[] heic = [0, 0, 0, 24, .. "ftypheic"u8, .. new byte[40], .. "Exif"u8, .. new byte[60], .. "Exif\0\0"u8, .. tiff];
        Assert.NotNull(ExifCopy.From(heic, heic.Length));
        Assert.Null(ExifCopy.From(heic, 100));                  // cut short before the details
    }

    [Fact]
    public void AColorProfileCountsOnlyWhenItIsInTheJpeg()
    {
        var plain = Fake.Jpeg(60, 40, exifTiff: Fake.Tiff(Fake.CameraIfd0(), Fake.CameraExif()));
        byte[] icc = [0xFF, 0xE2, 0, 18, .. "ICC_PROFILE\0"u8, 1, 1, 0, 0];
        Assert.False(JpegScanner.HasColorProfile(plain));
        Assert.True(JpegScanner.HasColorProfile([.. plain[..2], .. icc, .. plain[2..]]));
        Assert.False(JpegScanner.HasColorProfile([0xFF, 0xD8, 0xFF]));
    }
}
