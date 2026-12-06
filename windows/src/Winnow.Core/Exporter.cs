namespace Winnow.Core;

/// <summary>Copies the keepers somewhere else. Always a copy — originals are never moved or deleted.</summary>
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
    public string CurrentName { get; private set; } = "";
    public string? Destination { get; private set; }

    public double Progress => Total == 0 ? 0 : (double)Done / Total;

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

        foreach (var photo in photos)
        {
            if (cancelFlag) break;
            lock (gate) CurrentName = photo.Name;
            Changed?.Invoke();

            var sources = new List<string> { photo.Path };
            if (options.IncludeCompanions) sources.AddRange(photo.Companions);
            string? newPrimary = null;
            bool ok = true;
            for (int i = 0; i < sources.Count; i++)
            {
                var result = CopyOne(sources[i], destination);
                switch (result)
                {
                    case { Failure: { } message }:
                        ok = false;
                        lock (gate) Failures.Add($"{System.IO.Path.GetFileName(sources[i])}: {message}");
                        break;
                    case { Target: { } target } when i == 0:
                        newPrimary = target;
                        break;
                }
            }

            if (options.IncludeSidecars && ok && newPrimary is not null)
            {
                var sidecarDest = XmpSidecar.PathFor(newPrimary);
                var existing = photo.Sidecar ?? XmpSidecar.PathFor(photo.Path);
                try
                {
                    if (File.Exists(existing) && !File.Exists(sidecarDest)) File.Copy(existing, sidecarDest);
                    if (options.EmbedMarks && (photo.Label is not null || photo.Rating > 0 || photo.Rejected))
                        XmpSidecar.Write(sidecarDest, photo.Label, photo.Rating, photo.Rejected);
                }
                catch { /* the photo itself copied; a sidecar hiccup isn't worth failing it */ }
            }

            lock (gate) { Done++; if (ok) Copied++; }
            Changed?.Invoke();
        }

        lock (gate) { State = cancelFlag ? JobState.Cancelled : JobState.Finished; CurrentName = ""; }
        Changed?.Invoke();
        Finished?.Invoke();
    }

    private readonly record struct CopyResult(string? Target, string? Failure);

    private CopyResult CopyOne(string source, string folder)
    {
        var target = System.IO.Path.Combine(folder, System.IO.Path.GetFileName(source));
        long size;
        try { size = new FileInfo(source).Length; }
        catch (Exception e) { return new(null, e.Message); }

        // Same name already there: identical size means we already copied it — skip; otherwise keep both.
        int counter = 1;
        while (File.Exists(target))
        {
            if (new FileInfo(target).Length == size) { lock (gate) Skipped++; return new(target, null); }
            var stem = System.IO.Path.GetFileNameWithoutExtension(source);
            var ext = System.IO.Path.GetExtension(source);
            target = System.IO.Path.Combine(folder, $"{stem}-{counter}{ext}");
            counter++;
        }
        try
        {
            File.Copy(source, target);
            long written = new FileInfo(target).Length;
            if (written != size)
            {
                try { File.Delete(target); } catch { }
                return new(null, $"copy was incomplete ({written} of {size} bytes)");
            }
            return new(target, null);
        }
        catch (Exception e) { return new(null, e.Message); }
    }
}
