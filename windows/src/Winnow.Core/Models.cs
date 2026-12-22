namespace Winnow.Core;

/// <summary>The eight color classes, bound to the number keys 1–8 (rainbow order).
/// Red / Yellow / Green / Blue / Purple use the names Lightroom and Bridge write to
/// <c>xmp:Label</c>, so those five round-trip with Adobe tools.</summary>
public enum ColorLabel { Red = 1, Orange, Yellow, Green, Blue, Purple, Pink, Gray }

public static class ColorLabels
{
    public static readonly IReadOnlyList<ColorLabel> All = Enum.GetValues<ColorLabel>();

    public static string DisplayName(this ColorLabel label) => label.ToString();

    public static string XmpName(this ColorLabel label) => label.ToString();

    /// <summary>sRGB color, the same palette as the macOS app.</summary>
    public static (byte R, byte G, byte B) Rgb(this ColorLabel label) => label switch
    {
        ColorLabel.Red => (255, 69, 59),
        ColorLabel.Orange => (255, 158, 10),
        ColorLabel.Yellow => (255, 214, 10),
        ColorLabel.Green => (51, 199, 89),
        ColorLabel.Blue => (10, 133, 255),
        ColorLabel.Purple => (191, 89, 242),
        ColorLabel.Pink => (255, 99, 130),
        _ => (153, 153, 158),
    };

    /// <summary>True when dark text reads better than white on this color.</summary>
    public static bool UsesDarkText(this ColorLabel label) =>
        label is ColorLabel.Yellow or ColorLabel.Orange or ColorLabel.Green or ColorLabel.Gray or ColorLabel.Pink;

    /// <summary>Accepts our names plus Bridge's default label names.</summary>
    public static ColorLabel? FromXmpName(string? raw)
    {
        switch ((raw ?? "").Trim().ToLowerInvariant())
        {
            case "red": case "select": return ColorLabel.Red;
            case "orange": return ColorLabel.Orange;
            case "yellow": case "second": return ColorLabel.Yellow;
            case "green": case "approved": return ColorLabel.Green;
            case "blue": case "review": return ColorLabel.Blue;
            case "purple": case "to do": case "todo": return ColorLabel.Purple;
            case "pink": case "magenta": return ColorLabel.Pink;
            case "gray": case "grey": return ColorLabel.Gray;
            default: return null;
        }
    }
}

/// <summary>What we remember about a photo's culling decision.</summary>
public readonly record struct MarkState(int? Label, int Rating, bool Rejected)
{
    public bool IsEmpty => Label is null && Rating == 0 && !Rejected;
}

public sealed class Photo
{
    /// <summary>Index into <see cref="Library.Photos"/>. Stable until photos are deleted, when the list is re-packed.</summary>
    public int Id { get; set; }
    public required string Path { get; init; }
    public required long FileSize { get; init; }
    public required DateTime Modified { get; init; }
    public bool IsRaw { get; init; }

    /// <summary>Same-name JPEG/HEIC sitting next to a RAW (travels with it on export).</summary>
    public List<string> Companions { get; init; } = new();
    /// <summary>Existing XMP sidecar, if any.</summary>
    public string? Sidecar { get; set; }

    public DateTime? Captured { get; set; }
    /// <summary>Pixel size; (0,0) until metadata has been read.</summary>
    public (int Width, int Height) PixelSize { get; set; }

    public ColorLabel? Label { get; set; }
    public int Rating { get; set; }
    public bool Rejected { get; set; }

    public string Name => System.IO.Path.GetFileName(Path);
    public string Stem => System.IO.Path.GetFileNameWithoutExtension(Path);
    public string Directory => System.IO.Path.GetDirectoryName(Path) ?? "";

    public string Fingerprint =>
        $"{Name}|{FileSize}|{new DateTimeOffset(Modified.ToUniversalTime()).ToUnixTimeSeconds()}";

    /// <summary>Which exact file this is: path, size and modified second. Unlike <see cref="Id"/> (a position that
    /// shifts when photos are removed) it stays true across a wait, and unlike the path alone it tells two cards'
    /// DSC00001.ARW apart.</summary>
    public string Identity =>
        $"{Path}|{FileSize}|{new DateTimeOffset(Modified.ToUniversalTime()).ToUnixTimeSeconds()}";

    public DateTime SortDate => Captured ?? Modified;

