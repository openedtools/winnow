namespace Winnow.Core;

/// <summary>
/// Copies the keepers somewhere else. Always a copy — originals are never moved or deleted.
/// Each file is written under a hidden temporary name and renamed into place only after its size checks out, so a
/// copy cut short (card pulled, disk full, PC asleep) never leaves a broken file under a real photo's name. When the
/// card or the destination goes away, or the destination fills up, the job stops with one plain reason
/// (<see cref="StopReason"/>) instead of failing every remaining photo. Mirrors the macOS ExportJob.
/// </summary>
/// <param name="renderer">Makes the pictures when copying as JPG; not needed for copying originals.</param>
public sealed class ExportJob(IJpegRenderer? renderer = null)
{
    public enum JobState { Idle, Running, Finished, Cancelled }

    public sealed class Options
    {
        public bool IncludeSidecars { get; set; } = true;
        public bool IncludeCompanions { get; set; } = true;
        /// <summary>Also stamp the label/rating into an XMP sidecar next to each copy.</summary>
        public bool EmbedMarks { get; set; } = true;
        /// <summary>As JPGs, the paired JPEG stays behind: it would be a second picture of the same photo under the
        /// same name.</summary>
        public CopyFormat Format { get; set; } = CopyFormat.Originals;
    }

    private readonly object gate = new();
    private volatile bool cancelFlag;

    public JobState State { get; private set; } = JobState.Idle;
    public int Done { get; private set; }
    public int Total { get; private set; }
    public int Copied { get; private set; }
    public int Skipped { get; private set; }
    public List<string> Failures { get; } = new();
    /// <summary>JPGs in the destination that came out smaller than asked: the RAW had no picture that big to use.</summary>
    public int Smaller { get; private set; }
    /// <summary>What to tell the person about <see cref="Smaller"/>; null when every JPG has the size asked for.</summary>
    public string? SmallerNote => Smaller == 0 ? null
        : $"{Format.Plural(Smaller, "JPG")} came out smaller than you asked. Winnow can't develop RAW files on Windows, and there was no bigger picture inside or beside {(Smaller == 1 ? "that RAW" : "those RAWs")} to use.";
    /// <summary>This job made JPGs, not copies of the originals, so it is no backup of them.</summary>
    public bool MadeJpegs { get; private set; }
    /// <summary>Set when the whole job had to stop early, e.g. "The card was removed." Later photos were not tried.</summary>
    public string? StopReason { get; private set; }
    public string CurrentName { get; private set; } = "";
    public string? Destination { get; private set; }

    public double Progress => Total == 0 ? 0 : (double)Done / Total;

    /// <summary>Every original is safely in the destination: copied now or already there. Nothing failed, nothing
    /// stopped. Never true for JPGs: deleting originals is offered on the strength of this.</summary>
    public bool AllSafe => State == JobState.Finished && StopReason is null && Failures.Count == 0 && Copied + Skipped == Total && !MadeJpegs;

    public const string PartialSuffix = ".winnow-partial";

    /// <summary>Raised from the worker thread after every photo and when the job ends. UI code must marshal.</summary>
    public event Action? Changed;
    /// <summary>Raised from the worker thread when the job ends (finished or cancelled).</summary>
    public event Action? Finished;

    public void Cancel() => cancelFlag = true;

    /// <summary>Runs the copy on a background thread; the returned task completes when it ends.</summary>
    public Task StartAsync(IReadOnlyList<Photo> photos, string destination, Options? options = null)
    {
        options ??= new Options();
        if (options.Format is CopyFormat.Jpeg && renderer is null) throw new InvalidOperationException("Copying as JPG needs a renderer.");
        lock (gate)
        {
            Destination = destination;
            State = JobState.Running;
            Done = Copied = Skipped = Smaller = 0;
            MadeJpegs = options.Format is CopyFormat.Jpeg;
            Failures.Clear();
            StopReason = null;
            Total = photos.Count;
            cancelFlag = false;
        }
        Changed?.Invoke();
        return Task.Run(() => Run(photos, destination, options));
    }

