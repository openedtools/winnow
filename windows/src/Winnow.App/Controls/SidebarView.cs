using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Winnow.App.Dialogs;
using Winnow.App.Services;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>A small Explorer-style folder tree. Click a folder to cull it; drag photos from the grid onto a
/// folder to copy them there (always a copy — originals never move).
///
/// A folder is only read when it is expanded (or is on the path to the open folder), so a sleeping USB drive
/// isn't woken just by showing the sidebar.</summary>
public sealed class SidebarView : Border
{
    private readonly Library lib;
    private readonly Action<string, bool> open;
    private readonly TreeView tree = new();
    private readonly TreeViewItem favoritesRoot, devicesRoot;
    private readonly Dictionary<TreeViewItem, Node> nodes = new();
    private TreeViewItem? current;
    private string deviceSignature = "";

    private sealed record Node(string Path, string Title, string Glyph, bool IsVolume);

    private static readonly object Placeholder = new();

    /// <summary>Segoe Fluent Icons "folder" (U+E8B7). One constant so rows added by a refresh look like rows read on expand.</summary>
    private const string FolderGlyph = "";

    /// <summary>Nested items need their own virtualizing panel, or each expanded folder realizes all its children.</summary>
    private static readonly ItemsPanelTemplate VirtualPanel = MakeVirtualPanel();

