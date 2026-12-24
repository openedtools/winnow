using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Winnow.App.Services;
using Winnow.Core;
using Rectangle = System.Windows.Shapes.Rectangle;

namespace Winnow.App.Controls;

/// <summary>The strip under the toolbar: All / Labeled / Unlabeled, one chip per color with its count,
/// hide-rejected, and the auto-advance switch. When "Unlabeled" is showing it also offers to delete what's shown.</summary>
public sealed class FilterBar : Border
{
    private readonly Library lib;
    private readonly Coalescer refresh;

    private readonly Chip all = new(), labeled = new(), unlabeled = new(), hideRejected = new(), rejected = new(), advance = new(), delete = new();
    private readonly TextBlock allCount, labeledCount, unlabeledCount, rejectedCount, showing, typeLabel, starsLabel, deleteRejectedLabel;
    private readonly Chip typeChip = new(), starsChip = new(), deleteRejected = new();

    /// <summary>Delete every rejected photo in the folder (offered whenever there are any).</summary>
    public event Action? DeleteRejectedRequested;
    private readonly Dictionary<ColorLabel, (Chip Chip, TextBlock Count, System.Windows.Shapes.Ellipse Dot)> colors = new();

    /// <summary>Delete everything currently shown (offered only while the Unlabeled filter is on).</summary>
    public event Action? DeleteShownRequested;

    public FilterBar(Library lib)
    {
        this.lib = lib;
        Background = Theme.Bar;
        BorderBrush = Theme.Hairline;
        BorderThickness = new Thickness(0, 0, 0, 1);
        MinHeight = 38;
        Padding = new Thickness(14, 0, 14, 0);

        // Wraps to a second row in a narrow window, so the chips never slide under the buttons on the right.
        var left = new WrapPanel { Margin = new Thickness(0, 4, 12, 4), VerticalAlignment = VerticalAlignment.Center };
        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };

        (all, allCount) = Setup(all, "All");
        all.Click += lib.ClearFilters;
        (labeled, labeledCount) = Setup(labeled, "Labeled");
        labeled.Click += lib.ToggleLabeledOnly;
        (unlabeled, unlabeledCount) = Setup(unlabeled, "Unlabeled");
        unlabeled.Click += lib.ToggleUnlabeledOnly;
        unlabeled.ToolTip = "Everything you haven't labeled — the photos to review or clear off the card (U)";

        (rejected, rejectedCount) = Setup(rejected, "Rejected");
        rejected.Click += lib.ToggleRejectedOnly;
        rejected.ToolTip = "Only the photos you rejected, to look over before deleting them";

        left.Children.Add(all);
        left.Children.Add(labeled);
        left.Children.Add(unlabeled);
        left.Children.Add(rejected);
        left.Children.Add(Divider());

        foreach (var label in ColorLabels.All)
        {
            var chip = new Chip { Padding = new Thickness(7, 4, 7, 4), ActiveFill = Theme.LabelBrush(label, 72) };
            var dot = chip.Dot(Theme.LabelBrush(label), 11);
            var count = chip.Label("0", 11, FontWeights.Medium, leftGap: 5);
            chip.ToolTip = $"{label.DisplayName()} — press {(int)label} to label, Shift+{(int)label} to filter";
            var captured = label;
            chip.Click += () => lib.ToggleColorFilter(captured);
            colors[label] = (chip, count, dot);
            left.Children.Add(chip);
        }

        left.Children.Add(Divider());
        hideRejected.Glyph("", 14);
        hideRejected.Padding = new Thickness(8, 4, 8, 4);
        hideRejected.ToolTip = "Hide rejected photos";
        hideRejected.Click += lib.ToggleHideRejected;
        left.Children.Add(hideRejected);

