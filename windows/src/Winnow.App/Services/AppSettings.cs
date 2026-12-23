using System.IO;
using System.Text.Json;
using Winnow.Core;

namespace Winnow.App.Services;

/// <summary>User preferences, stored as JSON in %APPDATA%\Winnow\settings.json.
/// Writes are debounced; <see cref="Flush"/> runs at exit.</summary>
public sealed class AppSettings : ILibrarySettings
{
    private sealed class Data
    {
        public bool WriteSidecars { get; set; } = true;
        public bool AdvanceAfterLabel { get; set; } = true;
        public bool IncludeSubfolders { get; set; }
        public double ThumbSize { get; set; } = 200;
        public bool InspectorVisible { get; set; }
        public bool SidebarVisible { get; set; } = true;
        public double SidebarWidth { get; set; } = 230;
        public List<string> Recents { get; set; } = new();
        public bool CopyAsJpeg { get; set; }       // Copy to Folder: the last choice made
        public int CopyJpegEdge { get; set; } = CopyFormat.DefaultEdge;     // 0 = the photo's own size
        public int TipStep { get; set; }            // first-run tips: 0 = first tip, 3 = done (TipGuide)
    }

    private readonly string file;
    private readonly object gate = new();
    private Data data = new();
    private Timer? saveTimer;

    public AppSettings(string? directory = null)
    {
        var dir = directory ?? MarkStore.DefaultDirectory;
        Directory.CreateDirectory(dir);
        file = Path.Combine(dir, "settings.json");
        try
        {
            if (File.Exists(file)) data = JsonSerializer.Deserialize<Data>(File.ReadAllText(file)) ?? new Data();
        }
        catch { data = new Data(); }
    }

    public bool WriteSidecars { get => data.WriteSidecars; set { data.WriteSidecars = value; Changed(); } }
    public bool AdvanceAfterLabel { get => data.AdvanceAfterLabel; set { data.AdvanceAfterLabel = value; Changed(); } }
    public bool IncludeSubfolders { get => data.IncludeSubfolders; set { data.IncludeSubfolders = value; Changed(); } }
    public bool InspectorVisible { get => data.InspectorVisible; set { data.InspectorVisible = value; Changed(); } }
    public bool SidebarVisible { get => data.SidebarVisible; set { data.SidebarVisible = value; Changed(); } }
    public bool CopyAsJpeg { get => data.CopyAsJpeg; set { data.CopyAsJpeg = value; Changed(); } }
    public int CopyJpegEdge { get => CopyFormat.KnownEdge(data.CopyJpegEdge); set { data.CopyJpegEdge = value; Changed(); } }
    public int TipStep { get => data.TipStep; set { data.TipStep = value; Changed(); } }

    public double SidebarWidth
    {
        get => Math.Clamp(data.SidebarWidth, MinSidebarWidth, MaxSidebarWidth);
        set { data.SidebarWidth = Math.Clamp(value, MinSidebarWidth, MaxSidebarWidth); Changed(); }
    }

    public const double MinSidebarWidth = 180, MaxSidebarWidth = 520, DefaultSidebarWidth = 230;

    public double ThumbSize
    {
        get => data.ThumbSize;
        set { data.ThumbSize = Math.Clamp(value, 110, 420); Changed(); }
    }

    public IReadOnlyList<string> Recents => data.Recents.Where(Directory.Exists).ToList();

    public void AddRecent(string path)
    {
        data.Recents.RemoveAll(p => string.Equals(p, path, StringComparison.OrdinalIgnoreCase));
        data.Recents.Insert(0, path);
        if (data.Recents.Count > 10) data.Recents.RemoveRange(10, data.Recents.Count - 10);
        Changed();
    }

    public void ClearRecents() { data.Recents.Clear(); Changed(); }

    private void Changed()
    {
        lock (gate) saveTimer ??= new Timer(_ => Flush(), null, 500, Timeout.Infinite);
    }

    public void Flush()
    {
        string json;
        lock (gate)
        {
            saveTimer?.Dispose();
            saveTimer = null;
            json = JsonSerializer.Serialize(data, new JsonSerializerOptions { WriteIndented = true });
        }
        try
        {
            var tmp = file + ".tmp";
            File.WriteAllText(tmp, json);
            File.Move(tmp, file, overwrite: true);
        }
        catch { /* preferences are never worth a crash */ }
    }
}
