using System.Text.Json.Serialization;

namespace Winnow.Core;

/// <summary>Which exact file a photo is: path, size and modified second. The one "same photo" key in the app.
/// <see cref="Photo.Id"/> is only a position in the list and shifts when photos are removed; a path alone is not
/// enough either, since every camera card has a DCIM\100MSDCF\DSC00001.ARW and a different card can get the same
/// drive letter. A stamp stays true across a wait (a delete finishing later, a card pulled and put back) and tells
/// two cards' files apart. Saved inside <see cref="UnwrittenSidecar"/>, so its three fields keep their names.</summary>
public sealed record PhotoStamp(string Path, long Size, long ModifiedSecond)
{
    /// <summary>"path|size|modifiedSecond": the string form, for caches and job queues keyed by text. Read it back
    /// only through <see cref="PathOfKey"/>; a path may itself contain "|". Not saved: only the three fields are.</summary>
    [JsonIgnore]
    public string Key => $"{Path}|{Size}|{ModifiedSecond}";

    /// <summary>"C:\A.ARW|1234|1700000000" → "C:\A.ARW": a <see cref="Key"/>'s path, read from the right.</summary>
    public static string PathOfKey(string key)
    {
        var rest = key;
        for (int i = 0; i < 2; i++) { int bar = rest.LastIndexOf('|'); if (bar >= 0) rest = rest[..bar]; }
        return rest;
    }

    /// <summary>What is at <paramref name="path"/> now, or null if nothing is.</summary>
    public static PhotoStamp? Current(string path)
    {
        var info = new FileInfo(path);
        return info.Exists
            ? new PhotoStamp(path, info.Length, new DateTimeOffset(info.LastWriteTimeUtc).ToUnixTimeSeconds())
            : null;
    }

    /// <summary>True when this exact photo is there again, unchanged.</summary>
    public bool IsPresent => Current(Path) == this;

    /// <summary>The same photo looked for on drive <paramref name="root"/> ("F:\"): a card that comes back can get a
    /// different drive letter.</summary>
    public PhotoStamp OnDrive(string root) =>
        this with { Path = System.IO.Path.Combine(root, PathOnDrive(Path)) };

    /// <summary>"E:\DCIM\A.ARW" → "DCIM\A.ARW"; the drive itself → "".</summary>
    public static string PathOnDrive(string path)
    {
        var root = System.IO.Path.GetPathRoot(path) ?? "";
        return path.Length > root.Length ? path[root.Length..].TrimStart('\\', '/') : "";
    }

    /// <summary>True for a drive's root ("F:\"), the only place a card can come back under a new letter.</summary>
    public static bool IsDriveRoot(string folder)
    {
        var root = System.IO.Path.GetPathRoot(folder);
        return !string.IsNullOrEmpty(root)
            && System.IO.Path.TrimEndingDirectorySeparator(root) == System.IO.Path.TrimEndingDirectorySeparator(folder);
    }
}
