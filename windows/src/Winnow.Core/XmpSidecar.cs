using System.Text;
using System.Text.RegularExpressions;

namespace Winnow.Core;

/// <summary>Reads and writes <c>xmp:Label</c> / <c>xmp:Rating</c> in sidecar files, the same convention used by
/// Lightroom, Bridge, Capture One and darktable. Existing sidecars are edited in place so develop settings
/// written by other apps are never clobbered. Rating -1 means "rejected" (the Adobe convention).</summary>
public static class XmpSidecar
{
    public readonly record struct Values(ColorLabel? Label, int? Rating);

    /// <summary>Default sidecar location: <c>DSC0001.ARW</c> → <c>DSC0001.xmp</c>.</summary>
    public static string PathFor(string photoPath) => System.IO.Path.ChangeExtension(photoPath, ".xmp");

    // ── Reading ────────────────────────────────────────────────────────

    public static Values? Read(string path)
    {
        string text;
        try { text = ReadText(path); } catch { return null; }

        ColorLabel? label = null;
        int? rating = null;
        if (FirstCapture(text, @"xmp:Label\s*=\s*""([^""]*)""", @"<xmp:Label>([^<]*)</xmp:Label>") is { } rawLabel)
            label = ColorLabels.FromXmpName(rawLabel);
        if (FirstCapture(text, @"xmp:Rating\s*=\s*""(-?\d+)""", @"<xmp:Rating>\s*(-?\d+)\s*</xmp:Rating>") is { } rawRating
            && int.TryParse(rawRating, out var r))
            rating = r;
        return new Values(label, rating);
    }

    private static string ReadText(string path)
    {
        var bytes = File.ReadAllBytes(path);
        try { return new UTF8Encoding(false, true).GetString(bytes); }
        catch (DecoderFallbackException) { return Encoding.Latin1.GetString(bytes); }
    }

    // ── Writing ────────────────────────────────────────────────────────

    public static void Write(string sidecar, ColorLabel? label, int rating, bool rejected)
    {
        string? ratingValue = rejected ? "-1" : rating > 0 ? rating.ToString() : null;
        bool exists = File.Exists(sidecar);

        string text;
        if (exists)
        {
            try { text = new UTF8Encoding(false, true).GetString(File.ReadAllBytes(sidecar)); }
            catch (Exception e) { throw new IOException($"Can't read {System.IO.Path.GetFileName(sidecar)}: {e.Message}", e); }
        }
        else
        {
            if (label is null && ratingValue is null) return;      // nothing worth a new file
            text = Template;
        }

        text = SetProperty(text, "Label", label?.XmpName());
        text = SetProperty(text, "Rating", ratingValue);

        // A sidecar we created that no longer carries anything is just clutter — remove it.
        if (exists && text.Contains("x:xmptk=\"Winnow\"") && !text.Contains("xmp:Label") && !text.Contains("xmp:Rating"))
        {
            try { File.Delete(sidecar); } catch { /* best effort */ }
            return;
        }

        var tmp = sidecar + ".winnow-tmp";
        File.WriteAllBytes(tmp, new UTF8Encoding(false).GetBytes(text));
        File.Move(tmp, sidecar, overwrite: true);
    }

    // ── Text editing helpers ───────────────────────────────────────────

    private const string Template =
        "<?xpacket begin=\"\uFEFF\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n" +
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"Winnow\">\n" +
        " <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n" +
        "  <rdf:Description rdf:about=\"\"\n" +
        "    xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\">\n" +
        "  </rdf:Description>\n" +
        " </rdf:RDF>\n" +
        "</x:xmpmeta>\n" +
        "<?xpacket end=\"w\"?>";

    private static string SetProperty(string text, string name, string? value)
    {
        // 1. attribute form: xmp:Label="Red"
        var attr = new Regex($"\\s+xmp:{name}\\s*=\\s*\"[^\"]*\"");
        if (attr.Match(text) is { Success: true } a)
            return text.Remove(a.Index, a.Length).Insert(a.Index, value is null ? "" : $" xmp:{name}=\"{Escape(value)}\"");

        // 2. element form: <xmp:Label>Red</xmp:Label>
        var element = new Regex($"<xmp:{name}>[^<]*</xmp:{name}>");
        if (element.Match(text) is { Success: true } e)
            return text.Remove(e.Index, e.Length).Insert(e.Index, value is null ? "" : $"<xmp:{name}>{Escape(value)}</xmp:{name}>");

        // 3. not present — add as an attribute on an rdf:Description
        return value is null ? text : InsertAttribute(text, $" xmp:{name}=\"{Escape(value)}\"");
    }

