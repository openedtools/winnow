using System.Windows.Threading;
using Winnow.App.Imaging;
using Winnow.Core;

namespace Winnow.App.Services;

/// <summary>Everything the window needs, wired together once at startup.</summary>
public sealed class AppServices
{
    public AppSettings Settings { get; }
    public MarkStore Marks { get; }
    public SidecarWriter Sidecars { get; }
    public ImagePipeline Pipeline { get; }
    public Library Library { get; }

    public AppServices(Dispatcher dispatcher)
    {
        Settings = new AppSettings();
        Marks = new MarkStore();
        Sidecars = new SidecarWriter(System.IO.Path.Combine(MarkStore.DefaultDirectory, "unwritten-sidecars.json"));
        Pipeline = new ImagePipeline();
        Library = new Library(Settings, Marks, Sidecars, Pipeline, new DispatcherUi(dispatcher));
    }

    /// <summary>Writes pending sidecars, the mark backup and preferences. Safe to call repeatedly; runs at exit.</summary>
    public void Flush()
    {
        try { Sidecars.Flush(); } catch { }
        try { Marks.Flush(); } catch { }
        try { Settings.Flush(); } catch { }
    }
}
