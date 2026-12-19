using System.Globalization;

namespace Winnow.Core;

/// <summary>Capture time and size stored beside a cached thumbnail ("abc123.jpg" + "abc123.meta"), so the background
/// pass reads each RAW once and a reopened folder reads none: the Mac keeps the same facts inside the cached JPEG.
/// Text, one line: <c>winnow-meta-1|&lt;capture ticks:kind or -&gt;|&lt;width&gt;x&lt;height&gt;</c>. The time is kept
/// exactly as read: camera times carry no zone, and converting them would shift them by the PC's offset.</summary>
public static class ThumbMeta
{
    public const string Marker = "winnow-meta-1";

    public static string Format(PhotoMeta meta)
    {
        var captured = meta.Captured is { } c
            ? c.Ticks.ToString(CultureInfo.InvariantCulture) + ":" + ((int)c.Kind).ToString(CultureInfo.InvariantCulture)
            : "-";
        return $"{Marker}|{captured}|{meta.Size.Width}x{meta.Size.Height}";
    }

    /// <summary>The stored meta, or null for anything else (missing, older format, damaged): then the RAW is read.</summary>
    public static PhotoMeta? Parse(string? text)
    {
        var parts = text?.Trim().Split('|');
        if (parts is not { Length: 3 } || parts[0] != Marker) return null;
        DateTime? captured = null;
        if (parts[1] != "-")
        {
            var time = parts[1].Split(':');
            if (time.Length != 2
                || !long.TryParse(time[0], NumberStyles.None, CultureInfo.InvariantCulture, out var ticks)
                || !int.TryParse(time[1], NumberStyles.None, CultureInfo.InvariantCulture, out var kind)
                || ticks > DateTime.MaxValue.Ticks || kind is < 0 or > 2) return null;
            captured = new DateTime(ticks, (DateTimeKind)kind);
        }
        var dims = parts[2].Split('x');
        if (dims.Length != 2
            || !int.TryParse(dims[0], NumberStyles.None, CultureInfo.InvariantCulture, out var w)
            || !int.TryParse(dims[1], NumberStyles.None, CultureInfo.InvariantCulture, out var h)) return null;
        return new PhotoMeta(captured, (w, h));
    }

    /// <summary>Writes under a temporary name, then renames, so a crash can't leave a half-written file.</summary>
    public static void Save(PhotoMeta meta, string path)
    {
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, Format(meta));
        File.Move(tmp, path, overwrite: true);
    }

    public static PhotoMeta? Load(string path)
    {
        try { return File.Exists(path) ? Parse(File.ReadAllText(path)) : null; }
        catch { return null; }
    }
}
