namespace Winnow.Core;

/// <summary>Filesystem helpers behind the folder sidebar. No UI, so they can be tested against temp dirs.</summary>
public static class FolderBrowser
{
    /// <summary>Visible subfolders of <paramref name="path"/> (no hidden/system/dot folders), sorted like Explorer.</summary>
    public static List<string> Subfolders(string path)
    {
        var result = new List<string>();
        try
        {
            var options = new EnumerationOptions { IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System };
            foreach (var dir in new DirectoryInfo(path).EnumerateDirectories("*", options))
            {
                if (dir.Name.StartsWith('.')) continue;
                if (dir.Name.StartsWith('$')) continue;                   // $Recycle.Bin and friends
                result.Add(dir.FullName);
            }
        }
        catch { /* unreadable folder: show nothing */ }
        result.Sort((a, b) => NaturalComparer.Instance.Compare(System.IO.Path.GetFileName(a), System.IO.Path.GetFileName(b)));
        return result;
    }

    public sealed record Place(string Path, string Title, string Glyph);

    /// <summary>Home and the usual places photographers keep things.</summary>
    public static List<Place> Favorites()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var candidates = new List<Place>
        {
            new(home, "Home", "\uE80F"),
            new(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), "Desktop", "\uE8FC"),
            new(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "Pictures", "\uEB9F"),
            new(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Documents", "\uE8A5"),
            new(System.IO.Path.Combine(home, "Downloads"), "Downloads", "\uE896"),
        };
        return candidates.Where(p => !string.IsNullOrEmpty(p.Path) && Directory.Exists(p.Path)).DistinctBy(p => p.Path).ToList();
    }

    public sealed record Volume(string Path, string Name, bool Removable);

    /// <summary>Mounted drives (the system disk, cards, USB drives, network shares).</summary>
    public static List<Volume> Volumes()
    {
        var list = new List<Volume>();
        foreach (var d in DriveInfo.GetDrives())
        {
            try
            {
                if (!d.IsReady) continue;
                var label = string.IsNullOrWhiteSpace(d.VolumeLabel) ? "Local Disk" : d.VolumeLabel;
                list.Add(new Volume(d.RootDirectory.FullName, $"{label} ({d.Name.TrimEnd('\\', '/')})", d.DriveType == DriveType.Removable));
            }
            catch { /* a drive that vanishes mid-query */ }
        }
        return list;
    }

    /// <summary>Create <paramref name="name"/> inside <paramref name="parent"/>; returns the new folder (the existing one if it's already there).</summary>
    public static string CreateFolder(string name, string parent)
    {
        var clean = name.Trim();
        foreach (var c in System.IO.Path.GetInvalidFileNameChars()) clean = clean.Replace(c, '-');
        clean = clean.Trim();
        if (clean.Length == 0 || clean is "." or "..") throw new ArgumentException("That isn't a usable folder name.", nameof(name));
        var path = System.IO.Path.Combine(parent, clean);
        Directory.CreateDirectory(path);
        return path;
    }

    /// <summary>True for a drive root (<c>E:\</c>, <c>/</c>) — where the fallback "look inside subfolders" makes sense.</summary>
    public static bool IsVolumeRoot(string path)
    {
        try
        {
            var full = System.IO.Path.GetFullPath(path);
            var root = System.IO.Path.GetPathRoot(full);
            return !string.IsNullOrEmpty(root) && string.Equals(full.TrimEnd('\\', '/'), root.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    /// <summary>True when <paramref name="folder"/> is <paramref name="root"/> itself or inside it.</summary>
    public static bool IsInside(string root, string folder)
    {
        var r = System.IO.Path.GetFullPath(root).TrimEnd('\\', '/') + System.IO.Path.DirectorySeparatorChar;
        var f = System.IO.Path.GetFullPath(folder).TrimEnd('\\', '/') + System.IO.Path.DirectorySeparatorChar;
        return f.StartsWith(r, StringComparison.OrdinalIgnoreCase);
    }
}