        // File type: a menu of the types in this folder with their counts (ARW 120, JPG 14…), plus "All RAW".
        typeChip.Padding = new Thickness(9, 4, 8, 4);
        typeChip.Margin = new Thickness(4, 0, 0, 0);
        typeChip.ActiveFill = Theme.AccentSoft;
        typeChip.ActiveForeground = Theme.Accent;
        typeLabel = typeChip.Label("All Types", 12, FontWeights.SemiBold);
        typeChip.Row.Children.Add(new TextBlock { Text = "", FontFamily = Chip.IconFont, FontSize = 9, Margin = new Thickness(6, 1, 0, 0), VerticalAlignment = VerticalAlignment.Center });
        typeChip.ToolTip = "Show only one file type";
        typeChip.Click += ShowTypeMenu;
        left.Children.Add(typeChip);

        // Stars: at least this many.
        starsChip.Padding = new Thickness(9, 4, 8, 4);
        starsChip.Margin = new Thickness(4, 0, 0, 0);
        starsChip.ActiveFill = Theme.AccentSoft;
        starsChip.ActiveForeground = Theme.Accent;
        starsLabel = starsChip.Label(PhotoFilter.StarsTitle(0), 12, FontWeights.SemiBold);
        starsChip.Row.Children.Add(new TextBlock { Text = "", FontFamily = Chip.IconFont, FontSize = 9, Margin = new Thickness(6, 1, 0, 0), VerticalAlignment = VerticalAlignment.Center });
        starsChip.ToolTip = "Show only photos with at least this many stars";
        starsChip.Click += ShowStarsMenu;
        left.Children.Add(starsChip);