    public MarkState MarkState
    {
        get => new(Label is { } l ? (int)l : null, Rating, Rejected);
        set
        {
            Label = value.Label is { } v && Enum.IsDefined(typeof(ColorLabel), v) ? (ColorLabel)v : null;
            Rating = value.Rating;
            Rejected = value.Rejected;
        }
    }
}

public static class FileKinds
{
    public static readonly HashSet<string> Raw = new(StringComparer.OrdinalIgnoreCase)
    {
        "arw", "cr2", "cr3", "crw", "nef", "nrw", "dng", "raf", "orf", "rw2", "rwl",
        "pef", "srw", "3fr", "fff", "erf", "kdc", "dcr", "mrw", "mef", "mos", "iiq",
        "x3f", "srf", "sr2", "gpr", "raw",
    };

    /// <summary>Ordinary images shown on their own (or as companions when a RAW has the same name).</summary>
    public static readonly HashSet<string> Image = new(StringComparer.OrdinalIgnoreCase)
    {
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff",
    };

    /// <summary>Subset of <see cref="Image"/> that counts as a RAW+JPEG companion.</summary>
    public static readonly HashSet<string> CompanionKinds = new(StringComparer.OrdinalIgnoreCase)
    {
        "jpg", "jpeg", "heic", "heif",
    };

    public static string Ext(string path) => System.IO.Path.GetExtension(path).TrimStart('.');
    public static bool IsRaw(string ext) => Raw.Contains(ext.TrimStart('.'));
    public static bool IsSupported(string ext) => IsRaw(ext) || Image.Contains(ext.TrimStart('.'));
}

public enum ViewMode { Grid, Loupe }

public enum SortKey { Name, CaptureTime, Modified, FileSize }

public static class SortKeys
{
    public static string DisplayName(this SortKey key) => key switch
    {
        SortKey.Name => "File Name",
        SortKey.CaptureTime => "Capture Time",
        SortKey.FileSize => "File Size",
        _ => "Date Modified",
    };
}

/// <summary>Which photos the grid shows. Colors are a bit mask (bit n = <see cref="ColorLabel"/> n).</summary>
public readonly record struct PhotoFilter(
    int ColorMask = 0,
    bool OnlyLabeled = false,
    bool OnlyUnlabeled = false,
    int MinRating = 0,
    bool HideRejected = false,
    string? FileType = null)
{
    /// <summary><see cref="FileType"/> value meaning "any RAW format".</summary>
    public const string AnyRaw = "RAW";

    public bool IsActive => ColorMask != 0 || OnlyLabeled || OnlyUnlabeled || MinRating > 0 || HideRejected || FileType is not null;

    /// <summary>Whether "Delete N…" (everything shown) is offered. Never with a star filter on: those are photos you chose to rate.</summary>
    public bool OffersDeleteShown => OnlyUnlabeled && MinRating == 0;

    /// <summary>The star filter in words: "Any Stars", "★★★ and up", "★★★★★".</summary>
    public static string StarsTitle(int rating) =>
        rating <= 0 ? "Any Stars" : new string('★', rating) + (rating < 5 ? " and up" : "");

    /// <summary>A photo's type as the filter sees it: its extension in capitals ("ARW", "JPG").</summary>
    public static string TypeOf(Photo p) => FileKinds.Ext(p.Path).ToUpperInvariant();

    private bool TypeMatches(Photo p) => FileType switch
    {
        null => true,
        AnyRaw => p.IsRaw,
        var t => TypeOf(p) == t,
    };

    public bool HasColor(ColorLabel label) => (ColorMask & (1 << (int)label)) != 0;

    public PhotoFilter ToggleColor(ColorLabel label) => this with { ColorMask = ColorMask ^ (1 << (int)label) };

    public bool Matches(Photo p)
    {
        if (!TypeMatches(p)) return false;
        if (HideRejected && p.Rejected) return false;
        if (p.Rating < MinRating) return false;
        if (ColorMask != 0) return p.Label is { } l && HasColor(l);
        if (OnlyLabeled && p.Label is null) return false;
        if (OnlyUnlabeled && p.Label is not null) return false;
        return true;
    }
}

/// <summary>User preferences the model needs. The app persists them; tests use <see cref="MemorySettings"/>.</summary>
public interface ILibrarySettings
{
    bool WriteSidecars { get; }
    bool AdvanceAfterLabel { get; set; }
    bool IncludeSubfolders { get; }
}

public sealed class MemorySettings : ILibrarySettings
{
    public bool WriteSidecars { get; set; } = true;
    public bool AdvanceAfterLabel { get; set; } = true;
    public bool IncludeSubfolders { get; set; }
}
