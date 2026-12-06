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

    /// <param name="open">Opens a folder: (path, deepFallback).</param>
    public SidebarView(Library lib, Action<string, bool> open)
    {
        this.lib = lib;
        this.open = open;
        Background = Theme.Bar;
        BorderBrush = Theme.Hairline;
        BorderThickness = new Thickness(0, 0, 1, 0);
        Width = 230;

        tree.Background = Brushes.Transparent;
        tree.BorderThickness = new Thickness(0);
        tree.Padding = new Thickness(6, 8, 6, 8);
        tree.Focusable = false;
        ScrollViewer.SetHorizontalScrollBarVisibility(tree, ScrollBarVisibility.Disabled);
        Child = tree;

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

    private static TreeViewItem Section(string title) => new()
    {
        IsExpanded = true,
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

        var item = new TreeViewItem { Header = row, Focusable = false };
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
        row.DragEnter += (_, e) => DragState(row, icon, e);
        row.DragOver += (_, e) => DragState(row, icon, e);
        row.DragLeave += (_, _) => Highlight(row, icon, false);
        row.Drop += (_, e) =>
        {
            Highlight(row, icon, false);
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
                item.Items.Add(MakeItem(new Node(path, System.IO.Path.GetFileName(path), "", IsVolume: false)));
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
            item.Items.Clear();
            item.Items.Add(Placeholder);
            LoadChildren(item);
            item.IsExpanded = true;
        }
        catch (Exception e)
        {
            lib.Flash($"Couldn't create the folder: {e.Message}", 4);
        }
    }

    // MARK: Showing the open folder

    /// <summary>Expands the tree down to the open folder and marks it. Only the folders on the way are read.</summary>
    public void Reveal()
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
        item.BringIntoView();
    }

    private static void SetCurrent(TreeViewItem item, bool on)
    {
        if (item.Header is Border row) row.Background = on ? Theme.AccentSoft : Brushes.Transparent;
    }
}