    private void Run(IReadOnlyList<Photo> photos, string destination, Options options)
    {
        var jpeg = options.Format as CopyFormat.Jpeg;
        // New JPGs never go among the originals, not even beside another chosen photo's: next to a RAW of the same name,
        // one would look like the camera's own. Checked before anything in that folder is touched.
        if (jpeg is not null && photos.Select(p => p.Directory).Distinct().Any(d => SamePath(d, destination)))
        {
            lock (gate) { StopReason = OriginalsLiveHere(destination); State = JobState.Finished; }
            Changed?.Invoke(); Finished?.Invoke();
            return;
        }
        try { Directory.CreateDirectory(destination); }
        catch (Exception e)
        {
            lock (gate) { Failures.Add($"Can't create {System.IO.Path.GetFileName(destination)}: {e.Message}"); State = JobState.Finished; }
            Changed?.Invoke(); Finished?.Invoke();
            return;
        }
        RemoveLeftoverPartials(destination);

        string? stop = null;
        foreach (var photo in photos)
        {
            if (cancelFlag) break;
            lock (gate) CurrentName = photo.Name;
            Changed?.Invoke();

            var sources = new List<string> { photo.Path };
            if (options.IncludeCompanions && jpeg is null) sources.AddRange(photo.Companions);
            string? newPrimary = null;
            bool primarySkipped = false, smaller = false;
            bool ok = true;
            for (int i = 0; i < sources.Count && stop is null; i++)
            {
                var result = jpeg is null
                    ? CopyOne(sources[i], destination)
                    : MakeJpeg(photo, jpeg.LongEdge, destination, renderer!, out smaller);
                switch (result)
                {
                    case CopyResult.Stop(var reason):
                        ok = false; stop = reason;
                        break;
                    case CopyResult.Failed(var message):
                        ok = false;
                        lock (gate) Failures.Add($"{System.IO.Path.GetFileName(sources[i])}: {message}");
                        break;
                    case CopyResult.Copied(var target) when i == 0:
                        newPrimary = target;
                        break;
                    case CopyResult.Skipped(var target) when i == 0:
                        newPrimary = target; primarySkipped = true;
                        break;
                }
            }
            if (stop is not null) break;

            if (options.IncludeSidecars && ok && newPrimary is not null)
            {
                var sidecarDest = XmpSidecar.PathFor(newPrimary);
                var existing = photo.Sidecar ?? XmpSidecar.PathFor(photo.Path);
                // Written whole (temporary name, then rename) like the photos, and a failure is reported: a missing
                // sidecar means missing labels on the copy, so the cleanup offer is held back too.
                try
                {
                    if (File.Exists(existing) && !File.Exists(sidecarDest))
                    {
                        var tmp = System.IO.Path.Combine(destination, "." + System.IO.Path.GetFileName(sidecarDest) + PartialSuffix);
                        File.Copy(existing, tmp, overwrite: true);
                        File.Move(tmp, sidecarDest, overwrite: false);
                    }
                    if (options.EmbedMarks && (photo.Label is not null || photo.Rating > 0 || photo.Rejected))
                        XmpSidecar.Write(sidecarDest, photo.Label, photo.Rating, photo.Rejected);
                }
                catch (Exception e)
                {
                    if (IsDiskFull(e)) stop = $"“{FolderName(destination)}” is full.";
                    else lock (gate) Failures.Add($"{System.IO.Path.GetFileName(sidecarDest)}: the labels file couldn't be written ({e.Message})");
                }
            }

            lock (gate)
            {
                Done++;
                if (ok) { if (primarySkipped) Skipped++; else Copied++; }
                if (ok && smaller) Smaller++;
            }
            Changed?.Invoke();
            if (stop is not null) break;
        }

        lock (gate) { StopReason = stop; State = cancelFlag ? JobState.Cancelled : JobState.Finished; CurrentName = ""; }
        Changed?.Invoke();
        Finished?.Invoke();
    }

