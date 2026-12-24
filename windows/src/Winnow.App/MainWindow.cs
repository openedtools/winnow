using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;
using Winnow.App.Controls;
using Winnow.App.Dialogs;
using Winnow.App.Services;
using Winnow.Core;
using Path = System.IO.Path;

namespace Winnow.App;

/// <summary>The one window: toolbar, optional folder sidebar, filter bar, photo grid / loupe, status bar and
/// optional inspector. Built in code (no XAML) so layout and behavior live next to each other and the whole
/// thing is easy to follow when reviewing a diff.</summary>
public sealed class MainWindow : Window
{
    private readonly AppServices services;
    private readonly Library lib;
    private readonly AppSettings settings;
    private readonly Coalescer chrome;

    // views
    private readonly SidebarView sidebar;
    private readonly FilterBar filterBar;
    private readonly PhotoGrid grid;
    private readonly LoupeView loupe;
    private readonly BurstStrip burstStrip;      // the other shots of the same moment, under the loupe
    private readonly DockPanel loupeStage;
    private readonly InspectorView inspector;
    private readonly WelcomeView welcome;
    private readonly ScrollViewer gridScroll;

    // toolbar
    private readonly Chip sidebarToggle = new(), openButton = new(), reloadButton = new(), subfoldersButton = new(), gridButton = new(), loupeButton = new(),
                          sortButton = new(), inspectorButton = new(), copyButton = new(), moreButton = new();
    private readonly TextBlock titleText = new(), subtitleText = new();
    private readonly Chip emptySubfolders;       // "Include Subfolders" on the empty-folder screen
    private readonly Chip toTop;                 // floating "back to the top" over the grid
    private readonly TipGuide tips;
    private readonly TipCard tipCard;            // the first-run tip that fits now
    private int lastLabeledCount;
    private bool lastOnlyLabeled;
    private readonly Slider thumbSlider;
    private readonly StackPanel sliderPanel;
    private readonly Border toolbar;
    private Border segmented = null!;           // built with the toolbar

    // overlays and status
    private readonly Border scanning, emptyFolder, noMatches, dropOverlay, toast, statusBar;
    private readonly TextBlock toastText = new(), statusSelection = new(), statusShown = new(), statusRejected = new(),
                               statusCopy = new(), statusCaching = new(), statusHint = new();
    private readonly ProgressBar copyBar = new(), cachingBar = new();
    private readonly StackPanel copyPanel, cachingPanel;

    private readonly ColumnDefinition sidebarColumn = new(), inspectorColumn = new();
    private readonly Grid mainColumn = new();

