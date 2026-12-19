using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Windows.Media.Imaging;
using Winnow.Core;

namespace Winnow.App.Imaging;

/// <summary>A thread-safe LRU cache bounded by an approximate byte cost (and optionally an item count).</summary>
internal sealed class ByteLru
{
    private readonly record struct Item(string Key, BitmapSource Value, long Cost);

    private readonly long limit;
    private readonly int countLimit;
    private readonly Dictionary<string, LinkedListNode<Item>> map = new();
    private readonly LinkedList<Item> order = new();
    private readonly object gate = new();
    private long total;

    public ByteLru(long limitBytes, int countLimit = int.MaxValue)
    {
        limit = limitBytes;
        this.countLimit = countLimit;
    }

    public BitmapSource? Get(string key)
    {
        lock (gate)
        {
            if (!map.TryGetValue(key, out var node)) return null;
            order.Remove(node);
            order.AddFirst(node);
            return node.Value.Value;
        }
    }

    public void Set(string key, BitmapSource value)
    {
        long cost = ImageDecoder.Cost(value);
        lock (gate)
        {
            if (map.Remove(key, out var old)) { order.Remove(old); total -= old.Value.Cost; }
            map[key] = order.AddFirst(new Item(key, value, cost));
            total += cost;
            while (order.Count > 1 && (total > limit || order.Count > countLimit))
            {
                var last = order.Last!;
                order.RemoveLast();
                map.Remove(last.Value.Key);
                total -= last.Value.Cost;
            }
        }
    }

    public void Clear()
    {
        lock (gate) { map.Clear(); order.Clear(); total = 0; }
    }
}

/// <summary>Everything that touches pixels: grid thumbnails, loupe previews, full-resolution decodes.
///
/// Speed comes from pulling the JPEG preview every RAW already carries (see <see cref="RawPreview"/>)
/// instead of developing the RAW: ~1–2 ms per frame. Thumbnails are also cached on disk so
/// re-opening a card never re-reads the RAWs.
///
/// Callbacks are invoked on a worker thread — marshal to the UI thread before touching controls.</summary>
public sealed class ImagePipeline : IPhotoPipeline
{
    public const int ThumbPixels = 480;
    public const int PreviewPixels = 4096;
    public const int FullPixels = 16000;

    private readonly ByteLru thumbs = new(220L << 20);
    private readonly ByteLru previews = new(400L << 20);
    private readonly ByteLru fulls = new(700L << 20, countLimit: 3);

    private readonly Scheduler scheduler = new(Math.Clamp(Environment.ProcessorCount - 1, 2, 6));
    private readonly Scheduler fullScheduler = new(1);
    private readonly Scheduler metaScheduler = new(3);

    /// <summary>Capture time and size found while making each thumbnail, keyed like the disk cache (path, size,
    /// modified time), so the background pass doesn't queue a second read of every RAW for them.</summary>
    private readonly System.Collections.Concurrent.ConcurrentDictionary<string, PhotoMeta> metas = new();

    private readonly Dictionary<string, List<Action<BitmapSource?>>> waiters = new();
    private readonly object waitLock = new();
    private readonly string diskDir;

    public ImagePipeline(string? cacheDirectory = null)
    {
        diskDir = cacheDirectory ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Winnow", "thumbs");
        try { Directory.CreateDirectory(diskDir); } catch { }
        Task.Run(() => TrimDiskCache(diskDir));
    }

    // MARK: Cache peeks (UI thread, no work)

    public BitmapSource? CachedThumbnail(Photo photo) => thumbs.Get(MetaKey(photo));
    public BitmapSource? CachedPreview(Photo photo) => previews.Get(MetaKey(photo));
    public BitmapSource? CachedFull(Photo photo) => fulls.Get(MetaKey(photo));

    // MARK: Thumbnails (grid)

    public void LoadThumbnailImage(Photo photo, int priority, Action<BitmapSource?> done)
    {
        if (thumbs.Get(MetaKey(photo)) is { } hit) { done(hit); return; }
        Enqueue("t|" + MetaKey(photo), priority, scheduler, done, () =>
        {
            var image = MakeThumbnail(photo);
            if (image is not null) thumbs.Set(MetaKey(photo), image);
            return image;
        });
    }

    // MARK: Previews (loupe)