        showing = new TextBlock { FontSize = 11, Foreground = Theme.Secondary, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 10, 0) };
        right.Children.Add(showing);

        delete.ActiveFill = Theme.DangerSoft;
        delete.RestForeground = Theme.Danger;
        delete.ActiveForeground = Theme.Danger;
        delete.Active = true;
        delete.Glyph("", 12);
        delete.Label("Delete", 11, FontWeights.SemiBold, 6);
        delete.ToolTip = "Delete every photo shown here from disk (asks first)";
        delete.Click += () => DeleteShownRequested?.Invoke();
        delete.Margin = new Thickness(0, 0, 6, 0);
        right.Children.Add(delete);

        // Reject as you go (X or Delete), then clear every reject off the card here — shown or hidden by the filter.
        deleteRejected.ActiveFill = Theme.DangerSoft;
        deleteRejected.RestForeground = Theme.Danger;
        deleteRejected.ActiveForeground = Theme.Danger;
        deleteRejected.Active = true;
        deleteRejected.Glyph("", 12);
        deleteRejectedLabel = deleteRejected.Label("Delete Rejected", 11, FontWeights.SemiBold, 6);
        deleteRejected.ToolTip = "Delete every rejected photo in this folder from disk (asks first) · Ctrl+Shift+Delete";
        deleteRejected.Click += () => DeleteRejectedRequested?.Invoke();
        deleteRejected.Margin = new Thickness(0, 0, 6, 0);
        right.Children.Add(deleteRejected);

        advance.Glyph("", 12);
        advance.Label("Auto-advance", 11, FontWeights.Medium, 6);
        advance.ActiveFill = Theme.AccentSoft;
        advance.ActiveForeground = Theme.Accent;
        advance.Click += lib.ToggleAdvance;
        right.Children.Add(advance);

        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(right, 1);
        grid.Children.Add(left);
        grid.Children.Add(right);
        Child = grid;

        refresh = new Coalescer(Dispatcher, Update);
        lib.PropertyChanged += OnLibraryChanged;
        Update();
    }

    private void ShowTypeMenu()
    {
        var menu = new ContextMenu { PlacementTarget = typeChip, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        void Add(string header, string? type)
        {
            var item = new MenuItem { Header = header, IsCheckable = true, IsChecked = lib.Filter.FileType == type };
            item.Click += (_, _) => lib.SetFilter(lib.Filter with { FileType = type });
            menu.Items.Add(item);
        }
        Add($"All Types   ({lib.TotalCount})", null);
        int raws = lib.Photos.Count(p => p.IsRaw);
        if (raws > 0 && raws < lib.TotalCount) Add($"All RAW   ({raws})", PhotoFilter.AnyRaw);
        menu.Items.Add(new Separator());
        foreach (var (type, count) in lib.TypeCounts) Add($"{type}   ({count})", type);
        menu.IsOpen = true;
    }

    private void ShowStarsMenu()
    {
        var menu = new ContextMenu { PlacementTarget = starsChip, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        void Add(int stars)
        {
            var item = new MenuItem { Header = PhotoFilter.StarsTitle(stars), IsCheckable = true, IsChecked = lib.Filter.MinRating == stars };
            item.Click += (_, _) => lib.SetFilter(lib.Filter with { MinRating = stars });
            menu.Items.Add(item);
        }
        Add(0);
        menu.Items.Add(new Separator());
        for (int stars = 5; stars >= 1; stars--) Add(stars);
        menu.IsOpen = true;
    }

    private static (Chip, TextBlock) Setup(Chip chip, string title)
    {
        chip.Padding = new Thickness(10, 4, 10, 4);
        chip.Label(title, 12, FontWeights.SemiBold);
        var count = chip.Label("0", 11, FontWeights.Normal, leftGap: 5);
        return (chip, count);
    }

    private static UIElement Divider() => new Rectangle
    {
        Width = 1, Height = 16, Fill = Theme.Hairline, Margin = new Thickness(6, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center,
    };

    private void OnLibraryChanged(object? sender, PropertyChangedEventArgs e) => refresh.Request();

    private void Update()
    {
        var filter = lib.Filter;
        all.Active = !filter.IsActive;
        allCount.Text = lib.TotalCount.ToString();
        labeled.Active = filter.OnlyLabeled && filter.ColorMask == 0;
        labeledCount.Text = lib.LabeledCount.ToString();
        unlabeled.Active = filter.OnlyUnlabeled && filter.ColorMask == 0;
        unlabeledCount.Text = lib.UnlabeledCount.ToString();
        rejected.Active = filter.OnlyRejected;
        rejectedCount.Text = lib.RejectedCount.ToString();
        rejected.Visibility = lib.RejectedCount > 0 || filter.OnlyRejected ? Visibility.Visible : Visibility.Collapsed;

        foreach (var (label, parts) in colors)
        {
            int count = lib.LabelCounts.TryGetValue(label, out var n) ? n : 0;
            bool on = filter.HasColor(label);
            parts.Count.Text = count.ToString();
            parts.Count.Opacity = count == 0 ? 0.5 : 1;
            parts.Dot.Stroke = on ? Theme.White : null;
            parts.Chip.Active = on;
            parts.Chip.Opacity = count == 0 && !on ? 0.55 : 1;
        }

        hideRejected.Active = filter.HideRejected;
        hideRejected.ActiveForeground = Theme.Accent;

        typeChip.Active = filter.FileType is not null;
        typeLabel.Text = filter.FileType switch { null => "All Types", PhotoFilter.AnyRaw => "All RAW", var t => t };
        // Worth showing only when there is a choice to make (or one is already made).
        typeChip.Visibility = lib.TypeCounts.Count > 1 || filter.FileType is not null ? Visibility.Visible : Visibility.Collapsed;

        starsChip.Active = filter.MinRating > 0;
        starsLabel.Text = PhotoFilter.StarsTitle(filter.MinRating);
        starsChip.Visibility = filter.MinRating > 0 || lib.Photos.Any(p => p.Rating > 0) ? Visibility.Visible : Visibility.Collapsed;

        showing.Text = filter.IsActive ? $"Showing {lib.VisibleCount} of {lib.TotalCount}" : "";
        showing.Visibility = filter.IsActive ? Visibility.Visible : Visibility.Collapsed;

        delete.Visibility = filter.OffersDeleteShown && lib.VisibleCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (delete.Row.Children.Count > 1 && delete.Row.Children[1] is TextBlock deleteLabel)
            deleteLabel.Text = $"Delete {lib.VisibleCount}…";

        deleteRejected.Visibility = lib.RejectedCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        deleteRejectedLabel.Text = $"Delete {lib.RejectedCount} Rejected…";

        bool on2 = lib.AdvanceAfterLabel;
        advance.Active = on2;
        advance.ToolTip = on2
            ? "Moves to the next photo after each label — click to turn off (A)"
            : "Stays on the photo after labeling — click to turn on (A)";
    }
}
