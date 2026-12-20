using System.Text.Json;
using Winnow.Core;
using Xunit;

namespace Winnow.Core.Tests;

/// <summary>Runs the cases in <c>Tests/SharedFixtures</c>, which the Mac tests run too (SharedFixtureTests.swift), so
/// the two apps read and write sidecars by the same rules.</summary>
public class SharedFixtureTests : TempDirTests
{
    private static readonly string Root = FindRoot();

    /// <summary>Walks up from the test binary to the repo's <c>Tests/SharedFixtures</c>.</summary>
    private static string FindRoot()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var candidate = Path.Combine(dir.FullName, "Tests", "SharedFixtures");
            if (Directory.Exists(candidate)) return candidate;
        }
        throw new DirectoryNotFoundException("Tests/SharedFixtures not found above " + AppContext.BaseDirectory);
    }

    private static JsonElement Json(string path) =>
        JsonDocument.Parse(File.ReadAllText(Path.Combine(Root, path))).RootElement;

    private static ColorLabel? Label(JsonElement e) =>
        e.ValueKind == JsonValueKind.String
            ? Enum.GetValues<ColorLabel>().First(l => l.XmpName().Equals(e.GetString(), StringComparison.OrdinalIgnoreCase))
            : null;

    private static ColorLabel? Label(JsonElement c, string key) => c.TryGetProperty(key, out var v) ? Label(v) : null;
    private static int? Int(JsonElement c, string key) =>
        c.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt32() : null;

    [Fact]
    public void LabelNames()
    {
        foreach (var c in Json("labels.json").EnumerateObject())
            Assert.True(ColorLabels.FromXmpName(c.Name) == Label(c.Value), $"label name \"{c.Name}\"");
    }

    [Fact]
    public void ReadingSidecars()
    {
        var cases = Json("xmp/read/cases.json").EnumerateArray().ToList();
        Assert.NotEmpty(cases);
        foreach (var c in cases)
        {
            var file = c.GetProperty("file").GetString()!;
            var values = XmpSidecar.Read(Path.Combine(Root, "xmp", "read", file));
            Assert.True(values is not null, file);
            Assert.True(values!.Value.Label == Label(c, "label"), $"{file}: label {values.Value.Label}");
            Assert.True(values.Value.Rating == Int(c, "rating"), $"{file}: rating {values.Value.Rating}");
        }
    }

    [Fact]
    public void WritingSidecars()
    {
        int i = 0;
        foreach (var c in Json("xmp/write/cases.json").EnumerateArray())
        {
            var name = c.GetProperty("name").GetString();
            var sidecar = Path.Combine(Dir, $"photo{i++}.xmp");
            var start = c.GetProperty("start");
            if (start.ValueKind == JsonValueKind.String)
            {
                if (start.GetString() == "@winnow-made-red") XmpSidecar.Write(sidecar, ColorLabel.Red, 0, false);
                else File.Copy(Path.Combine(Root, "xmp", "write", start.GetString()!), sidecar);
            }

            XmpSidecar.Write(sidecar, Label(c, "label"), Int(c, "rating") ?? 0, c.GetProperty("rejected").GetBoolean());

            bool exists = File.Exists(sidecar);
            Assert.True(exists == c.GetProperty("exists").GetBoolean(), $"{name}: file exists = {exists}");
            if (!exists) continue;
            var values = XmpSidecar.Read(sidecar);
            Assert.True(values?.Label == Label(c, "readLabel"), $"{name}: label {values?.Label}");
            Assert.True(values?.Rating == Int(c, "readRating"), $"{name}: rating {values?.Rating}");
            var text = File.ReadAllText(sidecar);
            foreach (var kept in c.GetProperty("keeps").EnumerateArray())
                Assert.True(text.Contains(kept.GetString()!), $"{name}: kept {kept.GetString()}");
        }
    }

    private static TipStep Step(string name) => name switch
    {
        "label" => TipStep.Label, "filter" => TipStep.Filter, "copy" => TipStep.Copy, "done" => TipStep.Done,
        _ => throw new ArgumentException(name),
    };

    private static TipEvent Event(string text) =>
        text.StartsWith("labeled:") ? TipEvent.Labeled(int.Parse(text["labeled:".Length..])) : text switch
        {
            "showedLabeledOnly" => TipEvent.ShowedLabeledOnly, "copied" => TipEvent.Copied, "gotIt" => TipEvent.GotIt,
            "skip" => TipEvent.Skip, "showAgain" => TipEvent.ShowAgain, _ => throw new ArgumentException(text),
        };

    [Fact]
    public void TipRules()
    {
        var root = Json("tips.json");
        var next = root.GetProperty("next").EnumerateArray().ToList();
        Assert.NotEmpty(next);
        foreach (var c in next)
        {
            var got = Core.TipRules.Next(Step(c.GetProperty("step").GetString()!), Event(c.GetProperty("event").GetString()!));
            Assert.True(got == Step(c.GetProperty("expect").GetString()!), c.GetProperty("name").GetString());
        }
        foreach (var c in root.GetProperty("visible").EnumerateArray())
        {
            var got = Core.TipRules.Visible(Step(c.GetProperty("step").GetString()!), c.GetProperty("hasPhotos").GetBoolean(),
                                            c.GetProperty("labeled").GetInt32());
            var e = c.GetProperty("expect");
            Tip? want = e.ValueKind == JsonValueKind.String
                ? e.GetString() switch { "label" => Tip.Label, "filter" => Tip.Filter, _ => Tip.Copy }
                : null;
            Assert.True(got == want, c.GetProperty("name").GetString());
        }
    }
}
