using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Winnow.App.Services;
using Winnow.Core;
using Ellipse = System.Windows.Shapes.Ellipse;

namespace Winnow.App.Controls;

/// <summary>The info panel: culling state, exposure, camera and file details for the photo under the cursor.</summary>
public sealed class InspectorView : Border
{
    private readonly Library lib;
    private readonly Coalescer refresh;
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

    public InspectorView(Library lib)
    {
        this.lib = lib;
        Background = Theme.Bar;
        BorderBrush = Theme.Hairline;
        BorderThickness = new Thickness(1, 0, 0, 0);
        Width = 270;
        Child = scroll;
        refresh = new Coalescer(Dispatcher, Rebuild);
        lib.PropertyChanged += OnLibraryChanged;
        IsVisibleChanged += (_, _) => { if (IsVisible) Rebuild(); };
    }

    private void OnLibraryChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (!IsVisible) return;
        if (e.PropertyName is nameof(Library.CursorId) or nameof(Library.Revision) or nameof(Library.CurrentExif) or nameof(Library.FolderPath))
            refresh.Request();
    }

    private void Rebuild()
    {
        if (!IsVisible) return;
        if (lib.CurrentPhoto is not { } photo)
        {
            scroll.Content = new TextBlock { Text = "No photo selected", Foreground = Theme.Secondary, Margin = new Thickness(30) };
            return;
        }

        var exif = lib.CurrentExif;
        var panel = new StackPanel { Margin = new Thickness(16) };

        var title = new TextBlock { Text = photo.Name, FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = Theme.Primary, TextWrapping = TextWrapping.Wrap };
        var where = new TextBlock
        {
            Text = photo.Directory, FontSize = 11, Foreground = Theme.Secondary, TextWrapping = TextWrapping.Wrap,
            MaxHeight = 32, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 4, 0, 0), ToolTip = photo.Directory,
        };
        panel.Children.Add(title);
        panel.Children.Add(where);

        var culling = Section(panel, "CULLING");
        culling.Children.Add(Row("Label", photo.Label is { } label
            ? Dot(label)
            : Muted("None")));
        culling.Children.Add(Row("Rating", photo.Rating > 0
            ? new TextBlock { Text = new string('★', photo.Rating), Foreground = Theme.Star, FontSize = 12 }
            : Muted("None")));
        culling.Children.Add(Row("Status", photo.Rejected
            ? new TextBlock { Text = "Rejected", Foreground = Theme.Danger, FontSize = 12 }
            : Muted("—")));

        var exposure = Section(panel, "EXPOSURE");
        exposure.Children.Add(Row("Shutter", Value(exif?.ShutterText)));
        exposure.Children.Add(Row("Aperture", Value(exif?.ApertureText)));
        exposure.Children.Add(Row("ISO", Value(exif?.IsoText)));
        exposure.Children.Add(Row("Focal length", Value(exif?.FocalText)));
        exposure.Children.Add(Row("Exp. bias", Value(exif?.BiasText)));

        var camera = Section(panel, "CAMERA");
        camera.Children.Add(Row("Camera", Value(exif?.Camera)));
        camera.Children.Add(Row("Lens", Value(exif?.Lens)));
        var captured = exif?.Captured ?? photo.Captured;
        camera.Children.Add(Row("Captured", Value(captured?.ToString("MMM d, yyyy h:mm:ss tt", CultureInfo.CurrentCulture))));

        var file = Section(panel, "FILE");
        var (w, h) = photo.PixelSize;
        file.Children.Add(Row("Dimensions", Value(w > 0 && h > 0 ? $"{w} × {h}" : null)));
        file.Children.Add(Row("Size", Value(Format.Bytes(photo.FileSize))));
        file.Children.Add(Row("Modified", Value(photo.Modified.ToString("MMM d, yyyy h:mm tt", CultureInfo.CurrentCulture))));
        if (photo.Companions.Count > 0)
            file.Children.Add(Row("Paired", Value(string.Join(", ", photo.Companions.Select(c => FileKinds.Ext(c).ToUpperInvariant())))));

        scroll.Content = panel;
        scroll.ScrollToTop();
    }

    private static StackPanel Section(StackPanel parent, string title)
    {
        parent.Children.Add(new TextBlock
        {
            Text = title, FontSize = 10, FontWeight = FontWeights.Bold, Foreground = Theme.Tertiary,
            Margin = new Thickness(0, 18, 0, 8),
        });
        var rows = new StackPanel();
        parent.Children.Add(rows);
        return rows;
    }

    private static UIElement Row(string label, UIElement value)
    {
        var grid = new Grid { Margin = new Thickness(0, 0, 0, 6) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(88) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var name = new TextBlock { Text = label, FontSize = 12, Foreground = Theme.Secondary };
        Grid.SetColumn(value, 1);
        grid.Children.Add(name);
        grid.Children.Add(value);
        return grid;
    }

    private static UIElement Value(string? text) =>
        string.IsNullOrWhiteSpace(text)
            ? new TextBlock { Text = "—", FontSize = 12, Foreground = Theme.Tertiary }
            : new TextBlock { Text = text, FontSize = 12, Foreground = Theme.Primary, TextWrapping = TextWrapping.Wrap };

    private static TextBlock Muted(string text) => new() { Text = text, FontSize = 12, Foreground = Theme.Secondary };

    private static UIElement Dot(ColorLabel label) => new StackPanel
    {
        Orientation = Orientation.Horizontal,
        Children =
        {
            new Ellipse { Width = 10, Height = 10, Fill = Theme.LabelBrush(label), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) },
            new TextBlock { Text = label.DisplayName(), FontSize = 12, Foreground = Theme.Primary },
        },
    };
}