    public void LoadPreviewImage(Photo photo, int priority, Action<BitmapSource?> done)
    {
        if (previews.Get(MetaKey(photo)) is { } hit) { done(hit); return; }
        Enqueue("p|" + MetaKey(photo), priority, scheduler, done, () =>
        {
            var image = Decode(photo, PreviewPixels);
            if (image is not null) previews.Set(MetaKey(photo), image);
            return image;
        });
    }

    /// <summary>Drops queued preview jobs whose photo isn't in <paramref name="keepPaths"/> — used while arrowing quickly.</summary>
    public void CancelPreviews(ISet<string> keepPaths)
    {
        var removed = scheduler.Cancel(key => key.StartsWith("p|") && !keepPaths.Contains(PathOfJobKey(key)));
        DropWaiters(removed);
    }

    // MARK: Full resolution (100% zoom)

    public void LoadFullImage(Photo photo, Action<BitmapSource?> done)
    {
        if (fulls.Get(MetaKey(photo)) is { } hit) { done(hit); return; }
        var key = "f|" + MetaKey(photo);
        // Only the newest request matters — drop any older ones still waiting.
        DropWaiters(fullScheduler.Cancel(k => k != key));
        Enqueue(key, Priority.Current, fullScheduler, done, () =>
        {
            var image = Decode(photo, FullPixels);
            if (image is not null) fulls.Set(MetaKey(photo), image);
            return image;
        });
    }

    // MARK: IPhotoPipeline

    public void Reset()
    {
        scheduler.CancelAll();
        fullScheduler.CancelAll();
        metaScheduler.CancelAll();
        lock (waitLock) waiters.Clear();
        previews.Clear();
        fulls.Clear();
        thumbs.Clear();
        // Kept across folders: keyed by path, size and modified time, so reopening a folder reuses it.
        if (metas.Count > 100_000) metas.Clear();
    }

    public PhotoMeta? CachedMeta(Photo photo) => metas.TryGetValue(MetaKey(photo), out var m) ? m : null;

    /// <summary>"p|C:\\A.ARW|1234|1700000000" → "C:\\A.ARW".</summary>
    private static string PathOfJobKey(string key)
    {
        var rest = key[2..];
        for (int i = 0; i < 2; i++) { int bar = rest.LastIndexOf('|'); if (bar >= 0) rest = rest[..bar]; }
        return rest;
    }

    /// <summary>Path, size and modified time: thumbnails, previews, full-size images and their jobs are keyed by it,
    /// so a job still running for card A's DSC00001.ARW can't hand its picture to card B's.</summary>
    private static string MetaKey(Photo photo) =>
        $"{photo.Path}|{photo.FileSize}|{new DateTimeOffset(photo.Modified.ToUniversalTime()).ToUnixTimeSeconds()}";

    public void LoadThumbnail(Photo photo, int priority, Action<bool> done) =>
        LoadThumbnailImage(photo, priority, image => done(image is not null));

    public void LoadMeta(Photo photo, int priority, Action<PhotoMeta?> done)
    {
        var path = photo.Path;
        metaScheduler.Submit("m|" + MetaKey(photo), priority, () =>
        {
            var meta = SafeMeta(path);
            // An older cached thumbnail has no .meta beside it: add one, so the next open doesn't read the RAW again.
            if (meta is { } m)
            {
                metas[MetaKey(photo)] = m;
                var cachePath = DiskPath(photo);
                var metaPath = Path.ChangeExtension(cachePath, ".meta");
                if (File.Exists(cachePath) && !File.Exists(metaPath)) try { ThumbMeta.Save(m, metaPath); } catch { }
            }
            done(meta);
        });
    }

    public void LoadExif(Photo photo, Action<ExifDetail?> done)
    {
        var path = photo.Path;
        metaScheduler.Submit("e|" + path, Priority.Current, () => done(ExifReader.Read(path)));
    }

    private static PhotoMeta? SafeMeta(string path)
    {
        try { return ExifReader.Meta(path); } catch { return null; }
    }

    // MARK: Disk cache

    public void ClearDiskCache()
    {
        try { Directory.Delete(diskDir, recursive: true); } catch { }
        try { Directory.CreateDirectory(diskDir); } catch { }
        thumbs.Clear();
    }

    public long DiskCacheBytes
    {
        get
        {
            try { return new DirectoryInfo(diskDir).EnumerateFiles().Sum(f => f.Length); }
            catch { return 0; }
        }
    }

