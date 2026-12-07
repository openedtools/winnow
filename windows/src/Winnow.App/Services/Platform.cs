using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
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
    /// <summary>Most Explorer windows one reveal may open (photos from "include subfolders" can span many folders).</summary>
    private const int MaxRevealWindows = 3;

    /// <summary>Opens Explorer with all the files selected. <c>explorer /select</c> only takes one file, so several
    /// files in a folder go through the shell's own select-items call; if that fails, the first file is still selected.</summary>
    public static void Reveal(IEnumerable<string> paths)
    {
        var existing = paths.Where(File.Exists).ToList();
        if (existing.Count == 0) return;
        if (existing.Count == 1)
        {
            Start("explorer.exe", $"/select,\"{existing[0]}\"");
            return;
        }

        foreach (var folder in existing.GroupBy(p => Path.GetDirectoryName(p) ?? "", StringComparer.OrdinalIgnoreCase).Take(MaxRevealWindows))
        {
            if (folder.Key.Length == 0 || !SelectInExplorer(folder.Key, folder.ToList()))
                Start("explorer.exe", $"/select,\"{folder.First()}\"");
        }
    }

    private static bool SelectInExplorer(string folder, List<string> files)
    {
        var owned = new List<IntPtr>();                         // every pidl we must free
        try
        {
            if (SHParseDisplayName(folder, IntPtr.Zero, out var folderPidl, 0, out _) != 0 || folderPidl == IntPtr.Zero) return false;
            owned.Add(folderPidl);

            var children = new List<IntPtr>();
            foreach (var file in files)
            {
                if (SHParseDisplayName(file, IntPtr.Zero, out var absolute, 0, out _) != 0 || absolute == IntPtr.Zero) continue;
                owned.Add(absolute);
                children.Add(ILFindLastID(absolute));           // points into `absolute`; not separately freed
            }
            if (children.Count == 0) return false;
            return SHOpenFolderAndSelectItems(folderPidl, (uint)children.Count, children.ToArray(), 0) >= 0;
        }
        catch
        {
            return false;
        }
        finally
        {
            foreach (var pidl in owned) ILFree(pidl);
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int SHParseDisplayName(string name, IntPtr bindingContext, out IntPtr pidl, uint attributesIn, out uint attributesOut);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHOpenFolderAndSelectItems(IntPtr folderPidl, uint count, [In, MarshalAs(UnmanagedType.LPArray)] IntPtr[] children, uint flags);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern IntPtr ILFindLastID(IntPtr pidl);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern void ILFree(IntPtr pidl);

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
