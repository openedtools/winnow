using System.Text.Json;

namespace Winnow.Core;

/// <summary>Local backup of culling decisions, keyed by a file fingerprint (name + size + mtime).
/// Lives in the app-data folder so decisions survive even when XMP sidecars can't be written
/// (read-only card, sidecars turned off) — and never touches the user's photo folders.</summary>
public sealed class MarkStore : IDisposable
{
    private sealed record Entry(int? Label, int Rating, bool Rejected);

    private readonly object gate = new();
    private readonly string file;
    private Dictionary<string, Entry> map = new();
    private Timer? saveTimer;

    /// <summary>Where the app keeps its data: <c>%APPDATA%\Winnow</c> on Windows.</summary>
    public static string DefaultDirectory =>
        System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Winnow");

    public MarkStore(string? directory = null)
    {
        var dir = directory ?? DefaultDirectory;
        Directory.CreateDirectory(dir);
        file = System.IO.Path.Combine(dir, "marks.json");
        try
        {
            if (File.Exists(file))
                map = JsonSerializer.Deserialize<Dictionary<string, Entry>>(File.ReadAllText(file)) ?? new();
        }
        catch { map = new(); }
    }

    public MarkState? State(string fingerprint)
    {
        lock (gate) return map.TryGetValue(fingerprint, out var e) ? new MarkState(e.Label, e.Rating, e.Rejected) : null;
    }

    public void Set(MarkState state, string fingerprint)
    {
        lock (gate)
        {
            if (state.IsEmpty) map.Remove(fingerprint);
            else map[fingerprint] = new Entry(state.Label, state.Rating, state.Rejected);
            saveTimer ??= new Timer(_ => Flush(), null, 1000, Timeout.Infinite);
        }
    }

    public void Flush()
    {
        string json;
        lock (gate)
        {
            saveTimer?.Dispose();
            saveTimer = null;
            json = JsonSerializer.Serialize(map);
        }
        try
        {
            var tmp = file + ".tmp";
            File.WriteAllText(tmp, json);
            File.Move(tmp, file, overwrite: true);
        }
        catch { /* losing the backup must never break culling */ }
    }

    public void Dispose() => Flush();
}
