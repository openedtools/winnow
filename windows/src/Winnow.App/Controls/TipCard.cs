using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>The first-run tip that fits what is on screen now (see <see cref="TipRules"/>), as a small card above the
/// status bar. It never blocks the photos or the keys. Mirrors TipCard.swift.</summary>
public sealed class TipCard : Border
{
    private readonly TipGuide guide;
    private readonly ContentControl symbol = new() { Width = 34, Height = 34, Focusable = false, VerticalAlignment = VerticalAlignment.Top };
    private readonly TextBlock title = new() { FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = Theme.Primary };
    private readonly TextBlock counter = new() { FontSize = 11, Foreground = Theme.Secondary, HorizontalAlignment = HorizontalAlignment.Right };
    private readonly TextBlock body = new() { FontSize = 12.5, Foreground = Theme.Secondary, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 5, 0, 0) };
    private Tip? shown;

    public TipCard(TipGuide guide)
    {
        this.guide = guide;
        Width = 440;
        Padding = new Thickness(16);
        CornerRadius = new CornerRadius(12);
        Background = Theme.Toast;
        BorderBrush = Theme.Hairline;
        BorderThickness = new Thickness(1);
        HorizontalAlignment = HorizontalAlignment.Center;
        VerticalAlignment = VerticalAlignment.Bottom;
        Margin = new Thickness(0, 0, 0, 58);
        Focusable = false;
        Visibility = Visibility.Collapsed;
        Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 22, ShadowDepth = 4, Direction = 270, Opacity = 0.4 };

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(title);
        Grid.SetColumn(counter, 1);
        header.Children.Add(counter);

        var skip = new Chip { RestForeground = Theme.Secondary };
        skip.Label("Skip tips", 12, FontWeights.Normal);
        skip.Click += () => guide.Handle(TipEvent.Skip);
        var gotIt = new Chip { Active = true, ActiveFill = Theme.Accent, ActiveForeground = Theme.White, Margin = new Thickness(10, 0, 0, 0) };
        gotIt.Label("Got it");
        gotIt.Click += () => guide.Handle(TipEvent.GotIt);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
        buttons.Children.Add(skip);
        buttons.Children.Add(gotIt);

        var text = new StackPanel { Margin = new Thickness(14, 0, 0, 0) };
        text.Children.Add(header);
        text.Children.Add(body);
        text.Children.Add(buttons);

        var row = new DockPanel();
        DockPanel.SetDock(symbol, Dock.Left);
        row.Children.Add(symbol);
        row.Children.Add(text);
        Child = row;
    }

    /// <summary>Shows the tip that fits now, or hides the card.</summary>
    public void Update(bool hasPhotos, int labeledCount)
    {
        var tip = TipRules.Visible(guide.Step, hasPhotos, labeledCount);
        Visibility = tip is null ? Visibility.Collapsed : Visibility.Visible;
        if (tip is not { } t || t == shown) { shown = tip; return; }
        shown = t;
        title.Text = TipRules.Title(t);
        body.Text = TipRules.Body(t);
        counter.Text = $"Tip {(int)t + 1} of 3";
        symbol.Content = Symbol(t);
    }

    private static UIElement Symbol(Tip tip)
    {
        if (tip == Tip.Label)
        {
            // The first four label colors, as a tiny fan of dots.
            var dots = new Canvas { Width = 34, Height = 34 };
            ColorLabel[] colors = [ColorLabel.Red, ColorLabel.Yellow, ColorLabel.Green, ColorLabel.Blue];
            for (int i = 0; i < 4; i++)
            {
                var dot = new Ellipse { Width = 14, Height = 14, Fill = Theme.LabelBrush(colors[i]) };
                Canvas.SetLeft(dot, 4 + (i % 2) * 12);
                Canvas.SetTop(dot, 4 + (i / 2) * 12);
                dots.Children.Add(dot);
            }
            return dots;
        }
        // Segoe Fluent Icons: Filter (E71C) and Download (E896).
        return new TextBlock
        {
            Text = tip == Tip.Filter ? "\uE71C" : "\uE896", FontFamily = Chip.IconFont, FontSize = 24,
            Foreground = Theme.Accent, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
    }
}