    private static string InsertAttribute(string text, string attribute)
    {
        var matches = Regex.Matches(text, @"<rdf:Description\b[^>]*>");
        if (matches.Count == 0) return text;
        // Prefer the Description that already declares the xmp namespace.
        var chosen = matches.FirstOrDefault(m => m.Value.Contains("xmlns:xmp=")) ?? matches[0];
        var insertion = attribute;
        if (!chosen.Value.Contains("xmlns:xmp=")) insertion += " xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"";
        int nameEnd = chosen.Index + "<rdf:Description".Length;
        return text.Insert(nameEnd, insertion);
    }

    private static string Escape(string s) => s.Replace("&", "&amp;").Replace("\"", "&quot;").Replace("<", "&lt;");

    private static string? FirstCapture(string text, params string[] patterns)
    {
        foreach (var p in patterns)
        {
            var m = Regex.Match(text, p);
            if (m.Success && m.Groups.Count > 1) return m.Groups[1].Value;
        }
        return null;
    }
}

/// <summary>Which exact file a photo is: path, size and modified second. A path alone is not enough: every camera card
/// has a DCIM\100MSDCF\DSC00001.ARW, and a different card can get the same drive letter.</summary>
public sealed record PhotoStamp(string Path, long Size, long ModifiedSecond)
{
    public static PhotoStamp Of(Photo p) =>
        new(p.Path, p.FileSize, new DateTimeOffset(p.Modified.ToUniversalTime()).ToUnixTimeSeconds());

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

/// <summary>A label write waiting for its card, as saved to disk. <paramref name="SidecarModified"/>: the sidecar's
/// modified time (UTC ticks, -1 = none) when the change was made, null if the card was already gone; a retry is
/// skipped if it changed since, so another app's newer edit wins. <paramref name="VolumeLabel"/>: the card's name,
/// so only that card, back under another drive letter, gets the write.</summary>
public sealed record UnwrittenSidecar(PhotoStamp Photo, ColorLabel? Label, int Rating, bool Rejected,
                                      long? SidecarModified = null, string? VolumeLabel = null)
{
    /// <summary>The sidecar's modified time in UTC ticks, -1 if there is none, null if its folder is gone.</summary>
    public static long? ModifiedOf(string sidecar)
    {
        try
        {
            if (File.Exists(sidecar)) return File.GetLastWriteTimeUtc(sidecar).Ticks;
            return Directory.Exists(System.IO.Path.GetDirectoryName(sidecar)) ? -1 : null;
        }
        catch { return null; }
    }

    /// <summary>The name of the drive holding <paramref name="path"/> ("Untitled"), or null. Tests replace it.</summary>
    public static Func<string, string?> VolumeLabelOf { get; set; } = path =>
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            var root = System.IO.Path.GetPathRoot(path);
            if (string.IsNullOrEmpty(root)) return null;
            var drive = new DriveInfo(root);
            return drive.IsReady && drive.VolumeLabel.Length > 0 ? drive.VolumeLabel : null;
        }
        catch { return null; }
    };
}

/// <summary>Serial, coalescing sidecar writer so rapid keypresses never block the UI.</summary>
public sealed class SidecarWriter : IDisposable
{
    private readonly object gate = new();
    /// <summary>One flush at a time (timer, card removal, retry): two at once could record an older failed change
    /// after a newer one.</summary>
    private readonly object flushGate = new();
    private Dictionary<string, UnwrittenSidecar> pending = new();
    private Timer? timer;
    private bool reportedError;
    /// <summary>Writes that failed, kept to try again: a pulled card loses the last few label changes otherwise, and on
    /// its return the card's older sidecar would win over Winnow's own record.</summary>
    private readonly Dictionary<string, UnwrittenSidecar> failed = new();
    /// <summary>Where <see cref="failed"/> is saved, so quitting before the card comes back doesn't lose them.
    /// Null (tests) keeps them in memory only.</summary>
    private readonly string? failedFile;

    public SidecarWriter(string? failedFile = null)
    {
        this.failedFile = failedFile;
        if (failedFile is null || !File.Exists(failedFile)) return;
        try
        {
            var saved = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, UnwrittenSidecar>>(File.ReadAllText(failedFile));
            foreach (var (path, job) in saved ?? new()) failed[path] = job;
        }
        catch { /* a damaged file only loses what it held; Winnow's own record still has the labels */ }
    }

