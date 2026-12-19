using System.Windows;
using Winnow.App.Services;

namespace Winnow.App;

public partial class App : Application
{
    private AppServices? services;

#pragma warning disable WPF0001 // ThemeMode is experimental
    protected override void OnStartup(StartupEventArgs e)
    {
        // Fluent dark theme for the standard controls (menus, scroll bars, text boxes, check boxes).
        // Our own controls paint with explicit brushes, so if a machine can't apply it the app still looks right.
        try { ThemeMode = ThemeMode.Dark; } catch { }
        base.OnStartup(e);

        DispatcherUnhandledException += (_, args) =>
        {
            Log(args.Exception);
            services?.Library.Flash($"Something went wrong: {args.Exception.Message}", 8);
            args.Handled = true;
        };

        services = new AppServices(Dispatcher);
        var window = new MainWindow(services);
        MainWindow = window;
        window.Show();

        // "Open with Winnow" / `Winnow.exe <folder or photo>`
        if (e.Args.Length > 0) window.OpenPath(e.Args[0]);
    }
#pragma warning restore WPF0001

    /// <summary>Unhandled UI exceptions are swallowed so a bug can't close the window mid-cull, which also makes them
    /// invisible. Keep a small log (%LOCALAPPDATA%\Winnow\winnow.log) so they can be found and reported.</summary>
    internal static void Log(Exception exception)
    {
        try
        {
            var dir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Winnow");
            System.IO.Directory.CreateDirectory(dir);
            var path = System.IO.Path.Combine(dir, "winnow.log");
            if (System.IO.File.Exists(path) && new System.IO.FileInfo(path).Length > 1_000_000) System.IO.File.Delete(path);
            System.IO.File.AppendAllText(path, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss}  {exception}{Environment.NewLine}{Environment.NewLine}");
        }
        catch { /* logging must never throw */ }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        services?.Flush();
        base.OnExit(e);
    }
}
