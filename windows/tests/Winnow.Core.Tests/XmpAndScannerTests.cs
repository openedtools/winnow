using System.Xml.Linq;
using Winnow.Core;

namespace Winnow.Core.Tests;

public class XmpSidecarTests : TempDirTests
{
    [Fact]
    public void CreatesSidecarWithLabelAndRating()
    {
        var xmp = Path.Combine(Dir, "A.xmp");
        XmpSidecar.Write(xmp, ColorLabel.Red, 3, false);

        var values = XmpSidecar.Read(xmp);
        Assert.NotNull(values);
        Assert.Equal(ColorLabel.Red, values!.Value.Label);
        Assert.Equal(3, values.Value.Rating);
        XDocument.Load(xmp);                        // must be well-formed XML so Lightroom / Bridge accept it
    }

    [Fact]
    public void RejectedIsWrittenAsMinusOne()
    {
        var xmp = Path.Combine(Dir, "A.xmp");
        XmpSidecar.Write(xmp, null, 4, true);
        Assert.Equal(-1, XmpSidecar.Read(xmp)?.Rating);
    }

    [Fact]
    public void NothingToWriteCreatesNoFile()
    {
        var xmp = Path.Combine(Dir, "A.xmp");
        XmpSidecar.Write(xmp, null, 0, false);
        Assert.False(File.Exists(xmp));
    }

    [Fact]
    public void ClearingEverythingRemovesOurOwnSidecar()
    {
        var xmp = Path.Combine(Dir, "A.xmp");
        XmpSidecar.Write(xmp, ColorLabel.Blue, 0, false);
        Assert.True(File.Exists(xmp));
        XmpSidecar.Write(xmp, null, 0, false);
        Assert.False(File.Exists(xmp));             // an empty Winnow-made sidecar is just clutter
    }

    /// <summary>The important one: sidecars written by Lightroom carry develop settings. Never lose them.</summary>
    [Fact]
    public void EditsExistingLightroomSidecarWithoutClobberingIt()
    {
        var lightroom = """
            <?xpacket begin="@BOM@" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about=""
                xmlns:xmp="http://ns.adobe.com/xap/1.0/"
                xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
               xmp:Rating="2"
               crs:Exposure2012="+0.65"
               crs:Contrast2012="+12">
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """.Replace("@BOM@", "﻿");
        var xmp = WriteText("L.xmp", lightroom);

        XmpSidecar.Write(xmp, ColorLabel.Green, 5, false);

        var text = File.ReadAllText(xmp);
        Assert.Contains("crs:Exposure2012=\"+0.65\"", text);        // develop settings must survive
        Assert.Contains("crs:Contrast2012=\"+12\"", text);
        Assert.Contains("xmp:Rating=\"5\"", text);
        Assert.DoesNotContain("xmp:Rating=\"2\"", text);
        Assert.Equal(ColorLabel.Green, XmpSidecar.Read(xmp)?.Label);
        XDocument.Load(xmp);

        // Clearing the label removes only the label; the file (not ours) stays.
        XmpSidecar.Write(xmp, null, 5, false);
        Assert.Null(XmpSidecar.Read(xmp)?.Label);
        Assert.Contains("crs:Exposure2012", File.ReadAllText(xmp));
    }