    /// <summary>Call with <see cref="gate"/> held.</summary>
    private void SaveFailed()
    {
        if (failedFile is null) return;
        try
        {
            if (failed.Count == 0) { File.Delete(failedFile); return; }
            var tmp = failedFile + ".tmp";
            File.WriteAllText(tmp, System.Text.Json.JsonSerializer.Serialize(failed));
            File.Move(tmp, failedFile, overwrite: true);
        }
        catch { }
    }

    /// <summary>Called (on a thread-pool thread) the first time a write fails, e.g. on a read-only card.</summary>
    public Action<string>? OnError { get; set; }

    public int DelayMilliseconds { get; init; } = 350;

    public void Enqueue(string sidecar, PhotoStamp photo, ColorLabel? label, int rating, bool rejected)
    {
        lock (gate)
        {
            // The sidecar's time and the card's name from before Winnow's first unwritten change (not after a pull).
            var earlier = pending.GetValueOrDefault(sidecar) ?? failed.GetValueOrDefault(sidecar);
            if (failed.Remove(sidecar)) SaveFailed();
            pending[sidecar] = new UnwrittenSidecar(photo, label, rating, rejected,
                earlier is not null ? earlier.SidecarModified : UnwrittenSidecar.ModifiedOf(sidecar),
                earlier?.VolumeLabel ?? UnwrittenSidecar.VolumeLabelOf(sidecar));
            timer ??= new Timer(_ => Flush(), null, DelayMilliseconds, Timeout.Infinite);
        }
    }

    public void ResetErrorState() { lock (gate) reportedError = false; }

    /// <summary>Writes again the failed sidecars under <paramref name="folder"/> (a card that came back). A write is
    /// retried only when its photo is there again with the same size and modified time. A job whose photo isn't there
    /// (another card at the same drive letter) is kept for its own card. A job whose sidecar changed since (labels set
    /// in another app meanwhile) is dropped, so the newer edit wins.
    /// When <paramref name="folder"/> is the root of the same card under another drive letter (same name), jobs for
    /// the old letter are written there. Blocking: call off the UI thread. Returns how many still failed.</summary>
    public int RetryFailed(string folder)
    {
        bool driveRoot = PhotoStamp.IsDriveRoot(folder);
        string? folderLabel = driveRoot ? UnwrittenSidecar.VolumeLabelOf(folder) : null;
        int before;
        lock (gate)
        {
            int count = failed.Count;
            foreach (var path in failed.Keys.ToList())
            {
                var job = failed[path];
                string target = path; var stamp = job.Photo;
                if (!Library.IsInside(path, folder))
                {
                    if (folderLabel is null || job.VolumeLabel != folderLabel) continue;
                    target = System.IO.Path.Combine(folder, PhotoStamp.PathOnDrive(path));
                    stamp = job.Photo.OnDrive(folder);
                }
                if (!stamp.IsPresent) continue;                              // not this card: keep it for its own
                failed.Remove(path);
                if (job.SidecarModified is { } then && UnwrittenSidecar.ModifiedOf(target) != then) continue;   // edited elsewhere
                pending[target] = job with { Photo = stamp };
            }
            if (failed.Count != count) SaveFailed();
            before = failed.Count;
        }
        Flush(report: false);
        lock (gate) return failed.Count - before;
    }

    public int FailedCount { get { lock (gate) return failed.Count; } }

    /// <summary>Write everything queued, now. Also used at quit.</summary>
    public void Flush() => Flush(report: true);

    private void Flush(bool report)
    {
        lock (flushGate)
        {
            Dictionary<string, UnwrittenSidecar> jobs;
            lock (gate)
            {
                jobs = pending;
                pending = new();
                timer?.Dispose();
                timer = null;
            }
            bool anyFailed = false, tell = false;
            foreach (var (path, job) in jobs)
            {
                try { XmpSidecar.Write(path, job.Label, job.Rating, job.Rejected); }
                catch
                {
                    lock (gate)
                    {
                        // A newer change for this sidecar is already queued: it replaces this one.
                        if (!pending.ContainsKey(path)) { failed[path] = job; anyFailed = true; }
                        if (report && !reportedError) { reportedError = true; tell = true; }
                    }
                }
            }
            if (anyFailed) lock (gate) SaveFailed();                         // once, not per photo
            if (tell)
                OnError?.Invoke("Couldn't write XMP sidecar next to the originals (read-only?). Labels are still saved inside Winnow.");
        }
    }

    public void Dispose() => Flush();
}
