using System.Diagnostics;
using System.IO;
using System.Windows.Threading;
using Microsoft.VisualBasic.FileIO;
using Winnow.Core;

namespace Winnow.App.Services;

/// <summary>Runs Library callbacks on the WPF UI thread.</summary>
public sealed class DispatcherUi : IUiContext
{
    private sealed class TimerHandle(DispatcherTimer timer) : IDisposable
    {
        public void Dispose() => timer.Stop();
    }

    private readonly Dispatcher dispatcher;

    public DispatcherUi(Dispatcher dispatcher) => this.dispatcher = dispatcher;

    public void Post(Action action)
    {
        if (dispatcher.CheckAccess()) action();
        else dispatcher.BeginInvoke(action);
    }

    public IDisposable Delay(TimeSpan delay, Action action)
    {
        var timer = new DispatcherTimer(DispatcherPriority.Normal, dispatcher) { Interval = delay };
        timer.Tick += (_, _) => { timer.Stop(); action(); };
        timer.Start();
        return new TimerHandle(timer);
    }
}

/// <summary>Recycle Bin deletes (undoable from Explorer) or permanent deletes.
/// Removable media such as SD cards have no Recycle Bin, so Windows deletes there for good —
/// the delete dialog says so rather than pretending otherwise.</summary>
public sealed class RecycleBinRemover : IFileRemover
{
    public void Remove(string path, DeleteMode mode)
    {
        if (mode == DeleteMode.Permanent)
        {
            var attributes = File.GetAttributes(path);
            if ((attributes & FileAttributes.ReadOnly) != 0) File.SetAttributes(path, attributes & ~FileAttributes.ReadOnly);
            File.Delete(path);
            return;
        }
        FileSystem.DeleteFile(path, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin, UICancelOption.ThrowException);
    }
}

public static class Shell
{
    /// <summary>Opens Explorer with the files selected.</summary>
    public static void Reveal(IEnumerable<string> paths)
    {
        var first = paths.FirstOrDefault(File.Exists);
        if (first is null) return;
        Start("explorer.exe", $"/select,\"{first}\"");
    }

    public static void OpenFolder(string folder) => Start("explorer.exe", $"\"{folder}\"");

    public static void OpenWithDefaultApp(string path)
    {
        try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true }); }
        catch { /* no associated app */ }
    }

    private static void Start(string exe, string args)
    {
        try { Process.Start(new ProcessStartInfo(exe, args) { UseShellExecute = true }); }
        catch { /* Explorer missing is not our problem */ }
    }
}