    [Fact]
    public void HandlesElementFormLabels()
    {
        const string xml = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Label>Yellow</xmp:Label></rdf:Description>
            </rdf:RDF></x:xmpmeta>
            """;
        var xmp = WriteText("E.xmp", xml);
        Assert.Equal(ColorLabel.Yellow, XmpSidecar.Read(xmp)?.Label);
        XmpSidecar.Write(xmp, ColorLabel.Purple, 0, false);
        Assert.Equal(ColorLabel.Purple, XmpSidecar.Read(xmp)?.Label);
        Assert.DoesNotContain("Yellow", File.ReadAllText(xmp));
    }

    [Fact]
    public void BridgeLabelNamesMap()
    {
        Assert.Equal(ColorLabel.Red, ColorLabels.FromXmpName("Select"));
        Assert.Equal(ColorLabel.Green, ColorLabels.FromXmpName("Approved"));
        Assert.Equal(ColorLabel.Blue, ColorLabels.FromXmpName("  review "));
        Assert.Null(ColorLabels.FromXmpName("nonsense"));
    }

    [Fact]
    public void DefaultSidecarPathSwapsTheExtension()
    {
        Assert.Equal(Path.Combine("card", "DCIM", "DSC0001.xmp"), XmpSidecar.PathFor(Path.Combine("card", "DCIM", "DSC0001.ARW")));
    }
}

public class FolderScannerTests : TempDirTests
{
    private List<Photo> Scan(bool recursive = false) => FolderScanner.Scan(Dir, recursive);

    [Fact]
    public void FindsSupportedFilesAndIgnoresJunk()
    {
        Touch("DSC0001.ARW"); Touch("DSC0002.CR3"); Touch("DSC0003.jpg");
        Touch("notes.txt"); Touch("movie.mov"); Touch(".hidden.ARW"); Touch("._DSC0001.ARW");
        Assert.Equal(new[] { "DSC0001.ARW", "DSC0002.CR3", "DSC0003.jpg" }, Scan().Select(p => p.Name));
    }

    [Fact]
    public void SortsNaturally()
    {
        Touch("IMG_10.ARW"); Touch("IMG_2.ARW"); Touch("IMG_1.ARW");
        Assert.Equal(new[] { "IMG_1.ARW", "IMG_2.ARW", "IMG_10.ARW" }, Scan().Select(p => p.Name));
    }

    [Fact]
    public void RawPlusJpegCollapsesIntoOnePhoto()
    {
        Touch("A.ARW"); Touch("A.JPG"); Touch("B.ARW"); Touch("C.jpg");
        var photos = Scan();
        Assert.Equal(new[] { "A.ARW", "B.ARW", "C.jpg" }, photos.Select(p => p.Name));
        Assert.Equal(new[] { "A.JPG" }, photos[0].Companions.Select(Path.GetFileName));
        Assert.Empty(photos[1].Companions);
        Assert.False(photos[2].IsRaw);
    }

    [Fact]
    public void RecursiveFlag()
    {
        Touch("top.ARW"); Touch(Path.Combine("100MSDCF", "inner.ARW"));
        Assert.Single(Scan(false));
        Assert.Equal(2, Scan(true).Count);
    }

    [Fact]
    public void RestoresDecisionsFromSidecar()
    {
        Touch("A.ARW"); Touch("B.ARW"); Touch("C.ARW");
        XmpSidecar.Write(Path.Combine(Dir, "A.xmp"), ColorLabel.Red, 4, false);
        XmpSidecar.Write(Path.Combine(Dir, "B.xmp"), null, 0, true);
        var photos = Scan();
        Assert.Equal(ColorLabel.Red, photos[0].Label); Assert.Equal(4, photos[0].Rating);
        Assert.True(photos[1].Rejected);
        Assert.Null(photos[2].Label); Assert.Equal(0, photos[2].Rating);
        Assert.NotNull(photos[0].Sidecar);
        Assert.Null(photos[2].Sidecar);
    }

    [Fact]
    public void FindsDarktableStyleSidecars()
    {
        Touch("A.ARW");
        XmpSidecar.Write(Path.Combine(Dir, "A.ARW.xmp"), ColorLabel.Blue, 0, false);
        Assert.Equal(ColorLabel.Blue, Scan().First().Label);
    }

    [Fact]
    public void IdsAreIndicesIntoTheList()
    {
        Touch("A.ARW"); Touch("B.ARW"); Touch("C.ARW");
        Assert.Equal(new[] { 0, 1, 2 }, Scan().Select(p => p.Id));
    }

    [Fact]
    public void FillsGapsFromTheLocalMarkStore()
    {
        var path = Touch("A.ARW");
        var first = Scan().Single();
        var marks = NewMarkStore();
        marks.Set(new MarkState((int)ColorLabel.Green, 2, false), first.Fingerprint);
        var again = FolderScanner.Scan(Dir, false, marks).Single();
        Assert.Equal(ColorLabel.Green, again.Label);
        Assert.Equal(2, again.Rating);
        Assert.Equal(path, again.Path);
    }

    [Fact]
    public void NaturalComparerIgnoresCaseAndLeadingZeros()
    {
        var c = NaturalComparer.Instance;
        Assert.True(c.Compare("img_2", "IMG_10") < 0);
        Assert.True(c.Compare("a002", "a10") < 0);
        Assert.Equal(0, c.Compare("ABC", "abc"));
        Assert.True(c.Compare("a", "a1") < 0);
    }
}
