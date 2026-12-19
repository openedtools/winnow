using System.Text.RegularExpressions;

namespace Winnow.Core;

/// <summary>Orders strings the way a file manager does: "IMG_2" before "IMG_10", case-insensitive.</summary>
public sealed class NaturalComparer : IComparer<string>
{
    public static readonly NaturalComparer Instance = new();

    public int Compare(string? x, string? y)
    {
        if (ReferenceEquals(x, y)) return 0;
        if (x is null) return -1;
        if (y is null) return 1;
        int i = 0, j = 0;
        while (i < x.Length && j < y.Length)
        {
            if (char.IsDigit(x[i]) && char.IsDigit(y[j]))
            {
                int si = i, sj = j;
                while (i < x.Length && char.IsDigit(x[i])) i++;
                while (j < y.Length && char.IsDigit(y[j])) j++;
                var a = x.AsSpan(si, i - si).TrimStart('0');
                var b = y.AsSpan(sj, j - sj).TrimStart('0');
                if (a.Length != b.Length) return a.Length < b.Length ? -1 : 1;
                int c = a.SequenceCompareTo(b);
                if (c != 0) return c < 0 ? -1 : 1;
            }
            else
            {
                int c = char.ToUpperInvariant(x[i]).CompareTo(char.ToUpperInvariant(y[j]));
                if (c != 0) return c < 0 ? -1 : 1;
                i++; j++;
            }
        }
        return (x.Length - i).CompareTo(y.Length - j);
    }
}

public static class FolderScanner
{
    /// <summary>Lists supported photos in <paramref name="root"/>. Blocking — call off the UI thread.
    /// RAW+JPEG pairs collapse into one photo (the JPEG becomes a companion).</summary>
    public static List<Photo> Scan(string root, bool recursive, MarkStore? marks = null)
    {
        var photos = new List<Photo>();
        if (!Directory.Exists(root)) return photos;

        var options = new EnumerationOptions
        {
            RecurseSubdirectories = recursive,
            IgnoreInaccessible = true,
            AttributesToSkip = FileAttributes.Hidden | FileAttributes.System,
            ReturnSpecialDirectories = false,
        };

        var entries = new List<FileInfo>();
        var xmps = new Dictionary<string, string>();          // "dir/stem" or "dir/name.ext" (lowercased) → sidecar path

        foreach (var file in new DirectoryInfo(root).EnumerateFiles("*", options))
        {
            if (IsHiddenByName(root, file.FullName)) continue;
            var ext = file.Extension.TrimStart('.');
            if (ext.Equals("xmp", StringComparison.OrdinalIgnoreCase))
                xmps[Key(file.DirectoryName!, System.IO.Path.GetFileNameWithoutExtension(file.Name))] = file.FullName;
            else if (FileKinds.IsSupported(ext))
                entries.Add(file);
        }

        // Group by directory + stem so RAW+JPEG pairs can be merged.
        var groups = new Dictionary<string, List<FileInfo>>();
        foreach (var e in entries)
        {
            var key = Key(e.DirectoryName!, System.IO.Path.GetFileNameWithoutExtension(e.Name));
            if (!groups.TryGetValue(key, out var list)) groups[key] = list = new();
            list.Add(e);
        }

        foreach (var (key, group) in groups)
        {
            var raws = group.Where(f => FileKinds.IsRaw(f.Extension)).ToList();
            if (raws.Count == 0)
            {
                foreach (var f in group) photos.Add(Make(f, false, new(), key, xmps, marks));
            }
            else
            {
                var companions = group.Where(f => FileKinds.CompanionKinds.Contains(f.Extension.TrimStart('.'))).Select(f => f.FullName).ToList();
                var others = group.Where(f => !FileKinds.IsRaw(f.Extension) && !FileKinds.CompanionKinds.Contains(f.Extension.TrimStart('.'))).ToList();
                foreach (var f in raws) photos.Add(Make(f, true, companions, key, xmps, marks));
                foreach (var f in others) photos.Add(Make(f, false, new(), key, xmps, marks));
            }
        }

        photos.Sort((a, b) =>
        {
            int d = NaturalComparer.Instance.Compare(a.Directory, b.Directory);
            return d != 0 ? d : NaturalComparer.Instance.Compare(a.Name, b.Name);
        });
        for (int i = 0; i < photos.Count; i++) photos[i].Id = i;

        // Restore saved decisions. Reading thousands of sidecars one by one was most of a card scan's time on the
        // Mac, so they're read in parallel; each photo is written by exactly one iteration.
        Parallel.ForEach(photos, p => p.MarkState = SavedState(p, marks));
        return photos;
    }

    private static string Key(string dir, string stemOrName) => (dir + "/" + stemOrName).ToLowerInvariant();

    /// <summary>Dot-files (e.g. macOS "._DSC0001.ARW" resource forks on a card) and dot-folders are skipped.</summary>
    private static bool IsHiddenByName(string root, string fullPath)
    {
        var rel = System.IO.Path.GetRelativePath(root, fullPath);
        foreach (var segment in rel.Split(System.IO.Path.DirectorySeparatorChar, System.IO.Path.AltDirectorySeparatorChar))
            if (segment.StartsWith('.')) return true;
        return false;
    }

    private static Photo Make(FileInfo file, bool raw, List<string> companions, string key,
                              Dictionary<string, string> xmps, MarkStore? marks)
    {
        var sidecar = xmps.GetValueOrDefault(key)
                      ?? xmps.GetValueOrDefault(Key(file.DirectoryName!, file.Name));
        var p = new Photo
        {
            Path = file.FullName,
            FileSize = file.Length,
            Modified = file.LastWriteTimeUtc,
            IsRaw = raw,
            Companions = companions,
            Sidecar = sidecar,
        };
        return p;
    }

    /// <summary>Decisions: sidecar wins where it has an opinion, local store fills the gaps.</summary>
    private static MarkState SavedState(Photo p, MarkStore? marks)
    {
        var state = marks?.State(p.Fingerprint) ?? new MarkState(null, 0, false);
        if (p.Sidecar is { } sidecar && XmpSidecar.Read(sidecar) is { } values)
        {
            if (values.Label is { } label) state = state with { Label = (int)label };
            if (values.Rating is { } rating)
                state = rating < 0 ? state with { Rejected = true } : state with { Rating = rating, Rejected = false };
        }
        return state;
    }
}
