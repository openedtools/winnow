using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Winnow.App.Controls;

namespace Winnow.App.Dialogs;

/// <summary>Asks for one line of text (e.g. a new folder's name).</summary>
public sealed class PromptDialog : DialogBase
{
    private readonly TextBox input = new() { FontSize = 14, Padding = new Thickness(8, 6, 8, 6) };

    private PromptDialog(Window? owner, string title, string message, string placeholder, string okText)
        : base(owner, title, 400)
    {
        Body.Children.Add(Heading(title));
        Body.Children.Add(Paragraph(message));
        input.ToolTip = placeholder;
        Body.Children.Add(input);
        Body.Children.Add(ButtonRow(
            Button("Cancel", () => { DialogResult = false; }),
            Button(okText, Accept, primary: true)));

        CloseOnEscape();
        input.KeyDown += (_, e) => { if (e.Key == Key.Enter) { Accept(); e.Handled = true; } };
        Loaded += (_, _) => { input.Focus(); };
    }

    private void Accept() => DialogResult = true;

    /// <returns>The trimmed text, or null if the user cancelled or left it empty.</returns>
    public static string? Ask(Window? owner, string title, string message, string placeholder, string okText = "OK")
    {
        var dialog = new PromptDialog(owner, title, message, placeholder, okText);
        return dialog.ShowDialog() == true && dialog.input.Text.Trim().Length > 0 ? dialog.input.Text.Trim() : null;
    }
}
