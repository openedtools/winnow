using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Winnow.App.Controls;

namespace Winnow.App.Dialogs;

/// <summary>Shared chrome for Winnow's small modal dialogs: centered over the main window, fixed width, sized to fit.</summary>
public abstract class DialogBase : Window
{
    protected StackPanel Body { get; } = new() { Margin = new Thickness(24) };

    protected DialogBase(Window? owner, string title, double width)
    {
        Title = title;
        Width = width;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        WindowStartupLocation = owner is null ? WindowStartupLocation.CenterScreen : WindowStartupLocation.CenterOwner;
        Owner = owner;
        Background = Theme.Window;
        Foreground = Theme.Primary;
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI");
        FontSize = 13;
        Content = Body;
    }

    protected static TextBlock Heading(string text) => new()
    {
        Text = text, FontSize = 18, FontWeight = FontWeights.SemiBold, Foreground = Theme.Primary,
        TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 14),
    };

    protected static TextBlock Paragraph(string text, Brush? brush = null, double size = 13, double bottom = 10) => new()
    {
        Text = text, FontSize = size, Foreground = brush ?? Theme.Secondary,
        TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, bottom),
    };

    /// <summary>A pill button for the dialog's button row. <paramref name="primary"/> fills with the accent color.</summary>
    protected static Chip Button(string text, Action click, bool primary = false, bool danger = false)
    {
        var chip = new Chip(7) { Padding = new Thickness(16, 7, 16, 7), Margin = new Thickness(8, 0, 0, 0) };
        chip.Label(text, 13, FontWeights.SemiBold);
        if (primary)
        {
            chip.ActiveFill = Theme.Accent;
            chip.Active = true;
        }
        else if (danger)
        {
            chip.ActiveFill = Theme.DangerSoft;
            chip.RestForeground = Theme.Danger;
            chip.ActiveForeground = Theme.Danger;
            chip.Active = true;
        }
        else
        {
            chip.ActiveFill = Theme.ChipActive;
            chip.RestForeground = Theme.Primary;
            chip.Active = true;
        }
        chip.Click += click;
        return chip;
    }

    protected static StackPanel ButtonRow(params UIElement[] buttons)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 14, 0, 0) };
        foreach (var b in buttons) row.Children.Add(b);
        return row;
    }

    /// <summary>Escape closes the dialog (as Cancel).</summary>
    protected void CloseOnEscape()
    {
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Escape) return;
            e.Handled = true;
            DialogResult = false;                       // closes a window shown with ShowDialog
        };
    }
}
