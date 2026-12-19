using Winnow.Core;
using Xunit;

namespace Winnow.Core.Tests;

public class ThumbMetaTests : TempDirTests
{
    [Fact]   // a camera time has no zone; it must come back exactly as read, not shifted by the PC's offset
    public void CaptureTimeAndSizeRoundTripExactly()
    {
        var meta = new PhotoMeta(new DateTime(2023, 4, 1, 10, 22, 13, DateTimeKind.Unspecified), (4000, 6000));
        var back = ThumbMeta.Parse(ThumbMeta.Format(meta));
        Assert.Equal(meta, back);
        Assert.Equal(DateTimeKind.Unspecified, back!.Value.Captured!.Value.Kind);
    }

    [Fact]
    public void NoCaptureTimeRoundTrips()
    {
        var meta = new PhotoMeta(null, (6000, 4000));
        Assert.Equal(meta, ThumbMeta.Parse(ThumbMeta.Format(meta)));
    }

    [Theory]   // anything else means "read the RAW", never a wrong date
    [InlineData(null)]
    [InlineData("")]
    [InlineData("winnow-meta-0|1|2x3")]
    [InlineData("winnow-meta-1|abc:0|6000x4000")]
    [InlineData("winnow-meta-1|638160000000000000:9|6000x4000")]
    [InlineData("winnow-meta-1|-|6000")]
    [InlineData("winnow-meta-1|-")]
    public void AnythingElseIsNotTrusted(string? text) => Assert.Null(ThumbMeta.Parse(text));

    [Fact]
    public void SavedFileLoadsBackAndLeavesNoTemporaryFile()
    {
        var path = Path.Combine(Dir, "abc.meta");
        var meta = new PhotoMeta(new DateTime(2023, 4, 1, 10, 22, 13), (6000, 4000));
        ThumbMeta.Save(meta, path);
        Assert.Equal(meta, ThumbMeta.Load(path));
        Assert.False(File.Exists(path + ".tmp"));
        Assert.Null(ThumbMeta.Load(Path.Combine(Dir, "missing.meta")));
    }
}

public class OneReadPerPhotoTests : TempDirTests
{
    /// <summary>Thumbnails "decode" at once; photo 0 comes with its meta, photo 1 doesn't (an old cache file).</summary>
    private sealed class FakePipeline : IPhotoPipeline
    {
        public readonly List<string> MetaReads = new();
        public void Reset() { }
        public void LoadThumbnail(Photo photo, int priority, Action<bool> done) => done(true);
        public PhotoMeta? CachedMeta(Photo photo) =>
            photo.Name == "IMG_0000.ARW" ? new PhotoMeta(new DateTime(2023, 4, 1, 10, 0, 0), (6000, 4000)) : null;
        public void LoadMeta(Photo photo, int priority, Action<PhotoMeta?> done)
        {
            MetaReads.Add(photo.Name);
            done(new PhotoMeta(new DateTime(2023, 4, 2, 9, 0, 0), (4000, 6000)));
        }
        public void LoadExif(Photo photo, Action<ExifDetail?> done) { }
    }

    [Fact]   // the meta the thumbnail job found is used; only a photo without it gets a second read
    public void ThumbnailMetaSavesTheSecondRead()
    {
        var pipeline = new FakePipeline();
        var lib = new Library(new MemorySettings(), NewMarkStore(), new SidecarWriter(), pipeline);
        lib.Load(new List<Photo> { RealPhoto(0), RealPhoto(1) });

        Assert.Equal(new[] { "IMG_0001.ARW" }, pipeline.MetaReads);
        Assert.Equal(new DateTime(2023, 4, 1, 10, 0, 0), lib.Photos[0].Captured);
        Assert.Equal((4000, 6000), lib.Photos[1].PixelSize);
        Assert.Equal(2, lib.MetaDone);
        Assert.Equal(2, lib.ThumbsDone);
    }
}
