namespace Winnow.Core;

public enum DeleteMode { Trash, Permanent }

/// <summary>Moves a file to the Recycle Bin / Trash, or deletes it for good. The app supplies the
/// Recycle Bin implementation; <see cref="PermanentRemover"/> works everywhere.</summary>
public interface IFileRemover
{
    void Remove(string path, DeleteMode mode);
}

public sealed class PermanentRemover : IFileRemover
{
    public void Remove(string path, DeleteMode mode)
    {
        if (mode == DeleteMode.Trash) throw new NotSupportedException("This platform has no Recycle Bin support wired up.");
        File.Delete(path);
    }
}

/// <summary>Deletes photos from disk — the "clear the rejects off the card" half of culling.
/// Deliberately conservative: a photo's RAW goes first and its sidecar / paired JPEG are only touched
/// once the RAW is gone, so a failed delete never strips a photo of its labels; the default is the
/// Recycle Bin; failures are collected, never swallowed, and never stop the rest.</summary>
public static class CardCleaner
{
    public sealed record Plan(IReadOnlyList<Photo> Photos, IReadOnlyList<string> Files, long Bytes, int Marked)
    {
        public int Count => Photos.Count;
    }

    public sealed class Outcome
    {
        /// <summary><see cref="Photo.Id"/>s whose main file is gone.</summary>
        public HashSet<int> Deleted { get; } = new();
        /// <summary><see cref="Photo.Identity"/> of each photo whose main file is gone. Ids can change while a delete
        /// runs (another delete finishing renumbers them), identities can't.</summary>
        public HashSet<string> DeletedIdentities { get; } = new();
        public List<string> Failures { get; } = new();
        public long Bytes { get; set; }
    }

    /// <summary>Every file that belongs to a photo: the RAW, its paired JPEG(s), its XMP sidecar.</summary>
    public static List<string> FilesFor(Photo photo)
    {
        var files = new List<string> { photo.Path };
        files.AddRange(photo.Companions);
        var sidecar = photo.Sidecar ?? XmpSidecar.PathFor(photo.Path);
        if (File.Exists(sidecar)) files.Add(sidecar);
        return files;
    }

    private static long SizeOf(string path)
    {
        try { return new FileInfo(path).Length; } catch { return 0; }
    }

    public static Plan MakePlan(IReadOnlyList<Photo> photos)
    {
        var files = new List<string>();
        long bytes = 0;
        foreach (var p in photos)
            foreach (var f in FilesFor(p)) { files.Add(f); bytes += SizeOf(f); }
        int marked = photos.Count(p => p.Label is not null || p.Rating > 0);
        return new Plan(photos, files, bytes, marked);
    }

    /// <summary>Photos in <paramref name="all"/> that were not copied and carry no label or rating —
    /// fair game once the keepers are safely somewhere else. Rejected photos count as leftovers.</summary>
    public static List<Photo> Leftovers(IEnumerable<Photo> all, IEnumerable<Photo> exported)
    {
        var kept = exported.Select(p => p.Id).ToHashSet();
        return all.Where(p => !kept.Contains(p.Id) && p.Label is null && p.Rating == 0).ToList();
    }

    public static Outcome Delete(IReadOnlyList<Photo> photos, DeleteMode mode, IFileRemover remover,
                                 Action<int, int>? progress = null)
    {
        var outcome = new Outcome();
        for (int i = 0; i < photos.Count; i++)
        {
            var photo = photos[i];
            progress?.Invoke(i, photos.Count);
            long size = SizeOf(photo.Path);
            try { remover.Remove(photo.Path, mode); }
            catch (Exception e)
            {
                outcome.Failures.Add($"{photo.Name}: {e.Message}");
                continue;                                       // keep its sidecar and JPEG
            }
            outcome.Deleted.Add(photo.Id);
            outcome.DeletedIdentities.Add(photo.Identity);
            outcome.Bytes += size;

            var rest = new List<string>(photo.Companions);
            var sidecar = photo.Sidecar ?? XmpSidecar.PathFor(photo.Path);
            if (File.Exists(sidecar)) rest.Add(sidecar);
            foreach (var path in rest)
            {
                long extra = SizeOf(path);
                try { remover.Remove(path, mode); outcome.Bytes += extra; }
                catch (Exception e) { outcome.Failures.Add($"{System.IO.Path.GetFileName(path)}: {e.Message}"); }
            }
        }
        progress?.Invoke(photos.Count, photos.Count);
        return outcome;
    }

    /// <summary>Off the calling thread; the task completes with the outcome.</summary>
    public static Task<Outcome> DeleteAsync(IReadOnlyList<Photo> photos, DeleteMode mode, IFileRemover remover,
                                            Action<int, int>? progress = null)
        => Task.Run(() => Delete(photos, mode, remover, progress));

    /// <summary>The volume a file lives on and whether it has no Recycle Bin — removable media (a card) or a network share,
    /// where Windows deletes for good instead of moving files to the bin.</summary>
    public static (string Name, bool External) VolumeInfo(string path)
    {
        try
        {
            var root = System.IO.Path.GetPathRoot(System.IO.Path.GetFullPath(path));
            if (!string.IsNullOrEmpty(root))
            {
                var drive = new DriveInfo(root);
                string label = "";
                try { label = drive.VolumeLabel; } catch { }
                var name = string.IsNullOrWhiteSpace(label) ? root : $"{label} ({root.TrimEnd('\\', '/')})";
                return (name, drive.DriveType is DriveType.Removable or DriveType.Network);
            }
        }
        catch { }
        return (System.IO.Path.GetDirectoryName(path) ?? path, false);
    }
}