    public MainWindow(AppServices services)
    {
        this.services = services;
        lib = services.Library;
        settings = services.Settings;

        Title = "Winnow";
        // Fit the default size to the screen: on a 1080p laptop at 125-150% scaling, 820 DIPs is taller than the
        // work area and the status bar opened hidden behind the taskbar.
        var work = SystemParameters.WorkArea;
        MinWidth = Math.Min(860, work.Width);
        MinHeight = Math.Min(560, work.Height);
        Width = Math.Max(MinWidth, Math.Min(1280, work.Width - 40));
        Height = Math.Max(MinHeight, Math.Min(820, work.Height - 40));
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Theme.Window;
        Foreground = Theme.Primary;
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI");
        FontSize = 13;
        AllowDrop = true;
        UseLayoutRounding = true;

        // ── content views ────────────────────────────────────────────────
        grid = new PhotoGrid(lib, services.Pipeline) { CellSize = settings.ThumbSize };
        gridScroll = new ScrollViewer
        {
            CanContentScroll = true,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = grid,
            Focusable = false,
        };
        loupe = new LoupeView(lib, services.Pipeline);
        burstStrip = new BurstStrip(lib, services.Pipeline) { Visibility = Visibility.Collapsed };
        DockPanel.SetDock(burstStrip, Dock.Bottom);
        loupeStage = new DockPanel { Visibility = Visibility.Collapsed };
        loupeStage.Children.Add(burstStrip);
        loupeStage.Children.Add(loupe);
        sidebar = new SidebarView(lib, (path, deep) => OpenFolder(path, null, deep), settings.SidebarWidth, w => settings.SidebarWidth = w);
        filterBar = new FilterBar(lib);
        inspector = new InspectorView(lib);
        welcome = new WelcomeView(settings, ChooseFolder, (path, deep) => OpenFolder(path, null, deep));

        scanning = Overlay(CenteredStack(
            new ProgressBar { IsIndeterminate = true, Width = 180, Height = 4, Foreground = Theme.Accent },
            Label("Reading folder…", 13, Theme.Secondary, top: 12)));
        scanning.Visibility = Visibility.Collapsed;

        var chooseAnother = new Chip(7) { Padding = new Thickness(18, 8, 18, 8), ActiveFill = Theme.ChipActive, Active = true, RestForeground = Theme.Primary, Margin = new Thickness(0, 14, 0, 0) };
        chooseAnother.Label("Choose Another Folder…", 13);
        chooseAnother.Click += ChooseFolder;
        emptySubfolders = new Chip(7) { Padding = new Thickness(18, 8, 18, 8), RestForeground = Theme.Primary, Margin = new Thickness(0, 8, 0, 0) };
        emptySubfolders.Label("Include Subfolders", 13);
        emptySubfolders.Click += ToggleSubfolders;
        emptyFolder = Overlay(CenteredStack(
            Glyph("", 40),
            Label("No photos in this folder", 18, Theme.Primary, top: 10, weight: FontWeights.SemiBold),
            Label("Winnow reads RAW (ARW, CR2/CR3, NEF, RAF, DNG, ORF, RW2 …), JPEG, HEIC and TIFF.", 13, Theme.Secondary, top: 6, wrap: 360),
            chooseAnother, emptySubfolders), opaque: true);
        emptyFolder.Visibility = Visibility.Collapsed;

        var showAll = new Chip(7) { Padding = new Thickness(18, 8, 18, 8), ActiveFill = Theme.ChipActive, Active = true, RestForeground = Theme.Primary, Margin = new Thickness(0, 14, 0, 0) };
        showAll.Label("Show All Photos", 13);
        showAll.Click += lib.ClearFilters;
        noMatches = Overlay(CenteredStack(
            Glyph("", 40),
            Label("Nothing matches this filter", 18, Theme.Primary, top: 10, weight: FontWeights.SemiBold),
            Label("Label photos with the number keys 1–8, then filter to see them.", 13, Theme.Secondary, top: 6),
            showAll), opaque: true);
        noMatches.Visibility = Visibility.Collapsed;

        dropOverlay = new Border
        {
            Margin = new Thickness(10), CornerRadius = new CornerRadius(14), IsHitTestVisible = false,
            BorderBrush = Theme.Accent, BorderThickness = new Thickness(3), Background = Theme.AccentSoft,
            Child = new TextBlock { Text = "Drop a folder to open it", FontSize = 18, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
            Visibility = Visibility.Collapsed,
        };

        // A small panel in the app's own shape (8 DIP corners like the tiles and fields), not a capsule.
        toastText.FontSize = 12.5;
        toastText.FontWeight = FontWeights.SemiBold;
        toast = new Border
        {
            Background = Theme.Toast, CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 9, 14, 9),
            BorderBrush = Theme.Hairline, BorderThickness = new Thickness(1),
            Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 16, ShadowDepth = 2, Direction = 270, Opacity = 0.35 },
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 0, 16), IsHitTestVisible = false, Visibility = Visibility.Collapsed,
            Child = toastText,
        };

        // Back to top: appears once the grid is scrolled more than a screen down (a new sort keeps the current photo
        // in view, which can leave the grid far down the list).
        toTop = new Chip(8)
        {
            Padding = new Thickness(10, 8, 10, 8), ActiveFill = Theme.Toast, ActiveForeground = Theme.White, Active = true,
            BorderBrush = Theme.Hairline, BorderThickness = new Thickness(1), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 22, 16), ToolTip = "Back to the top", Visibility = Visibility.Collapsed,
            Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 12, ShadowDepth = 2, Direction = 270, Opacity = 0.35 },
        };
        toTop.Glyph("", 14);
        toTop.Click += () => gridScroll.ScrollToTop();
        gridScroll.ScrollChanged += (_, _) => UpdateToTop();

        // First-run tips (TipRules decides what each event means).
        tips = new TipGuide(() => settings.TipStep, v => settings.TipStep = v);
        tipCard = new TipCard(tips);
        tips.Changed += () => chrome.Request();
        lib.PhotosCopied += () => tips.Handle(TipEvent.Copied);

        // ── toolbar ──────────────────────────────────────────────────────
        thumbSlider = new Slider
        {
            Minimum = 110, Maximum = 420, Width = 96, Value = settings.ThumbSize, Focusable = false,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 6, 0), ToolTip = "Thumbnail size ([ and ])",
        };
        thumbSlider.ValueChanged += (_, e) =>
        {
            grid.CellSize = e.NewValue;
            settings.ThumbSize = e.NewValue;
        };
        sliderPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 6, 0) };
        sliderPanel.Children.Add(IconText("", 9));
        sliderPanel.Children.Add(thumbSlider);
        sliderPanel.Children.Add(IconText("", 14));

        toolbar = BuildToolbar();

        // ── status bar ───────────────────────────────────────────────────
        copyPanel = ProgressPanel(copyBar, statusCopy);
        cachingPanel = ProgressPanel(cachingBar, statusCaching);
        statusHint.Text = "1–8 label  ·  X reject  ·  F labeled  ·  U unlabeled  ·  Space loupe  ·  ? all keys";
        statusHint.Foreground = Theme.Tertiary;
        statusSelection.Foreground = Theme.Primary;
        statusBar = new Border
        {
            Height = 26, Background = Theme.Bar, BorderBrush = Theme.Hairline, BorderThickness = new Thickness(0, 1, 0, 0),
            Padding = new Thickness(14, 0, 14, 0), Child = BuildStatusBar(),
        };

        // ── layout ───────────────────────────────────────────────────────
        var stage = new Grid { ClipToBounds = true };
        stage.Children.Add(welcome);
        stage.Children.Add(gridScroll);
        stage.Children.Add(loupeStage);
        stage.Children.Add(emptyFolder);
        stage.Children.Add(noMatches);
        stage.Children.Add(scanning);
        stage.Children.Add(dropOverlay);
        stage.Children.Add(toTop);
        stage.Children.Add(tipCard);
        stage.Children.Add(toast);

        mainColumn.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        mainColumn.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        mainColumn.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetRow(stage, 1);
        Grid.SetRow(statusBar, 2);
        mainColumn.Children.Add(filterBar);
        mainColumn.Children.Add(stage);
        mainColumn.Children.Add(statusBar);

        var body = new Grid();
        sidebarColumn.Width = GridLength.Auto;
        inspectorColumn.Width = GridLength.Auto;
        body.ColumnDefinitions.Add(sidebarColumn);
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        body.ColumnDefinitions.Add(inspectorColumn);
        Grid.SetColumn(mainColumn, 1);
        Grid.SetColumn(inspector, 2);
        body.Children.Add(sidebar);
        body.Children.Add(mainColumn);
        body.Children.Add(inspector);

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        Grid.SetRow(body, 1);
        root.Children.Add(toolbar);
        root.Children.Add(body);
        Content = root;

        // ── wiring ───────────────────────────────────────────────────────
        grid.ExportRequested += ShowExport;
        grid.DeleteRequested += DeleteSelection;
        grid.OpenRequested += () => lib.ShowLoupe();
        filterBar.DeleteShownRequested += () =>
            DeleteFlow.ConfirmAndDelete(this, lib, lib.Visible.Select(i => lib.Photos[i]).ToList(), "These are the photos you didn’t label.");
        filterBar.DeleteRejectedRequested += DeleteRejected;

        chrome = new Coalescer(Dispatcher, UpdateChrome);
        lib.PropertyChanged += (_, _) => chrome.Request();
        lib.Reloaded += () => chrome.Request();

        PreviewKeyDown += OnPreviewKeyDown;
        DragEnter += OnDragOver;
        DragOver += OnDragOver;
        DragLeave += (_, _) => dropOverlay.Visibility = Visibility.Collapsed;
        Drop += OnDrop;
        Activated += async (_, _) =>
        {
            sidebar.RefreshDevices(); sidebar.RefreshFolders();
            // Checked off the UI thread: a dropped network share can take seconds to answer.
            if (lib.FolderPath is { } open && !await Task.Run(() => System.IO.Directory.Exists(open)) && lib.FolderPath == open)
                lib.CloseIfFolderGone();
            if (!lib.HasFolder) welcome.Reload();
        };
        Closing += (_, _) => services.Flush();
        Loaded += (_, _) => Keyboard.Focus(grid);
        // A card pulled or ejected while Winnow is in front: react at once, not on the next switch back to the app.
        SourceInitialized += (_, _) =>
            System.Windows.Interop.HwndSource.FromHwnd(new System.Windows.Interop.WindowInteropHelper(this).Handle)?.AddHook(OnDeviceChange);

        UpdateChrome();
    }

    private const int WmDeviceChange = 0x0219, DbtDeviceArrival = 0x8000, DbtDeviceRemoveComplete = 0x8004, DbtDevtypVolume = 2;

    /// <summary>WM_DEVICECHANGE for a volume: its DEV_BROADCAST_VOLUME carries a bit per drive letter.</summary>
    private IntPtr OnDeviceChange(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg != WmDeviceChange || lParam == IntPtr.Zero) return IntPtr.Zero;
        int kind = wParam.ToInt32();
        if (kind != DbtDeviceArrival && kind != DbtDeviceRemoveComplete) return IntPtr.Zero;
        try
        {
            if (System.Runtime.InteropServices.Marshal.ReadInt32(lParam, 4) != DbtDevtypVolume) return IntPtr.Zero;
            int mask = System.Runtime.InteropServices.Marshal.ReadInt32(lParam, 12);
            for (int i = 0; i < 26; i++)
            {
                if ((mask & (1 << i)) == 0) continue;
                var root = $"{(char)('A' + i)}:\\";
                if (kind == DbtDeviceRemoveComplete) lib.VolumeRemoved(root);
                else lib.VolumeArrived(root).ContinueWith(t => App.Log(t.Exception!), TaskContinuationOptions.OnlyOnFaulted);
            }
            sidebar.RefreshDevices();
            if (!lib.HasFolder) welcome.Reload();
        }
        catch (Exception e) { App.Log(e); }
        return IntPtr.Zero;
    }

    // MARK: Building blocks

    private Border BuildToolbar()
    {
        sidebarToggle.Glyph("", 15); sidebarToggle.ToolTip = "Show or hide the folder list (Ctrl+B)";
        sidebarToggle.Click += ToggleSidebar;

        openButton.Glyph("", 15); openButton.ToolTip = "Open a folder or memory card (Ctrl+O)";
        openButton.Click += ChooseFolder;

        reloadButton.Glyph("", 15); reloadButton.ToolTip = "Re-scan this folder (Ctrl+R)";
        reloadButton.Click += () => _ = lib.ReloadAsync();

        // Out in the toolbar rather than buried in More: a parent like Pictures often holds only a few photos itself.
        subfoldersButton.Glyph("", 13); subfoldersButton.Label("Subfolders", 12, FontWeights.SemiBold, 6);
        subfoldersButton.ToolTip = "Also show photos in this folder's subfolders (Ctrl+Shift+S)";
        subfoldersButton.Margin = new Thickness(4, 0, 0, 0);
        subfoldersButton.Click += ToggleSubfolders;

        titleText.FontSize = 13; titleText.FontWeight = FontWeights.SemiBold; titleText.HorizontalAlignment = HorizontalAlignment.Center;
        titleText.TextTrimming = TextTrimming.CharacterEllipsis; titleText.MaxWidth = 380;
        subtitleText.FontSize = 11; subtitleText.Foreground = Theme.Secondary; subtitleText.HorizontalAlignment = HorizontalAlignment.Center;
        var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, Children = { titleText, subtitleText } };

        gridButton.Glyph("", 14); gridButton.ToolTip = "Grid (G)"; gridButton.Padding = new Thickness(11, 5, 11, 5);
        gridButton.Click += lib.ShowGrid;
        loupeButton.Glyph("", 14); loupeButton.ToolTip = "Loupe (Space)"; loupeButton.Padding = new Thickness(11, 5, 11, 5);
        loupeButton.Click += lib.ShowLoupe;
        segmented = new Border
        {
            CornerRadius = new CornerRadius(8), Background = Theme.Tile, Padding = new Thickness(2), VerticalAlignment = VerticalAlignment.Center,
            Child = new StackPanel { Orientation = Orientation.Horizontal, Children = { gridButton, loupeButton } },
        };

        sortButton.Glyph("", 14); sortButton.ToolTip = "Sort order";
        sortButton.Click += ShowSortMenu;

        inspectorButton.Glyph("", 15); inspectorButton.ToolTip = "Info panel (I)";
        inspectorButton.Click += ToggleInspector;

        copyButton.Glyph("", 14); copyButton.Label("Copy", 12, FontWeights.SemiBold, 6);
        copyButton.ToolTip = "Copy the shown or selected photos to a folder (Ctrl+E)";
        copyButton.Click += ShowExport;

        moreButton.Glyph("", 15); moreButton.ToolTip = "More";
        moreButton.Click += ShowMoreMenu;

        var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Children = { sidebarToggle, openButton, reloadButton, subfoldersButton } };
        var right = new StackPanel
        {
            Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right,
            Children = { segmented, sliderPanel, sortButton, inspectorButton, copyButton, moreButton },
        };

        var row = new Grid();
        row.Children.Add(left);
        row.Children.Add(titles);
        row.Children.Add(right);
        return new Border
        {
            Height = 46, Padding = new Thickness(10, 0, 10, 0), Background = Theme.Bar,
            BorderBrush = Theme.Hairline, BorderThickness = new Thickness(0, 0, 0, 1), Child = row,
        };
    }

    private UIElement BuildStatusBar()
    {
        foreach (var t in new[] { statusSelection, statusShown, statusRejected, statusCopy, statusCaching, statusHint })
        {
            t.FontSize = 11;
            t.VerticalAlignment = VerticalAlignment.Center;
            if (!ReferenceEquals(t, statusSelection) && !ReferenceEquals(t, statusHint)) t.Foreground = Theme.Secondary;
        }
        var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var t in new[] { statusSelection, statusShown, statusRejected })
        {
            t.Margin = new Thickness(0, 0, 14, 0);
            left.Children.Add(t);
        }
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(copyPanel);
        right.Children.Add(cachingPanel);
        right.Children.Add(statusHint);
        var row = new Grid();
        row.Children.Add(left);
        row.Children.Add(right);
        return row;
    }

    private static StackPanel ProgressPanel(ProgressBar bar, TextBlock text)
    {
        bar.Width = 70; bar.Height = 4; bar.Minimum = 0; bar.Maximum = 1; bar.Foreground = Theme.Accent;
        bar.Margin = new Thickness(0, 0, 6, 0); bar.VerticalAlignment = VerticalAlignment.Center;
        text.Foreground = Theme.Secondary;
        return new StackPanel
        {
            Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 16, 0), Visibility = Visibility.Collapsed,
            Children = { bar, text },
        };
    }

    private static Border Overlay(UIElement content, bool opaque = false) => new()
    {
        Background = opaque ? Theme.Window : null, Child = content,
    };

    private static StackPanel CenteredStack(params UIElement[] children)
    {
        var panel = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        foreach (var c in children) panel.Children.Add(c);
        return panel;
    }

    private static TextBlock Label(string text, double size, Brush brush, double top = 0, FontWeight? weight = null, double wrap = 0)
    {
        var block = new TextBlock
        {
            Text = text, FontSize = size, Foreground = brush, FontWeight = weight ?? FontWeights.Normal,
            HorizontalAlignment = HorizontalAlignment.Center, TextAlignment = TextAlignment.Center, Margin = new Thickness(0, top, 0, 0),
        };
        if (wrap > 0) { block.TextWrapping = TextWrapping.Wrap; block.MaxWidth = wrap; }
        return block;
    }

    private static TextBlock Glyph(string glyph, double size) => new()
    {
        Text = glyph, FontFamily = Chip.IconFont, FontSize = size, Foreground = Theme.Secondary, HorizontalAlignment = HorizontalAlignment.Center,
    };

    private static TextBlock IconText(string glyph, double size) => new()
    {
        Text = glyph, FontFamily = Chip.IconFont, FontSize = size, Foreground = Theme.Secondary, VerticalAlignment = VerticalAlignment.Center,
    };

    // MARK: State → UI

    private void UpdateToTop() =>
        toTop.Visibility = lib.HasPhotos && lib.ViewMode == ViewMode.Grid && gridScroll.ViewportHeight > 0
                           && gridScroll.VerticalOffset > gridScroll.ViewportHeight
            ? Visibility.Visible : Visibility.Collapsed;

    private void UpdateChrome()
    {
        bool hasFolder = lib.HasFolder;
        bool hasPhotos = lib.HasPhotos;
        bool loupeMode = lib.ViewMode == ViewMode.Loupe && hasPhotos;

        Title = hasFolder ? $"{lib.FolderTitle} — Winnow" : "Winnow";

        // toolbar
        sidebarToggle.Visibility = reloadButton.Visibility = subfoldersButton.Visibility = hasFolder ? Visibility.Visible : Visibility.Collapsed;
        subfoldersButton.Active = settings.IncludeSubfolders;
        emptySubfolders.Visibility = settings.IncludeSubfolders ? Visibility.Collapsed : Visibility.Visible;
        titleText.Text = lib.FolderTitle;
        titleText.Visibility = subtitleText.Visibility = hasFolder ? Visibility.Visible : Visibility.Collapsed;
        subtitleText.Text = $"{Format.Plural(lib.TotalCount, "photo")}" + (lib.LabeledCount > 0 ? $"  ·  {lib.LabeledCount} labeled" : "");
        gridButton.Active = lib.ViewMode == ViewMode.Grid;
        loupeButton.Active = lib.ViewMode == ViewMode.Loupe;
        foreach (var element in new UIElement[] { segmented, sortButton, inspectorButton, copyButton, moreButton })
            element.Visibility = hasFolder ? Visibility.Visible : Visibility.Collapsed;
        sliderPanel.Visibility = hasFolder && lib.ViewMode == ViewMode.Grid ? Visibility.Visible : Visibility.Collapsed;
        copyButton.IsEnabled = lib.VisibleCount > 0;
        inspectorButton.Active = settings.InspectorVisible;

        // layout
        sidebar.Visibility = hasFolder && settings.SidebarVisible ? Visibility.Visible : Visibility.Collapsed;
        inspector.Visibility = hasFolder && settings.InspectorVisible ? Visibility.Visible : Visibility.Collapsed;
        filterBar.Visibility = statusBar.Visibility = hasFolder ? Visibility.Visible : Visibility.Collapsed;

        // stage
        welcome.Visibility = hasFolder ? Visibility.Collapsed : Visibility.Visible;
        gridScroll.Visibility = hasFolder ? Visibility.Visible : Visibility.Collapsed;
        loupeStage.Visibility = loupeMode ? Visibility.Visible : Visibility.Collapsed;
        var burst = loupeMode ? lib.CurrentBurst : Array.Empty<int>();
        burstStrip.Visibility = burst.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        burstStrip.Sync(burst);
        double lift = burst.Count > 0 ? BurstStrip.StripHeight : 0;            // tips and messages sit above the strip
        toast.Margin = new Thickness(0, 0, 0, 16 + lift);
        tipCard.Margin = new Thickness(0, 0, 0, 58 + lift);
        scanning.Visibility = hasFolder && lib.IsScanning ? Visibility.Visible : Visibility.Collapsed;
        emptyFolder.Visibility = hasFolder && !lib.IsScanning && !hasPhotos ? Visibility.Visible : Visibility.Collapsed;
        noMatches.Visibility = hasFolder && !lib.IsScanning && hasPhotos && lib.VisibleCount == 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateToTop();
        NoteTipEvents();
        tipCard.Update(hasFolder && !lib.IsScanning && hasPhotos, lib.LabeledCount);
        toast.Visibility = lib.Toast is null ? Visibility.Collapsed : Visibility.Visible;
        toastText.Text = lib.Toast ?? "";
        toastText.Foreground = Theme.White;
        if (loupeMode) loupe.Sync(); else loupe.Leave();

        // status bar
        statusSelection.Text = lib.SelectionSummary;
        statusShown.Text = $"{lib.VisibleCount} shown";
        statusRejected.Text = lib.RejectedCount > 0 ? $"{lib.RejectedCount} rejected" : "";
        statusRejected.Visibility = lib.RejectedCount > 0 ? Visibility.Visible : Visibility.Collapsed;

        if (lib.CopyJob is { State: ExportJob.JobState.Running } job)
        {
            copyPanel.Visibility = Visibility.Visible;
            copyBar.Value = job.Progress;
            var name = Path.GetFileName((job.Destination ?? "").TrimEnd('\\', '/'));
            statusCopy.Text = $"Copying {Math.Min(job.Done + 1, job.Total)}/{job.Total} to {(name.Length > 0 ? name : "folder")}";
            pollCopy ??= StartPollingCopy();
        }
        else
        {
            copyPanel.Visibility = Visibility.Collapsed;
            pollCopy?.Stop();
            pollCopy = null;
        }

        bool caching = lib.TotalCount > 0 && lib.ThumbsDone < lib.TotalCount;
        cachingPanel.Visibility = caching ? Visibility.Visible : Visibility.Collapsed;
        if (caching)
        {
            cachingBar.Value = (double)lib.ThumbsDone / Math.Max(1, lib.TotalCount);
            statusCaching.Text = $"Caching {lib.ThumbsDone}/{lib.TotalCount}";
        }
    }

    // The copy job raises its own events on a worker thread and Library only republishes the job object, so poll
    // lightly while a copy is running to keep the status bar's progress moving.
    private System.Windows.Threading.DispatcherTimer? pollCopy;

    private System.Windows.Threading.DispatcherTimer StartPollingCopy()
    {
        var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
        timer.Tick += (_, _) => chrome.Request();
        timer.Start();
        return timer;
    }

    // MARK: Actions

    private void ChooseFolder()
    {
        var dialog = new OpenFolderDialog { Title = "Choose a folder or memory card to cull" };
        if (dialog.ShowDialog(this) == true) OpenFolder(dialog.FolderName, null, deepFallback: true);
    }

    public void OpenFolder(string path, string? selecting = null, bool deepFallback = true)
    {
        settings.AddRecent(path);
        _ = OpenSafelyAsync(path, selecting, deepFallback);
    }

    /// <summary>Open a folder — or, given a file, its folder with that file selected.</summary>
    public void OpenPath(string path)
    {
        try
        {
            if (Directory.Exists(path)) OpenFolder(path);
            else if (File.Exists(path) && Path.GetDirectoryName(path) is { Length: > 0 } dir) OpenFolder(dir, Path.GetFileName(path));
        }
        catch { /* a path that can't be inspected can't be opened */ }
    }

    private async Task OpenSafelyAsync(string path, string? selecting, bool deepFallback)
    {
        try { await lib.OpenAsync(path, selecting, deepFallback); }
        catch (Exception e) { lib.Flash($"Couldn't open that folder: {e.Message}", 5); }
    }

    private void ShowExport() => ExportDialog.Run(this, lib, settings);

    private void DeleteSelection()
    {
        var photos = lib.PhotosForDeletion();
        if (photos.Count > 0) DeleteFlow.ConfirmAndDelete(this, lib, photos);
    }

    private void DeleteRejected()
    {
        var photos = lib.RejectedPhotos();
        if (photos.Count > 0)
            DeleteFlow.ConfirmAndDelete(this, lib, photos, "These are the photos you marked as rejected (X or Delete), including any the filter hides.");
    }

    private void ToggleSidebar()
    {
        settings.SidebarVisible = !settings.SidebarVisible;
        UpdateChrome();
    }

    private void ToggleInspector()
    {
        settings.InspectorVisible = !settings.InspectorVisible;
        UpdateChrome();
    }

    private void BumpThumbs(double delta) =>
        thumbSlider.Value = Math.Clamp(thumbSlider.Value + delta, thumbSlider.Minimum, thumbSlider.Maximum);

    private void ShowSortMenu()
    {
        var menu = new ContextMenu { PlacementTarget = sortButton, Placement = PlacementMode.Bottom };
        foreach (var key in Enum.GetValues<SortKey>())
        {
            var captured = key;
            var item = new MenuItem { Header = key.DisplayName(), IsCheckable = true, IsChecked = lib.Sort == key, StaysOpenOnClick = false };
            item.Click += (_, _) => lib.SetSort(captured);
            menu.Items.Add(item);
        }
        menu.IsOpen = true;
    }

    private void ShowMoreMenu()
    {
        var menu = new ContextMenu { PlacementTarget = moreButton, Placement = PlacementMode.Bottom };

        var sidecars = new MenuItem { Header = "Write labels & ratings to XMP sidecars", IsCheckable = true, IsChecked = settings.WriteSidecars };
        sidecars.Click += (_, _) => settings.WriteSidecars = sidecars.IsChecked;
        var subfolders = new MenuItem { Header = "Include subfolders when opening a folder", IsCheckable = true, IsChecked = settings.IncludeSubfolders };
        subfolders.Click += (_, _) => ToggleSubfolders();
        var cache = new MenuItem { Header = $"Clear thumbnail cache ({Format.Bytes(services.Pipeline.DiskCacheBytes)})" };
        cache.Click += (_, _) =>
        {
            services.Pipeline.ClearDiskCache();
            lib.Flash("Thumbnail cache cleared");
        };
        var shortcuts = new MenuItem { Header = "Keyboard shortcuts" };
        shortcuts.Click += (_, _) => ShowShortcuts();

        menu.Items.Add(sidecars);
        menu.Items.Add(subfolders);
        menu.Items.Add(new Separator());
        menu.Items.Add(cache);
        menu.Items.Add(shortcuts);
        var showTips = new MenuItem { Header = "Show tips again" };
        showTips.Click += (_, _) => tips.Handle(TipEvent.ShowAgain);
        menu.Items.Add(showTips);
        menu.IsOpen = true;
    }

    /// <summary>Passes what changed since the last update to the first-run tips: more labels, or the "only labeled"
    /// filter turned on.</summary>
    private void NoteTipEvents()
    {
        if (lib.LabeledCount > lastLabeledCount) tips.Handle(TipEvent.Labeled(lib.LabeledCount));
        if (lib.Filter.OnlyLabeled && !lastOnlyLabeled) tips.Handle(TipEvent.ShowedLabeledOnly);
        lastLabeledCount = lib.LabeledCount;
        lastOnlyLabeled = lib.Filter.OnlyLabeled;
    }

    /// <summary>Turns "include subfolders" on or off and re-reads the open folder at once, so the grid changes right
    /// away instead of on the next open.</summary>
    private void ToggleSubfolders()
    {
        settings.IncludeSubfolders = !settings.IncludeSubfolders;
        UpdateChrome();
        if (!lib.HasFolder) return;
        _ = lib.ReloadAsync();
        lib.Flash(settings.IncludeSubfolders ? "Showing photos in subfolders too" : "Showing only this folder’s photos");
    }

    private void ShowShortcuts() => new ShortcutsDialog(this).ShowDialog();

    private void Reveal()
    {
        var paths = lib.TargetIds.Select(i => lib.Photos[i].Path).ToList();
        if (paths.Count > 0) Shell.Reveal(paths);
    }

    // MARK: Drag & drop onto the window (open a folder)

    private void OnDragOver(object sender, DragEventArgs e)
    {
        // Our own photos being dragged out must not look like "open this": only the sidebar accepts those.
        bool foreign = lib.DragIds.Count == 0 && e.Data.GetDataPresent(DataFormats.FileDrop);
        e.Effects = foreign ? DragDropEffects.Link : DragDropEffects.None;
        dropOverlay.Visibility = foreign ? Visibility.Visible : Visibility.Collapsed;
        e.Handled = true;
    }

    private void OnDrop(object sender, DragEventArgs e)
    {
        dropOverlay.Visibility = Visibility.Collapsed;
        if (lib.DragIds.Count > 0 || e.Data.GetData(DataFormats.FileDrop) is not string[] paths || paths.Length == 0) return;
        OpenPath(paths[0]);
        e.Handled = true;
    }

    // MARK: Keyboard

    private static int? Digit(Key key) => key switch
    {
        >= Key.D0 and <= Key.D9 => key - Key.D0,
        >= Key.NumPad0 and <= Key.NumPad9 => key - Key.NumPad0,
        _ => null,
    };

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.None or Key.ImeProcessed or Key.DeadCharProcessed) return;
        if (Keyboard.FocusedElement is TextBox or PasswordBox or RichTextBox) return;
        if (OwnedWindows.Count > 0) return;                         // a dialog is open

        var mods = Keyboard.Modifiers;
        bool ctrl = mods.HasFlag(ModifierKeys.Control), alt = mods.HasFlag(ModifierKeys.Alt), shift = mods.HasFlag(ModifierKeys.Shift);
        bool repeat = e.IsRepeat;

        if (ctrl && !alt)
        {
            if (Command(key, shift)) e.Handled = true;
            return;
        }
        if (ctrl) return;

        if (key is Key.OemQuestion or Key.F1)
        {
            if (!repeat) ShowShortcuts();
            e.Handled = true;
            return;
        }
        if (!lib.HasPhotos) return;

        bool loupeMode = lib.ViewMode == ViewMode.Loupe;
        bool handled = true;

        // ── numbers: labels, ratings, filters ────────────────────────────
        if (Digit(key) is { } digit)
        {
            if (repeat) { e.Handled = true; return; }
            if (alt)
            {
                if (digit <= 5) lib.SetRating(digit); else handled = false;
            }
            else if (shift)
            {
                if (digit == 0) lib.ClearFilters();
                else if (digit <= 8) lib.ToggleColorFilter((ColorLabel)digit);
                else handled = false;
            }
            else
            {
                if (digit == 0) lib.SetLabel(null, toggle: false);
                else if (digit <= 8) lib.SetLabel((ColorLabel)digit);
                else handled = false;
            }
            e.Handled = handled;
            return;
        }
        if (alt) return;

        // ── navigation ───────────────────────────────────────────────────
        switch (key)
        {
            case Key.Left: lib.MoveCursor(-1, shift); break;
            case Key.Right: lib.MoveCursor(1, shift); break;
            case Key.Up: if (loupeMode) lib.MoveCursor(-1); else lib.MoveRow(-1, shift); break;
            case Key.Down: if (loupeMode) lib.MoveCursor(1); else lib.MoveRow(1, shift); break;
            case Key.Home: lib.Jump(toFirst: true, extend: shift); break;
            case Key.End: lib.Jump(toFirst: false, extend: shift); break;
            case Key.PageUp: lib.MoveRow(-3, shift); break;
            case Key.PageDown: lib.MoveRow(3, shift); break;
            case Key.Space: if (!repeat) lib.ToggleLoupe(); break;
            case Key.Escape:
                if (lib.Zoomed) lib.Zoomed = false;
                else if (loupeMode) lib.ShowGrid();
                else lib.DeselectAll();
                break;
            case Key.Back:
            case Key.Delete: if (!repeat) lib.ToggleReject(); break;
            default: handled = Letter(key, shift, repeat); break;
        }
        e.Handled = handled;
    }

    /// <summary>Ctrl shortcuts (they also work with no folder open where it makes sense).</summary>
    private bool Command(Key key, bool shift)
    {
        switch (key)
        {
            case Key.O: ChooseFolder(); return true;
            case Key.B: if (lib.HasFolder) ToggleSidebar(); return true;
            case Key.R: if (lib.HasFolder) _ = lib.ReloadAsync(); return true;
            case Key.S when shift: if (lib.HasFolder) ToggleSubfolders(); return true;
            case Key.E: if (lib.VisibleCount > 0) ShowExport(); return true;
            case Key.A: if (lib.HasPhotos) { if (shift) lib.DeselectAll(); else lib.SelectAll(); } return true;
            case Key.Z: if (shift) lib.Redo(); else lib.Undo(); return true;
            case Key.Y: lib.Redo(); return true;
            case Key.Delete when shift: DeleteRejected(); return true;
            case Key.Delete: DeleteSelection(); return true;
            default: return false;
        }
    }

    private bool Letter(Key key, bool shift, bool repeat)
    {
        // Plain letter keys never repeat (a held key must not label or reject a whole run of photos).
        switch (key)
        {
            case Key.OemOpenBrackets: BumpThumbs(-30); return true;
            case Key.Oem6: BumpThumbs(30); return true;
            case Key.OemPlus or Key.Add: BumpThumbs(30); return true;
        }
        if (repeat) return key is Key.X or Key.Oem3 or Key.K or Key.F or Key.U or Key.A or Key.E or Key.G or Key.Z or Key.I or Key.R or Key.OemMinus or Key.Subtract;

        switch (key)
        {
            case Key.X or Key.Oem3 when shift && lib.ViewMode == ViewMode.Loupe && lib.CurrentBurst.Count > 0:
                if (lib.CursorId is { } here) lib.RejectBurst(here);
                return true;
            case Key.X or Key.Oem3: lib.ToggleReject(); return true;       // ` beside 1 on US keyboards
            case Key.K when lib.ViewMode == ViewMode.Loupe:                      // only where the burst is in view
                if (lib.CursorId is { } kept) lib.KeepFromBurst(kept);
                return true;
            case Key.F: lib.ToggleLabeledOnly(); return true;
            case Key.U: lib.ToggleUnlabeledOnly(); return true;
            case Key.A: lib.ToggleAdvance(); return true;
            case Key.E: lib.ToggleLoupe(); return true;
            case Key.G: lib.ShowGrid(); return true;
            case Key.Z: lib.ToggleZoom(); return true;
            case Key.I: ToggleInspector(); return true;
            case Key.R: Reveal(); return true;
            case Key.OemMinus or Key.Subtract: lib.SetLabel(null, toggle: false); return true;
            default: return false;
        }
    }
}
