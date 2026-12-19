namespace Winnow.Core;

/// <summary>Job priorities for the image pipeline (higher runs first).</summary>
public static class Priority
{
    public const int Background = 0;
    public const int Near = 5;
    public const int Visible = 10;
    public const int Neighbor = 50;
    public const int Current = 100;
}

/// <summary>What <see cref="Library"/> asks of whatever turns files into pixels and metadata.
/// The WPF app implements it (decode + caches); tests use fakes. Callbacks may arrive on any
/// thread — <see cref="Library"/> marshals them back to the UI thread itself.</summary>
public interface IPhotoPipeline
{
    /// <summary>A new folder is opening: drop queued work and per-folder caches.</summary>
    void Reset();
    /// <summary>Make sure a grid thumbnail exists (decode + cache). <paramref name="done"/>(true) when it's ready.</summary>
    void LoadThumbnail(Photo photo, int priority, Action<bool> done);
    /// <summary>Capture time and size the thumbnail job found for this photo, if it has run; null otherwise (then
    /// <see cref="LoadMeta"/> reads them).</summary>
    PhotoMeta? CachedMeta(Photo photo) => null;
    /// <summary>Light metadata (capture time + pixel size) for sorting and the inspector.</summary>
    void LoadMeta(Photo photo, int priority, Action<PhotoMeta?> done);
    /// <summary>Full EXIF for the inspector / loupe HUD.</summary>
    void LoadExif(Photo photo, Action<ExifDetail?> done);
}

public sealed class NullPipeline : IPhotoPipeline
{
    public void Reset() { }
    public void LoadThumbnail(Photo photo, int priority, Action<bool> done) { }
    public void LoadMeta(Photo photo, int priority, Action<PhotoMeta?> done) { }
    public void LoadExif(Photo photo, Action<ExifDetail?> done) { }
}

/// <summary>Runs things on the UI thread. The WPF app wraps its Dispatcher; <see cref="ImmediateUi"/> runs inline.</summary>
public interface IUiContext
{
    void Post(Action action);
    /// <summary>Run <paramref name="action"/> on the UI thread after <paramref name="delay"/>; dispose to cancel.</summary>
    IDisposable Delay(TimeSpan delay, Action action);
}

/// <summary>Executes work immediately on the calling thread and never fires delayed actions.
/// For tests and headless use.</summary>
public sealed class ImmediateUi : IUiContext
{
    private sealed class Noop : IDisposable { public void Dispose() { } }

    public void Post(Action action) => action();
    public IDisposable Delay(TimeSpan delay, Action action) => new Noop();
}

public static class Format
{
    /// <summary>"3.2 MB" — 1024-based, one decimal above kilobytes.</summary>
    public static string Bytes(long bytes)
    {
        string[] units = { "bytes", "KB", "MB", "GB", "TB" };
        double v = Math.Max(0, bytes);
        int u = 0;
        while (v >= 1024 && u < units.Length - 1) { v /= 1024; u++; }
        if (u == 0) return $"{(long)v} {units[0]}";
        return string.Create(System.Globalization.CultureInfo.InvariantCulture, $"{v:0.#} {units[u]}");
    }

    public static string Plural(int n, string singular, string? plural = null) =>
        n == 1 ? $"{n} {singular}" : $"{n} {plural ?? singular + "s"}";
}