    /// <summary>What happened to one file: exactly one of four outcomes, like the Mac's <c>CopyResult</c> enum.
    /// Closed: the private constructor means no other cases can exist.</summary>
    public abstract record CopyResult
    {
        private CopyResult() { }
        /// <summary>Copied whole to <paramref name="Target"/>.</summary>
        public sealed record Copied(string Target) : CopyResult;
        /// <summary>An identical copy was already at <paramref name="Target"/>.</summary>
        public sealed record Skipped(string Target) : CopyResult;
        /// <summary>This one file couldn't be copied; the job carries on.</summary>
        public sealed record Failed(string Message) : CopyResult;
        /// <summary>The card or the destination is gone or full: the whole job stops.</summary>
        public sealed record Stop(string Reason) : CopyResult;
    }

    /// <summary>The hidden name a file is written under until it is complete.</summary>
    /// Unique per copy: two copies of one photo into one folder at once (the Export sheet and a sidebar drop) must not
    /// delete each other's half-written file.
    public static string PartialPath(string target) =>
        System.IO.Path.Combine(System.IO.Path.GetDirectoryName(target)!,
            "." + System.IO.Path.GetFileName(target) + "." + Guid.NewGuid().ToString("N")[..8] + PartialSuffix);

    /// <summary>The first and last 64 KB of both files are equal. They hold the capture details and image data, which
    /// differ between two shots even when size and time match. Reads 256 KB, not two whole RAWs.</summary>
    public static bool SameEnds(string a, string b, long size)
    {
        const int Chunk = 64 * 1024;
        try
        {
            using var fa = new FileStream(a, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var fb = new FileStream(b, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var ba = new byte[Chunk]; var bb = new byte[Chunk];
            foreach (var offset in new[] { 0L, Math.Max(0, size - Chunk) }.Distinct())
            {
                fa.Position = offset; fb.Position = offset;
                int na = fa.ReadAtLeast(ba, Chunk, throwOnEndOfStream: false);
                int nb = fb.ReadAtLeast(bb, Chunk, throwOnEndOfStream: false);
                if (na != nb || !ba.AsSpan(0, na).SequenceEqual(bb.AsSpan(0, nb))) return false;
            }
            return true;
        }
        catch { return false; }
    }

    public static CopyResult CopyOne(string source, string folder)
    {
        long size; DateTime modified;
        try { var info = new FileInfo(source); size = info.Length; modified = info.LastWriteTimeUtc; }
        catch (Exception e) { return Gone(source, folder) ?? new CopyResult.Failed(e.Message); }

        // Same size and time can still be another photo (two bodies shooting uncompressed RAW with synced clocks), so
        // the bytes at both ends must match too.
        return Place(System.IO.Path.GetFileName(source), source, folder, size,
            isSame: target => new FileInfo(target) is var there && there.Length == size
                && Math.Abs((there.LastWriteTimeUtc - modified).TotalSeconds) < 2 && SameEnds(source, target, size),
            write: partial => File.Copy(source, partial));
    }

    /// <summary>A JPG of <paramref name="photo"/> in <paramref name="folder"/>, under the photo's name and with its file
    /// date, so both sort alike.</summary>
    internal static CopyResult MakeJpeg(Photo photo, int? longEdge, string folder, IJpegRenderer renderer, out bool smaller)
    {
        smaller = false;
        JpegMaker.Made? made;
        try { made = JpegMaker.Make(photo, longEdge, renderer); }
        catch (Exception e) { return Gone(photo.Path, folder) ?? new CopyResult.Failed($"a JPG couldn't be made from this photo ({e.Message})"); }
        if (made is null)
            return Gone(photo.Path, folder) ?? new CopyResult.Failed(photo.IsRaw
                ? "a JPG couldn't be made: there is no usable picture inside this RAW file or beside it"
                : "a JPG couldn't be made from this photo");
        // A card pulled halfway through a photo looks the same as a RAW with only a small preview.
        if (made.IsSmaller && Gone(photo.Path, folder) is { } gone) return gone;
        smaller = made.IsSmaller;

        var data = made.Data;
        return Place(photo.Stem + ".jpg", photo.Path, folder, data.Length,
            isSame: target => SameBytes(target, data),
            isFree: target => !NameBelongsToAnother(target),
            write: partial =>
            {
                using (var fs = new FileStream(partial, FileMode.CreateNew, FileAccess.Write, FileShare.None)) fs.Write(data);
                try { File.SetLastWriteTimeUtc(partial, photo.Modified.ToUniversalTime()); } catch { }
            });
    }

    /// <summary>Another photo or marks file with this name (DSC00001.ARW, DSC00001.xmp) is already there. Both would share
    /// one marks file, so the new JPG would overwrite that photo's labels and look like its other half.</summary>
    private static bool NameBelongsToAnother(string target) =>
        Directory.EnumerateFiles(System.IO.Path.GetDirectoryName(target)!)
            .Any(f => !System.IO.Path.GetFileName(f).StartsWith('.')
                   && string.Equals(System.IO.Path.GetFileNameWithoutExtension(f), System.IO.Path.GetFileNameWithoutExtension(target), StringComparison.OrdinalIgnoreCase));

    private static bool SameBytes(string path, byte[] data)
    {
        try { return new FileInfo(path).Length == data.Length && File.ReadAllBytes(path).AsSpan().SequenceEqual(data); }
        catch { return false; }
    }

    /// <summary>Puts one file into <paramref name="folder"/> as <paramref name="name"/>: written under a hidden name,
    /// flushed, size-checked, then renamed. Never replaces a file. <paramref name="isSame"/> says whether a file already
    /// under that name is this very one (then it is left as it is); any other file keeps its name and this one gets "-1".
    /// So does a name nothing uses yet when <paramref name="isFree"/> says no.</summary>
    private static CopyResult Place(string name, string source, string folder, long size, Func<string, bool> isSame, Action<string> write,
                                    Func<string, bool>? isFree = null)
    {
        var target = System.IO.Path.Combine(folder, name);
        int counter = 1;
        try
        {
            while (true)
            {
                // Same name already there. An earlier copy of this very file is skipped.
                // Anything else (another shoot's DSC00001.ARW, an older half copy) is kept, and this one gets a new name.
                bool exists = File.Exists(target);
                if (exists || isFree?.Invoke(target) == false)
                {
                    // The destination is the card's own folder: "already there" would be the original itself, and the
                    // job would look safe with nothing copied. Stop instead.
                    if (exists && SamePath(source, target))
                        return new CopyResult.Stop(OriginalsLiveHere(folder));
                    if (exists && isSame(target)) return new CopyResult.Skipped(target);
                    target = System.IO.Path.Combine(folder,
                        $"{System.IO.Path.GetFileNameWithoutExtension(name)}-{counter}{System.IO.Path.GetExtension(name)}");
                    counter++;
                    continue;
                }

                var partial = PartialPath(target);
                bool readOnly;
                try
                {
                    write(partial);
                    // File.Copy carries a camera-"protected" photo's ReadOnly attribute over, and a read-only partial
                    // can't be flushed or deleted. Clear it here; the finished copy gets it back.
                    var attributes = File.GetAttributes(partial);
                    readOnly = attributes.HasFlag(FileAttributes.ReadOnly);
                    File.SetAttributes(partial, (attributes & ~FileAttributes.ReadOnly) | FileAttributes.Hidden);

                    // Push the bytes onto the drive before the file gets its real name, so a power cut can't leave a
                    // full-size file of garbage that a later run would take for a finished copy.
                    using var fs = new FileStream(partial, FileMode.Open, FileAccess.ReadWrite, FileShare.Read);
                    fs.Flush(flushToDisk: true);
                }
                catch { TryDelete(partial); throw; }
                long written = new FileInfo(partial).Length;
                if (written != size)
                {
                    TryDelete(partial);
                    return Gone(source, folder) ?? new CopyResult.Failed($"copy was incomplete ({written} of {size} bytes)");
                }
                try { File.SetAttributes(partial, File.GetAttributes(partial) & ~FileAttributes.Hidden); } catch { }
                if (File.Exists(target)) { TryDelete(partial); continue; }    // someone wrote that name meanwhile
                try
                {
                    // A rename within one folder: the photo appears whole, or not at all. Never replaces a file.
                    File.Move(partial, target, overwrite: false);
                    if (readOnly) try { File.SetAttributes(target, File.GetAttributes(target) | FileAttributes.ReadOnly); } catch { }
                    return new CopyResult.Copied(target);
                }
                catch (IOException) when (File.Exists(target)) { TryDelete(partial); continue; }
                catch { TryDelete(partial); throw; }
            }
        }
        catch (Exception e)
        {
            if (Gone(source, folder) is { } gone) return gone;
            if (IsDiskFull(e)) return new CopyResult.Stop($"“{FolderName(folder)}” is full.");
            return new CopyResult.Failed(e.Message);
        }
    }

    /// <summary>Tells "this one file is bad" apart from "the card or the destination is gone", which ends the job.</summary>
    private static CopyResult? Gone(string source, string folder)
    {
        if (!Directory.Exists(folder))
            return new CopyResult.Stop($"“{FolderName(folder)}” is no longer there. Was the drive unplugged?");
        var parent = System.IO.Path.GetDirectoryName(source);
        if (parent is not null && !Directory.Exists(parent))
            return new CopyResult.Stop("The card or folder with the originals was removed.");
        return null;
    }

    private static bool IsDiskFull(Exception e)
    {
        const int ErrorHandleDiskFull = unchecked((int)0x80070027), ErrorDiskFull = unchecked((int)0x80070070);
        return e is IOException && (e.HResult == ErrorHandleDiskFull || e.HResult == ErrorDiskFull || e.HResult == 28 /* ENOSPC */);
    }

    private static string OriginalsLiveHere(string folder) =>
        $"“{FolderName(folder)}” is where the originals already are. Choose a different folder.";

    /// <summary>The same file or folder, also when one path goes through a link to a folder further up.</summary>
    internal static bool SamePath(string a, string b)
    {
        static string Full(string p, int depth = 0)
        {
            var full = System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(p));
            var real = System.IO.Path.GetPathRoot(full) ?? "";
            foreach (var part in full[real.Length..].Split(System.IO.Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
            {
                real = System.IO.Path.Combine(real, part);
                try
                {
                    FileSystemInfo info = Directory.Exists(real) ? new DirectoryInfo(real) : new FileInfo(real);
                    if (depth < 8 && info.ResolveLinkTarget(returnFinalTarget: true) is { } t) real = Full(t.FullName, depth + 1);
                }
                catch { }
            }
            return real;
        }
        var cmp = OperatingSystem.IsWindows() || OperatingSystem.IsMacOS() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        return string.Equals(Full(a), Full(b), cmp);
    }

    /// <summary>Also clears ReadOnly first: Windows refuses to delete a read-only file.</summary>
    private static void TryDelete(string path)
    {
        try { File.SetAttributes(path, FileAttributes.Normal); } catch { }
        try { File.Delete(path); } catch { }
    }

    /// <summary>Clears half-written files a crash or a power cut left in <paramref name="folder"/>. Only Winnow's own names.</summary>
    /// <summary>Leftovers are partials untouched for <paramref name="olderThan"/> (default 10 minutes): a copy still
    /// running into the same folder keeps writing to its partial, so its file is left alone.</summary>
    public static void RemoveLeftoverPartials(string folder, TimeSpan? olderThan = null)
    {
        var age = olderThan ?? TimeSpan.FromMinutes(10);
        try
        {
            foreach (var path in Directory.EnumerateFiles(folder, "*" + PartialSuffix))
                if (System.IO.Path.GetFileName(path).StartsWith('.') && DateTime.UtcNow - File.GetLastWriteTimeUtc(path) >= age)
                    TryDelete(path);
        }
        catch { }
    }

    private static string FolderName(string folder) => System.IO.Path.GetFileName(folder.TrimEnd('/', '\\'));
}
