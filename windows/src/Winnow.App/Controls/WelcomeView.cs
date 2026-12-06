using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Winnow.App.Services;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>What you see before a folder is open: Open Folder, any camera cards plugged in, and recent folders.</summary>
public sealed class WelcomeView : Border
{
    private readonly AppSettings settings;
    private readonly Action openFolderDialog;
    private readonly Action<string, bool> open;
    private readonly StackPanel lists = new() { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 0) };

    public WelcomeView(AppSettings settings, Action openFolderDialog, Action<string, bool> open)
    {
        this.settings = settings;
        this.openFolderDialog = openFolderDialog;
        this.open = open;
        Background = Theme.Window;

        var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };

        stack.Children.Add(new TextBlock
        {
            Text = "", FontFamily = Chip.IconFont, FontSize = 46, HorizontalAlignment = HorizontalAlignment.Center,
            Foreground = new LinearGradientBrush(new GradientStopCollection
            {
                new(Theme.LabelBrush(ColorLabel.Red).Color, 0), new(Theme.LabelBrush(ColorLabel.Yellow).Color, 0.35),
                new(Theme.LabelBrush(ColorLabel.Green).Color, 0.65), new(Theme.LabelBrush(ColorLabel.Blue).Color, 1),
            }, 0),
        });
        stack.Children.Add(new TextBlock
        {
            Text = "Winnow", FontSize = 30, FontWeight = FontWeights.SemiBold, Foreground = Theme.Primary,
            HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 0),
        });
        stack.Children.Add(new TextBlock
        {
            Text = "Cull RAW photos at the speed of your eyes.", FontSize = 16, Foreground = Theme.Secondary,
            HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 22),
        });

        var openButton = new Chip(8) { Padding = new Thickness(26, 9, 26, 9), HorizontalAlignment = HorizontalAlignment.Center };
        openButton.ActiveFill = Theme.Accent;
        openButton.Active = true;
        openButton.Glyph("", 15);
        openButton.Label("Open Folder…", 14, FontWeights.SemiBold, 8);
        openButton.ToolTip = "Open a folder or memory card (Ctrl+O)";
        openButton.Click += () => openFolderDialog();
        stack.Children.Add(openButton);

        stack.Children.Add(new TextBlock
        {
            Text = "…or drop a folder or memory card anywhere in this window", FontSize = 12.5, Foreground = Theme.Tertiary,
            HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 14, 0, 18),
        });
        stack.Children.Add(lists);

        var legend = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 28, 0, 8) };
        foreach (var label in ColorLabels.All)
        {
            legend.Children.Add(new Border
            {
                Width = 22, Height = 22, CornerRadius = new CornerRadius(11), Margin = new Thickness(3, 0, 3, 0),
                Background = Theme.LabelBrush(label),
                Child = new TextBlock
                {
                    Text = ((int)label).ToString(), FontSize = 11, FontWeight = FontWeights.Bold,
                    Foreground = Theme.LabelTextBrush(label), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                },
            });
        }
        stack.Children.Add(legend);
        stack.Children.Add(new TextBlock
        {
            Text = "Press 1–8 to color-label · F shows only labeled · drag them out to a folder", FontSize = 12, Foreground = Theme.Tertiary,
            HorizontalAlignment = HorizontalAlignment.Center,
        });

        Child = stack;
        IsVisibleChanged += (_, _) => { if (IsVisible) Reload(); };
        Reload();
    }

    /// <summary>Re-reads the cards and recents (call when the window comes back to the front).</summary>
    public void Reload()
    {
        lists.Children.Clear();

        var cards = FolderBrowser.Volumes()
            .Select(v => (Volume: v, HasDcim: SafeExists(Path.Combine(v.Path, "DCIM"))))
            .Where(x => x.HasDcim || x.Volume.Removable)
            .ToList();
        if (cards.Count > 0)
        {
            var section = Section("CARDS & DRIVES");
            foreach (var (v, hasDcim) in cards)
            {
                var target = hasDcim ? Path.Combine(v.Path, "DCIM") : v.Path;
                section.Children.Add(Tile(hasDcim ? "" : "", v.Name, hasDcim ? "Camera card" : null, () => open(target, true)));
            }
            lists.Children.Add(section);
        }

        var recents = settings.Recents.Take(6).ToList();
        if (recents.Count > 0)
        {
            var section = Section("RECENT");
            foreach (var path in recents)
            {
                var name = Path.GetFileName(path.TrimEnd('\\', '/'));
                if (name.Length == 0) name = path;
                var parent = Path.GetFileName((Path.GetDirectoryName(path.TrimEnd('\\', '/')) ?? "").TrimEnd('\\', '/'));
                var captured = path;
                section.Children.Add(Tile("", name, parent.Length > 0 ? parent : null, () => open(captured, FolderBrowser.IsVolumeRoot(captured))));
            }
            lists.Children.Add(section);
        }
    }

    private static bool SafeExists(string path)
    {
        try { return Directory.Exists(path); } catch { return false; }
    }

    private static StackPanel Section(string title)
    {
        var panel = new StackPanel { Width = 240, Margin = new Thickness(18, 0, 18, 0) };
        panel.Children.Add(new TextBlock
        {
            Text = title, FontSize = 10, FontWeight = FontWeights.Bold, Foreground = Theme.Tertiary, Margin = new Thickness(2, 0, 0, 6),
        });
        return panel;
    }

    private static UIElement Tile(string glyph, string title, string? subtitle, Action click)
    {
        var text = new StackPanel();
        text.Children.Add(new TextBlock { Text = title, FontSize = 13, Foreground = Theme.Primary, TextTrimming = TextTrimming.CharacterEllipsis });
        if (subtitle is not null)
            text.Children.Add(new TextBlock { Text = subtitle, FontSize = 11, Foreground = Theme.Secondary, TextTrimming = TextTrimming.CharacterEllipsis });

        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var icon = new TextBlock
        {
            Text = glyph, FontFamily = Chip.IconFont, FontSize = 15, Foreground = Theme.Secondary, VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(text, 1);
        row.Children.Add(icon);
        row.Children.Add(text);

        var tile = new Border
        {
            Background = Theme.Tile, CornerRadius = new CornerRadius(8), Padding = new Thickness(10, 7, 10, 7),
            Margin = new Thickness(0, 0, 0, 5), Cursor = Cursors.Hand, Child = row, ToolTip = title,
        };
        tile.MouseEnter += (_, _) => tile.Background = Theme.TileHover;
        tile.MouseLeave += (_, _) => tile.Background = Theme.Tile;
        tile.MouseLeftButtonUp += (_, e) => { click(); e.Handled = true; };
        return tile;
    }
}