    private static void TrimDiskCache(string dir, long limit = 2_000_000_000)
    {
        try
        {
            var files = new DirectoryInfo(dir).EnumerateFiles().OrderBy(f => f.LastAccessTimeUtc).ToList();
            long total = files.Sum(f => f.Length);
            if (total <= limit) return;
            foreach (var f in files)
            {
                if (total <= limit * 3 / 4) break;
                try { total -= f.Length; f.Delete(); } catch { }
            }
        }
        catch { /* cache housekeeping is best-effort */ }
    }

    private string DiskPath(Photo photo)
    {
        var raw = $"{photo.Path}|{photo.FileSize}|{new DateTimeOffset(photo.Modified.ToUniversalTime()).ToUnixTimeSeconds()}|{ThumbPixels}";
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(raw));
        return Path.Combine(diskDir, Convert.ToHexString(hash, 0, 16).ToLowerInvariant() + ".jpg");
    }

    // MARK: Job plumbing

    private void Enqueue(string key, int priority, Scheduler target, Action<BitmapSource?> done, Func<BitmapSource?> work)
    {
        bool alreadyInFlight;
        lock (waitLock)
        {
            alreadyInFlight = waiters.TryGetValue(key, out var list);
            if (!alreadyInFlight) waiters[key] = list = new();
            list!.Add(done);
        }
        // A job for this key is already queued or running: just join it (and raise its priority).
        if (alreadyInFlight) { target.Bump(key, priority); return; }

        target.Submit(key, priority, () =>
        {
            BitmapSource? image = null;
            try { image = work(); } catch { /* an undecodable file just shows a placeholder */ }
            List<Action<BitmapSource?>>? callbacks;
            lock (waitLock) waiters.Remove(key, out callbacks);
            if (callbacks is null) return;
            foreach (var callback in callbacks)
            {
                try { callback(image); } catch { }
            }
        });
    }

    private void DropWaiters(IEnumerable<string> keys)
    {
        lock (waitLock) foreach (var key in keys) waiters.Remove(key);
    }

    // MARK: Decoding

    private BitmapSource? MakeThumbnail(Photo photo)
    {
        var cachePath = DiskPath(photo);
        // Detached: the LRU holds thousands of these, so each must cost only its own pixels (see ImageDecoder.Detached).
        var metaPath = Path.ChangeExtension(cachePath, ".meta");
        if (File.Exists(cachePath) && ImageDecoder.FromFile(cachePath, 0, 1) is { } cached)
        {
            if (ThumbMeta.Load(metaPath) is { } stored) metas[MetaKey(photo)] = stored;    // older cache: no .meta, read the RAW
            return ImageDecoder.Detached(cached);
        }

        var image = Decode(photo, ThumbPixels);
        if (image is null) return null;
        image = ImageDecoder.Detached(image);
        try { ImageDecoder.SaveJpeg(image, cachePath); } catch { /* disk cache is an optimization only */ }
        // Read now, while the file's first bytes are fresh in memory, instead of in a separate pass later.
        if (SafeMeta(photo.Path) is { } meta)
        {
            metas[MetaKey(photo)] = meta;
            try { ThumbMeta.Save(meta, metaPath); } catch { }
        }
        return image;
    }

    /// <summary>Display-oriented bitmap of the photo, at most <paramref name="maxPixel"/> on its long edge.
    /// RAW files use the embedded JPEG; if a RAW has none, Windows' own RAW codec (if installed) is tried.</summary>
    private static BitmapSource? Decode(Photo photo, int maxPixel)
    {
        if (photo.IsRaw)
        {
            var preview = RawPreview.Extract(photo.Path);
            if (preview is not null)
            {
                var image = ImageDecoder.FromJpegBytes(preview.Jpeg, preview.Orientation, preview.Width, preview.Height, maxPixel);
                if (image is not null) return image;
            }
            return ImageDecoder.FromFile(photo.Path, maxPixel, 1);
        }

        var ext = FileKinds.Ext(photo.Path).ToLowerInvariant();
        int orientation = ext is "jpg" or "jpeg" or "tif" or "tiff" ? ExifReader.Read(photo.Path)?.Orientation ?? 1 : 1;
        return ImageDecoder.FromFile(photo.Path, maxPixel, orientation);
    }
}
