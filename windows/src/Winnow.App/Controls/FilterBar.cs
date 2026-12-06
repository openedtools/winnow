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

    private readonly Chip all = new(), labeled = new(), unlabeled = new(), hideRejected = new(), advance = new(), delete = new();
    private readonly TextBlock allCount, labeledCount, unlabeledCount, showing;
    private readonly Dictionary<ColorLabel, (Chip Chip, TextBlock Count, System.Windows.Shapes.Ellipse Dot)> colors = new();

    /// <summary>Delete everything currently shown (offered only while the Unlabeled filter is on).</summary>
    public event Action? DeleteShownRequested;

    public FilterBar(Library lib)
    {
        this.lib = lib;
        Background = Theme.Bar;
        BorderBrush = Theme.Hairline;
        BorderThickness = new Thickness(0, 0, 0, 1);
        Height = 38;
        Padding = new Thickness(14, 0, 14, 0);

        var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };

        (all, allCount) = Setup(all, "All");
        all.Click += lib.ClearFilters;
        (labeled, labeledCount) = Setup(labeled, "Labeled");
        labeled.Click += lib.ToggleLabeledOnly;
        (unlabeled, unlabeledCount) = Setup(unlabeled, "Unlabeled");
        unlabeled.Click += lib.ToggleUnlabeledOnly;
        unlabeled.ToolTip = "Everything you haven't labeled — the photos to review or clear off the card (U)";

        left.Children.Add(all);
        left.Children.Add(labeled);
        left.Children.Add(unlabeled);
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
        hideRejected.Click += () => lib.SetFilter(lib.Filter with { HideRejected = !lib.Filter.HideRejected });
        left.Children.Add(hideRejected);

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

        advance.Glyph("", 12);
        advance.Label("Auto-advance", 11, FontWeights.Medium, 6);
        advance.ActiveFill = Theme.AccentSoft;
        advance.ActiveForeground = Theme.Accent;
        advance.Click += lib.ToggleAdvance;
        right.Children.Add(advance);

        var grid = new Grid();
        grid.Children.Add(left);
        grid.Children.Add(right);
        Child = grid;

        refresh = new Coalescer(Dispatcher, Update);
        lib.PropertyChanged += OnLibraryChanged;
        Update();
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

        showing.Text = filter.IsActive ? $"Showing {lib.VisibleCount} of {lib.TotalCount}" : "";
        showing.Visibility = filter.IsActive ? Visibility.Visible : Visibility.Collapsed;

        delete.Visibility = filter.OnlyUnlabeled && lib.VisibleCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (delete.Row.Children.Count > 1 && delete.Row.Children[1] is TextBlock deleteLabel)
            deleteLabel.Text = $"Delete {lib.VisibleCount}…";

        bool on2 = lib.AdvanceAfterLabel;
        advance.Active = on2;
        advance.ToolTip = on2
            ? "Moves to the next photo after each label — click to turn off (A)"
            : "Stays on the photo after labeling — click to turn on (A)";
    }
}
