using System.Text.Json;
using Winnow.Core;

namespace Winnow.Core.Tests;

/// <summary><see cref="PhotoStamp"/> is the one "same photo" key. Its string form keys the image caches and job
/// queues, and its JSON form is saved with unwritten sidecars, so both must stay exactly as they are.</summary>
public class PhotoStampTests
{
    [Fact]
    public void TheKeyIsPathSizeAndModifiedSecond()
    {
        var stamp = new PhotoStamp(@"E:\DCIM\100MSDCF\DSC00001.ARW", 25_000_000, 1_700_000_000);
        Assert.Equal(@"E:\DCIM\100MSDCF\DSC00001.ARW|25000000|1700000000", stamp.Key);
        Assert.Equal(stamp.Path, PhotoStamp.PathOfKey(stamp.Key));
    }

    [Fact]
    public void APhotosStampIsItsPathSizeAndWholeModifiedSecond()
    {
        var photo = new Photo
        {
            Path = @"E:\A|B\x.ARW", FileSize = 1234,
            Modified = DateTimeOffset.FromUnixTimeMilliseconds(1_700_000_000_750).UtcDateTime,
        };
        Assert.Equal(new PhotoStamp(@"E:\A|B\x.ARW", 1234, 1_700_000_000), photo.Stamp);
        Assert.Equal(@"E:\A|B\x.ARW|1234|1700000000", photo.Stamp.Key);
        Assert.Equal(@"E:\A|B\x.ARW", PhotoStamp.PathOfKey(photo.Stamp.Key));
    }

    [Fact]   // two cards' DSC00001.ARW, same path, are different photos
    public void SamePathOnAnotherCardIsADifferentPhoto()
    {
        var a = new PhotoStamp(@"E:\DCIM\DSC00001.ARW", 25_000_000, 1_700_000_000);
        var b = a with { ModifiedSecond = 1_700_090_000 };
        Assert.NotEqual(a, b);
        Assert.NotEqual(a.Key, b.Key);
        Assert.Contains(a, new HashSet<PhotoStamp> { new(@"E:\DCIM\DSC00001.ARW", 25_000_000, 1_700_000_000) });
    }

    [Fact]   // a label write saved before this type moved still loads after an update
    public void ASavedUnwrittenSidecarFromBeforeStillDecodes()
    {
        const string saved = """
            {"E:\\DCIM\\A.xmp":{"Photo":{"Path":"E:\\DCIM\\A.ARW","Size":100,"ModifiedSecond":1000000},
             "Label":5,"Rating":3,"Rejected":false,"SidecarModified":-1,"VolumeLabel":"Untitled"}}
            """;
        var jobs = JsonSerializer.Deserialize<Dictionary<string, UnwrittenSidecar>>(saved)!;
        var job = jobs[@"E:\DCIM\A.xmp"];
        Assert.Equal(new PhotoStamp(@"E:\DCIM\A.ARW", 100, 1_000_000), job.Photo);
        Assert.Equal(ColorLabel.Blue, job.Label);
        Assert.Equal(3, job.Rating);
        Assert.Equal(-1, job.SidecarModified);
        Assert.Equal("Untitled", job.VolumeLabel);
    }

    [Fact]   // and it is written in the same shape as before: the key is not saved. (IsPresent always was; it is
             // ignored on reading.)
    public void AStampSerializesInTheSameShapeAsBefore()
    {
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(new PhotoStamp(@"E:\a.ARW", 1, 2)));
        Assert.Equal(new[] { "IsPresent", "ModifiedSecond", "Path", "Size" },
                     doc.RootElement.EnumerateObject().Select(p => p.Name).OrderBy(n => n, StringComparer.Ordinal));
    }
}
