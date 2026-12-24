using System.Windows;
using System.Windows.Controls;
using Winnow.App.Controls;

namespace Winnow.App.Dialogs;

/// <summary>The keyboard cheat sheet (press ? anywhere).</summary>
public sealed class ShortcutsDialog : DialogBase
{
    private static readonly (string Group, (string Keys, string What)[] Items)[] Groups =
    {
        ("CULLING", new[]
        {
            ("1 – 8", "Color label (press again to clear)"),
            ("0  or  -", "Clear label"),
            ("Alt+1 – Alt+5", "Star rating"),
            ("`  or  X  or  Delete", "Reject / un-reject"),
            ("K", "Keep this shot of a burst, reject the rest (in the loupe)"),
            ("Shift+X", "Reject the whole burst (in the loupe)"),
            ("Ctrl+Z  /  Ctrl+Y", "Undo / redo"),
        }),
        ("FIND YOUR KEEPERS", new[]
        {
            ("F", "Show only labeled photos"),
            ("U", "Show only unlabeled photos (to review or clear off the card)"),
            ("A", "Turn auto-advance after labeling on / off"),
            ("Shift+1 – Shift+8", "Filter by one color"),
            ("Shift+0", "Clear all filters"),
            ("Ctrl+E", "Copy shown / selected photos to a folder"),
            ("Drag", "Drag a selection to Explorer or onto a sidebar folder — always a copy"),
            ("Ctrl+Delete", "Delete the selected photos from disk (asks first)"),
            ("Ctrl+Shift+Delete", "Delete every rejected photo from disk (asks first)"),
            ("Ctrl+B", "Show / hide the folder sidebar"),
            ("Ctrl+Shift+S", "Include photos in subfolders on / off"),
        }),
        ("MOVING AROUND", new[]
        {
            ("← → ↑ ↓", "Move  (Shift extends the selection)"),
            ("Space  or  E", "Loupe ⇄ grid"),
            ("G", "Back to grid"),
            ("Z", "100% zoom (of the embedded preview for RAW files)"),
            ("Ctrl+A", "Select all"),
            ("[  ]", "Smaller / larger thumbnails"),
            ("I", "Info panel"),
            ("R", "Show in Explorer"),
        }),
    };

    public ShortcutsDialog(Window? owner) : base(owner, "Keyboard Shortcuts", 520)
    {
        Body.Children.Add(Heading("Keyboard Shortcuts"));
        foreach (var (group, items) in Groups)
        {
            Body.Children.Add(new TextBlock
            {
                Text = group, FontSize = 10, FontWeight = FontWeights.Bold, Foreground = Theme.Tertiary, Margin = new Thickness(0, 6, 0, 6),
            });
            foreach (var (keys, what) in items)
            {
                var row = new Grid { Margin = new Thickness(0, 0, 0, 5) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var k = new TextBlock { Text = keys, FontFamily = new System.Windows.Media.FontFamily("Consolas"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = Theme.Primary };
                var w = new TextBlock { Text = what, FontSize = 12, Foreground = Theme.Secondary, TextWrapping = TextWrapping.Wrap };
                Grid.SetColumn(w, 1);
                row.Children.Add(k);
                row.Children.Add(w);
                Body.Children.Add(row);
            }
        }
        Body.Children.Add(ButtonRow(Button("Close", () => { DialogResult = true; }, primary: true)));
        CloseOnEscape();
    }
}