    private static ItemsPanelTemplate MakeVirtualPanel()
    {
        var template = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(VirtualizingStackPanel)));
        template.Seal();
        return template;
    }

    /// <param name="open">Opens a folder: (path, deepFallback).</param>
    /// <param name="width">Starting width; the user can drag the right edge to change it.</param>
    /// <param name="widthChanged">Called with the new width when a drag ends (to remember it).</param>
    public SidebarView(Library lib, Action<string, bool> open, double width, Action<double> widthChanged)
    {
        this.lib = lib;
        this.open = open;
        Background = Theme.Bar;
        BorderBrush = Theme.Hairline;
        BorderThickness = new Thickness(0, 0, 1, 0);
        Width = width;

        tree.Background = Brushes.Transparent;
        tree.BorderThickness = new Thickness(0);
        tree.Padding = new Thickness(6, 8, 6, 8);
        tree.Focusable = false;
        ScrollViewer.SetHorizontalScrollBarVisibility(tree, ScrollBarVisibility.Disabled);
        // Only realize the rows on screen. Revealing a folder expands every ancestor, and a parent with thousands of
        // subfolders (e.g. %TEMP%) otherwise built thousands of rows plus their UI Automation peers, and the window hung.
        ScrollViewer.SetCanContentScroll(tree, true);
        VirtualizingPanel.SetIsVirtualizing(tree, true);
        VirtualizingPanel.SetVirtualizationMode(tree, VirtualizationMode.Standard);
        VirtualizingPanel.SetScrollUnit(tree, ScrollUnit.Pixel);
        tree.ItemsPanel = VirtualPanel;
        tree.AllowDrop = true;
        tree.PreviewDragOver += (_, e) => AutoScroll(e);
        springTimer.Tick += (_, _) => SpringOpen();
        Child = BuildLayout(widthChanged);

        favoritesRoot = Section("FAVORITES");
        devicesRoot = Section("DEVICES");
        tree.Items.Add(favoritesRoot);
        tree.Items.Add(devicesRoot);

        foreach (var place in FolderBrowser.Favorites())
            favoritesRoot.Items.Add(MakeItem(new Node(place.Path, place.Title, place.Glyph, IsVolume: false)));
        RefreshDevices();

        lib.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(Library.FolderPath)) Reveal();
        };
    }

    /// <summary>The tree plus a thin grip on the right edge. Drag it to resize (long folder names get cut off at the
    /// default width); double-click it to go back to the default.</summary>
    private Grid BuildLayout(Action<double> widthChanged)
    {
        // An 8 DIP target, so a slightly-off grab doesn't land on the tree's overlay scroll bar next to it; only a
        // thin line at the sidebar's edge lights up while hovering or dragging.
        var line = new Border { Width = 2, HorizontalAlignment = HorizontalAlignment.Right, Background = Brushes.Transparent };
        var grip = new Border { Background = Brushes.Transparent, Cursor = Cursors.SizeWE, ToolTip = "Drag to resize · double-click to reset", Child = line };
        grip.MouseEnter += (_, _) => line.Background = Theme.Accent;
        grip.MouseLeave += (_, _) => { if (!grip.IsMouseCaptured) line.Background = Brushes.Transparent; };
        grip.MouseLeftButtonDown += (_, e) =>
        {
            e.Handled = true;
            if (e.ClickCount == 2)
            {
                Width = AppSettings.DefaultSidebarWidth;
                widthChanged(Width);
                return;
            }
            grip.CaptureMouse();
        };
        grip.MouseMove += (_, e) =>
        {
            // The sidebar's left edge never moves, so the pointer's x inside it is the width it should have.
            if (grip.IsMouseCaptured) Width = Math.Clamp(e.GetPosition(this).X, AppSettings.MinSidebarWidth, AppSettings.MaxSidebarWidth);
        };
        grip.MouseLeftButtonUp += (_, e) =>
        {
            if (!grip.IsMouseCaptured) return;
            grip.ReleaseMouseCapture();
            line.Background = grip.IsMouseOver ? Theme.Accent : Brushes.Transparent;
            widthChanged(Width);
            e.Handled = true;
        };

        var layout = new Grid();
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        Grid.SetColumn(grip, 1);
        layout.Children.Add(tree);
        layout.Children.Add(grip);
        return layout;
    }

    private static TreeViewItem Section(string title) => new()
    {
        IsExpanded = true,
        ItemsPanel = VirtualPanel,
        Focusable = false,
        Header = new TextBlock
        {
            Text = title, FontSize = 10, FontWeight = FontWeights.Bold, Foreground = Theme.Tertiary,
            Margin = new Thickness(2, 8, 0, 4),
        },
    };

    // MARK: Devices

    /// <summary>Re-reads the mounted drives (a card may have been inserted). Cheap; call when the window is activated.</summary>
    public void RefreshDevices()
    {
        var volumes = FolderBrowser.Volumes();
        var signature = string.Join("|", volumes.Select(v => v.Path + v.Name));
        if (signature == deviceSignature) return;
        deviceSignature = signature;

        foreach (var old in devicesRoot.Items.OfType<TreeViewItem>()) nodes.Remove(old);
        devicesRoot.Items.Clear();
        foreach (var v in volumes)
            devicesRoot.Items.Add(MakeItem(new Node(v.Path, v.Name, v.Removable ? "" : "", IsVolume: true)));
        if (lib.FolderPath is not null) Reveal();
    }

    // MARK: Folders changed outside Winnow

    private static readonly TimeSpan RefreshThrottle = TimeSpan.FromSeconds(2);
    private bool refreshingFolders, refreshQueued;
    private DateTime lastFolderRefresh = DateTime.MinValue;

    /// <summary>Picks up folders created, renamed or deleted outside Winnow (in Explorer, by another app). Only folders the
    /// tree has already read are looked at again — never one the user hasn't opened — and the reading happens off the UI
    /// thread. Cheap and throttled; call when the window is activated. A call that arrives too soon is not dropped: it
    /// runs once the throttle has passed, so switching away and straight back still shows what changed meanwhile.</summary>
    public async void RefreshFolders()
    {
        var wait = lastFolderRefresh + RefreshThrottle - DateTime.UtcNow;
        if (refreshingFolders || wait > TimeSpan.Zero)
        {
            QueueRefresh(refreshingFolders && wait <= TimeSpan.Zero ? RefreshThrottle : wait);
            return;
        }

        var targets = new List<(TreeViewItem Item, string Path)>();
        CollectLoaded(favoritesRoot, targets);
        CollectLoaded(devicesRoot, targets);
        if (targets.Count == 0) return;

        refreshingFolders = true;
        try
        {
            var paths = targets.Select(t => t.Path).ToList();
            // A null entry means "couldn't tell" (folder gone, drive asleep or unplugged): leave that part of the tree alone.
            var listings = await Task.Run(() => paths.Select(p => Directory.Exists(p) ? FolderBrowser.Subfolders(p) : null).ToList());

            for (int i = 0; i < targets.Count; i++)
            {
                if (listings[i] is { } desired) SyncChildren(targets[i].Item, desired);
            }
            // The open folder's row was removed (it was deleted or renamed outside Winnow): find it again, or clear the mark.
            if (current is not null && !nodes.ContainsKey(current)) Reveal(scroll: false);
        }
        catch
        {
            // a refresh is a nicety; never worth surfacing
        }
        finally
        {
            refreshingFolders = false;
            lastFolderRefresh = DateTime.UtcNow;
        }
    }

    /// <summary>Runs <see cref="RefreshFolders"/> again after <paramref name="delay"/>. Only one retry waits at a time.</summary>
    private async void QueueRefresh(TimeSpan delay)
    {
        if (refreshQueued) return;
        refreshQueued = true;
        try { await Task.Delay(delay + TimeSpan.FromMilliseconds(50)); }
        finally { refreshQueued = false; }
        RefreshFolders();
    }

    /// <summary>Every row (under <paramref name="parent"/>) whose subfolders have already been read, parents before children.</summary>
    private void CollectLoaded(TreeViewItem parent, List<(TreeViewItem, string)> into)
    {
        foreach (var child in parent.Items.OfType<TreeViewItem>())
        {
            if (!nodes.TryGetValue(child, out var node) || !ChildrenRead(child)) continue;
            into.Add((child, node.Path));
            CollectLoaded(child, into);
        }
    }

    private static bool ChildrenRead(TreeViewItem item) => !(item.Items.Count == 1 && ReferenceEquals(item.Items[0], Placeholder));

    /// <summary>Makes <paramref name="item"/>'s rows match <paramref name="desired"/> (already sorted), keeping the rows that
    /// are still there so their expansion, and the open folder's highlight, survive.</summary>
    private void SyncChildren(TreeViewItem item, List<string> desired)
    {
        if (!nodes.ContainsKey(item) || !ChildrenRead(item)) return;       // dropped or rebuilt while we were reading

        var keep = new HashSet<string>(desired, StringComparer.OrdinalIgnoreCase);
        foreach (var child in item.Items.OfType<TreeViewItem>().ToList())
        {
            if (nodes.TryGetValue(child, out var node) && keep.Contains(node.Path)) continue;
            Forget(child);
            nodes.Remove(child);
            item.Items.Remove(child);
        }

        for (int i = 0; i < desired.Count; i++)
        {
            if (i < item.Items.Count && item.Items[i] is TreeViewItem existing
                && nodes.TryGetValue(existing, out var here)
                && string.Equals(here.Path, desired[i], StringComparison.OrdinalIgnoreCase)) continue;
            item.Items.Insert(i, MakeItem(new Node(desired[i], System.IO.Path.GetFileName(desired[i]), FolderGlyph, IsVolume: false)));
        }
    }

    // MARK: Items

    private TreeViewItem MakeItem(Node node)
    {
        var name = new TextBlock
        {
            Text = node.Title, FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis, Foreground = Theme.Primary,
        };
        var icon = new TextBlock
        {
            Text = node.Glyph, FontFamily = Chip.IconFont, FontSize = 14, Width = 20,
            Foreground = Theme.Secondary, VerticalAlignment = VerticalAlignment.Center,
        };
        var row = new Border
        {
            Background = Brushes.Transparent, CornerRadius = new CornerRadius(6),
            Padding = new Thickness(5, 3, 8, 3), AllowDrop = true, ToolTip = node.Path,
            Child = new StackPanel { Orientation = Orientation.Horizontal, Children = { icon, name } },
        };

        var item = new TreeViewItem { Header = row, Focusable = false, ItemsPanel = VirtualPanel };
        nodes[item] = node;
        item.Items.Add(Placeholder);                                    // gives the expander arrow; replaced on first expand

        item.Expanded += (_, e) =>
        {
            if (!ReferenceEquals(e.OriginalSource, item)) return;
            LoadChildren(item);
            e.Handled = true;
        };

        row.MouseLeftButtonUp += (_, e) =>
        {
            open(node.Path, node.IsVolume || FolderBrowser.IsVolumeRoot(node.Path));
            e.Handled = true;
        };
        row.MouseRightButtonUp += (_, e) =>
        {
            row.ContextMenu = BuildMenu(item, node);
            row.ContextMenu.IsOpen = true;
            e.Handled = true;
        };

        // A drag that started in Winnow's own grid (and nothing else) means "copy these photos here".
        row.DragEnter += (_, e) => { DragState(row, icon, e); ArmSpring(item); };
        row.DragOver += (_, e) => DragState(row, icon, e);
        row.DragLeave += (_, e) =>
        {
            // Leave also bubbles up when the pointer only crosses from the icon to the name inside this row.
            var p = e.GetPosition(row);
            if (p.X >= 0 && p.Y >= 0 && p.X < row.ActualWidth && p.Y < row.ActualHeight) return;
            Highlight(row, icon, false);
            DisarmSpring(item);
        };
        row.Drop += (_, e) =>
        {
            Highlight(row, icon, false);
            DisarmSpring(item);
            if (lib.DragIds.Count == 0) return;
            var ids = lib.DragIds.ToList();
            e.Handled = true;
            _ = lib.CopyPhotos(ids, node.Path);
        };

        return item;
    }

    private void DragState(Border row, TextBlock icon, DragEventArgs e)
    {
        bool ours = lib.DragIds.Count > 0;
        e.Effects = ours ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
        Highlight(row, icon, ours);
    }

    // MARK: Spring-loaded folders while dragging

    /// <summary>How long a drag has to rest on a closed folder before it opens, like Finder's spring-loaded folders.</summary>
    private static readonly TimeSpan SpringDelay = TimeSpan.FromMilliseconds(700);
    private readonly System.Windows.Threading.DispatcherTimer springTimer = new() { Interval = SpringDelay };
    private TreeViewItem? springItem;

    private void ArmSpring(TreeViewItem item)
    {
        if (ReferenceEquals(springItem, item)) return;          // still resting on the same folder: keep counting
        springTimer.Stop();
        springItem = null;
        if (lib.DragIds.Count == 0 || item.IsExpanded || item.Items.Count == 0) return;
        springItem = item;
        springTimer.Start();
    }

    private void DisarmSpring(TreeViewItem item)
    {
        if (!ReferenceEquals(springItem, item)) return;
        springTimer.Stop();
        springItem = null;
    }

    private void SpringOpen()
    {
        springTimer.Stop();
        if (springItem is { } item && lib.DragIds.Count > 0) item.IsExpanded = true;
        springItem = null;
    }

    /// <summary>While dragging, resting near the tree's top or bottom edge scrolls it, so a folder that is off screen
    /// (or just opened below the fold) can still be reached. OLE repeats DragOver while the pointer rests.</summary>
    private void AutoScroll(DragEventArgs e)
    {
        if (lib.DragIds.Count == 0 || FindScrollViewer(tree) is not { } scroller) return;
        const double edge = 28, step = 14;
        double y = e.GetPosition(tree).Y;
        if (y < edge) scroller.ScrollToVerticalOffset(scroller.VerticalOffset - step);
        else if (y > tree.ActualHeight - edge) scroller.ScrollToVerticalOffset(scroller.VerticalOffset + step);
    }

    private static ScrollViewer? FindScrollViewer(DependencyObject root)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is ScrollViewer sv) return sv;
            if (FindScrollViewer(child) is { } found) return found;
        }
        return null;
    }

    private void Highlight(Border row, TextBlock icon, bool on)
    {
        row.Background = on ? DragFill : ReferenceEquals(current?.Header, row) ? Theme.AccentSoft : Brushes.Transparent;
        icon.Foreground = on ? Theme.Accent : Theme.Secondary;
    }

    private static readonly Brush DragFill = MakeDragFill();

    private static Brush MakeDragFill()
    {
        var brush = new SolidColorBrush(Color.FromArgb(120, 10, 132, 255));
        brush.Freeze();
        return brush;
    }

    private void LoadChildren(TreeViewItem item)
    {
        if (!nodes.TryGetValue(item, out var node)) return;
        if (item.Items.Count == 1 && ReferenceEquals(item.Items[0], Placeholder))
        {
            item.Items.Clear();
            foreach (var path in FolderBrowser.Subfolders(node.Path))
                item.Items.Add(MakeItem(new Node(path, System.IO.Path.GetFileName(path), FolderGlyph, IsVolume: false)));
        }
    }

    /// <summary>Drops the lookup entries for every row below <paramref name="item"/> before those rows are thrown away.</summary>
    private void Forget(TreeViewItem item)
    {
        foreach (var child in item.Items.OfType<TreeViewItem>())
        {
            Forget(child);
            nodes.Remove(child);
        }
    }

    private ContextMenu BuildMenu(TreeViewItem item, Node node)
    {
        var menu = new ContextMenu();
        var create = new MenuItem { Header = "New Folder…" };
        create.Click += (_, _) => NewFolder(item, node);
        var reveal = new MenuItem { Header = "Show in Explorer" };
        reveal.Click += (_, _) => Shell.OpenFolder(node.Path);
        menu.Items.Add(create);
        menu.Items.Add(reveal);
        return menu;
    }

    private void NewFolder(TreeViewItem item, Node node)
    {
        var name = PromptDialog.Ask(Window.GetWindow(this), $"New folder in “{node.Title}”",
            "Name the folder — for example the shoot or the selects.", "Folder name", "Create");
        if (string.IsNullOrWhiteSpace(name)) return;
        try
        {
            FolderBrowser.CreateFolder(name, node.Path);
            Forget(item);
            item.Items.Clear();
            item.Items.Add(Placeholder);
            LoadChildren(item);
            item.IsExpanded = true;
            // Rebuilding the rows discarded the open folder's row if it lived under here; mark it again.
            Reveal();
        }
        catch (Exception e)
        {
            lib.Flash($"Couldn't create the folder: {e.Message}", 4);
        }
    }

    // MARK: Showing the open folder

    /// <summary>Expands the tree down to the open folder and marks it. Only the folders on the way are read.
    /// <paramref name="scroll"/> false re-marks it without moving the tree under the user's pointer.</summary>
    public void Reveal(bool scroll = true)
    {
        if (current is not null) SetCurrent(current, false);
        current = null;
        if (lib.FolderPath is not { } path) return;

        var roots = favoritesRoot.Items.OfType<TreeViewItem>().Concat(devicesRoot.Items.OfType<TreeViewItem>())
            .Where(i => nodes.TryGetValue(i, out var n) && FolderBrowser.IsInside(n.Path, path))
            .OrderByDescending(i => nodes[i].Path.Length)
            .ToList();
        if (roots.Count == 0) return;

        var item = roots[0];
        string full;
        try { full = System.IO.Path.GetFullPath(path).TrimEnd('\\', '/'); } catch { return; }

        while (true)
        {
            var node = nodes[item];
            var here = System.IO.Path.GetFullPath(node.Path).TrimEnd('\\', '/');
            if (string.Equals(here, full, StringComparison.OrdinalIgnoreCase)) break;

            LoadChildren(item);
            item.IsExpanded = true;
            var next = item.Items.OfType<TreeViewItem>().FirstOrDefault(child =>
            {
                var childPath = System.IO.Path.GetFullPath(nodes[child].Path).TrimEnd('\\', '/');
                return string.Equals(childPath, full, StringComparison.OrdinalIgnoreCase)
                    || FolderBrowser.IsInside(childPath, full);
            });
            if (next is null) break;
            item = next;
        }

        current = item;
        SetCurrent(item, true);
        if (!scroll) return;
        var target = item;
        Dispatcher.BeginInvoke(() => ScrollTo(target), System.Windows.Threading.DispatcherPriority.Loaded);
    }

    /// <summary>With virtualization the open folder's row may not exist yet, so plain BringIntoView does nothing.
    /// Walk down from the top, asking each level's panel to realize the next row on the path.</summary>
    private void ScrollTo(TreeViewItem target)
    {
        if (!ReferenceEquals(current, target)) return;          // another folder was opened meanwhile
        var path = new List<TreeViewItem>();
        for (DependencyObject? at = target; at is TreeViewItem t; at = ItemsControl.ItemsControlFromItemContainer(t))
            path.Insert(0, t);

        ItemsControl parent = tree;
        foreach (var step in path)
        {
            parent.ApplyTemplate();
            parent.UpdateLayout();
            int index = parent.Items.IndexOf(step);
            if (index < 0) return;
            if (FindPanel(parent) is { } panel) panel.BringIndexIntoViewPublic(index);
            parent = step;
        }
        target.BringIntoView();
    }

    private static VirtualizingStackPanel? FindPanel(DependencyObject root)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is VirtualizingStackPanel panel) return panel;
            if (child is not TreeViewItem && FindPanel(child) is { } found) return found;
        }
        return null;
    }

    private static void SetCurrent(TreeViewItem item, bool on)
    {
        if (item.Header is Border row) row.Background = on ? Theme.AccentSoft : Brushes.Transparent;
    }
}
