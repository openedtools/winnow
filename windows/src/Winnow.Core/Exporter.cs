namespace Winnow.Core;

/// <summary>
/// Copies the keepers somewhere else. Always a copy — originals are never moved or deleted.
/// Each file is written under a hidden temporary name and renamed into place only after its size checks out, so a
/// copy cut short (card pulled, disk full, PC asleep) never leaves a broken file under a real photo's name. When the
/// card or the destination goes away, or the destination fills up, the job stops with one plain reason
/// (<see cref="StopReason"/>) instead of failing every remaining photo. Mirrors the macOS ExportJob.
/// </summary>
public sealed class ExportJob
{
    public enum JobState { Idle, Running, Finished, Cancelled }

    public sealed class Options
    {
        public bool IncludeSidecars { get; set; } = true;
        public bool IncludeCompanions { get; set; } = true;
        /// <summary>Also stamp the label/rating into an XMP sidecar next to each copy.</summary>
        public bool EmbedMarks { get; set; } = true;
    }

    private readonly object gate = new();
    private volatile bool cancelFlag;

    public JobState State { get; private set; } = JobState.Idle;
    public int Done { get; private set; }
    public int Total { get; private set; }
    public int Copied { get; private set; }
    public int Skipped { get; private set; }
    public List<string> Failures { get; } = new();
    /// <summary>Set when the whole job had to stop early, e.g. "The card was removed." Later photos were not tried.</summary>
    public string? StopReason { get; private set; }
    public string CurrentName { get; private set; } = "";
    public string? Destination { get; private set; }

    public double Progress => Total == 0 ? 0 : (double)Done / Total;

    /// <summary>Every photo is safely in the destination: copied now or already there. Nothing failed, nothing stopped.</summary>
    public bool AllSafe => State == JobState.Finished && StopReason is null && Failures.Count == 0 && Copied + Skipped == Total;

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
        lock (gate)
        {
            Destination = destination;
            State = JobState.Running;
            Done = Copied = Skipped = 0;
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
            if (options.IncludeCompanions) sources.AddRange(photo.Companions);
            string? newPrimary = null;
            bool primarySkipped = false;
            bool ok = true;
            for (int i = 0; i < sources.Count && stop is null; i++)
            {
                var result = CopyOne(sources[i], destination);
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

            lock (gate) { Done++; if (ok) { if (primarySkipped) Skipped++; else Copied++; } }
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

        var target = System.IO.Path.Combine(folder, System.IO.Path.GetFileName(source));
        int counter = 1;
        try
        {
            while (true)
            {
                // Same name already there. Identical size and date means an earlier copy of this very file: skip it.
                // Anything else (another shoot's DSC00001.ARW, an older half copy) is kept, and this one gets a new name.
                if (File.Exists(target))
                {
                    // The destination is the card's own folder: "already there" would be the original itself, and the
                    // job would look safe with nothing copied. Stop instead.
                    if (SamePath(source, target))
                        return new CopyResult.Stop($"“{FolderName(folder)}” is where the originals already are. Choose a different folder.");
                    var existing = new FileInfo(target);
                    // Same size and time can still be another photo (two bodies shooting uncompressed RAW with synced
                    // clocks), so the bytes at both ends must match too.
                    if (existing.Length == size && Math.Abs((existing.LastWriteTimeUtc - modified).TotalSeconds) < 2
                        && SameEnds(source, target, size))
                        return new CopyResult.Skipped(target);
                    target = System.IO.Path.Combine(folder,
                        $"{System.IO.Path.GetFileNameWithoutExtension(source)}-{counter}{System.IO.Path.GetExtension(source)}");
                    counter++;
                    continue;
                }

                var partial = PartialPath(target);
                bool readOnly;
                try
                {
                    File.Copy(source, partial);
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

    private static bool SamePath(string a, string b)
    {
        static string Full(string p)
        {
            var full = System.IO.Path.GetFullPath(p);
            try { if (new FileInfo(full).ResolveLinkTarget(returnFinalTarget: true) is { } t) full = t.FullName; } catch { }
            return full;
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
