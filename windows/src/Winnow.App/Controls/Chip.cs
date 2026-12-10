using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Ellipse = System.Windows.Shapes.Ellipse;

namespace Winnow.App.Controls;

/// <summary>A small clickable button (toolbar buttons, filter chips). Hand-built instead of a styled Button so it
/// looks the same with or without the Fluent theme and never steals keyboard focus from the photo keys.</summary>
public sealed class Chip : Border
{
    public static readonly FontFamily IconFont = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    private bool active, hovered, pressed;

    public StackPanel Row { get; } = new() { Orientation = Orientation.Horizontal };
    public event Action? Click;

    public Brush ActiveFill { get; set; } = Theme.ChipActive;
    public Brush RestForeground { get; set; } = Theme.Secondary;
    public Brush ActiveForeground { get; set; } = Theme.White;

    /// <param name="radius">Corner radius. A rounded rectangle by default: a radius past half the height makes WPF
    /// draw an oval, which looked out of place next to the app's rounded-rectangle panels.</param>
    public Chip(double radius = 6)
    {
        CornerRadius = new CornerRadius(radius);
        Padding = new Thickness(10, 4, 10, 4);
        Background = Brushes.Transparent;       // transparent (not null) so the whole pill is clickable
        Cursor = Cursors.Hand;
        Focusable = false;
        VerticalAlignment = VerticalAlignment.Center;
        Child = Row;
        Refresh();

        MouseEnter += (_, _) => { hovered = true; Refresh(); };
        MouseLeave += (_, _) => { hovered = false; pressed = false; Refresh(); };
        MouseLeftButtonDown += (_, e) => { pressed = true; CaptureMouse(); Refresh(); e.Handled = true; };
        MouseLeftButtonUp += (_, e) =>
        {
            bool fire = pressed && IsMouseOver;
            pressed = false;
            if (IsMouseCaptured) ReleaseMouseCapture();
            Refresh();
            e.Handled = true;
            if (fire && IsEnabled) Click?.Invoke();
        };
        IsEnabledChanged += (_, _) => Refresh();
    }

    public bool Active
    {
        get => active;
        set { if (active == value) return; active = value; Refresh(); }
    }

    public Chip Glyph(string glyph, double size = 14)
    {
        Row.Children.Add(new TextBlock
        {
            Text = glyph, FontFamily = IconFont, FontSize = size,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 0),
        });
        return this;
    }

    public TextBlock Label(string text, double size = 12, FontWeight? weight = null, double leftGap = 0)
    {
        var block = new TextBlock
        {
            Text = text, FontSize = size, FontWeight = weight ?? FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(leftGap, 0, 0, 0),
        };
        Row.Children.Add(block);
        return block;
    }

    public Ellipse Dot(Brush fill, double size = 11, double leftGap = 0)
    {
        var dot = new Ellipse
        {
            Width = size, Height = size, Fill = fill, StrokeThickness = 1.5,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(leftGap, 0, 0, 0),
        };
        Row.Children.Add(dot);
        return dot;
    }

    public void Refresh()
    {
        Background = active ? ActiveFill : pressed || hovered ? Theme.Hover : Brushes.Transparent;
        TextElement.SetForeground(this, active || hovered ? ActiveForeground : RestForeground);
        Opacity = IsEnabled ? 1 : 0.35;
        Cursor = IsEnabled ? Cursors.Hand : null;
    }
}
