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

    protected override void OnExit(ExitEventArgs e)
    {
        services?.Flush();
        base.OnExit(e);
    }
}
