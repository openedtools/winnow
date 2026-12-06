using System.Globalization;
using System.Windows;
using System.Windows.Media;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>Colors and text helpers shared by the hand-drawn controls (same palette as the macOS app).</summary>
public static class Theme
{
    private static SolidColorBrush Frozen(byte r, byte g, byte b, byte a = 255)
    {
        var brush = new SolidColorBrush(Color.FromArgb(a, r, g, b));
        brush.Freeze();
        return brush;
    }

    private static Pen FrozenPen(Brush brush, double thickness)
    {
        var pen = new Pen(brush, thickness) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
        pen.Freeze();
        return pen;
    }

    public static readonly SolidColorBrush Window = Frozen(27, 27, 27);
    public static readonly SolidColorBrush Card = Frozen(40, 40, 40);
    public static readonly SolidColorBrush CardSelected = Frozen(60, 60, 60);
    public static readonly SolidColorBrush Placeholder = Frozen(51, 51, 51);
    public static readonly SolidColorBrush Caption = Frozen(184, 184, 184);
    public static readonly SolidColorBrush CaptionSelected = Frozen(242, 242, 242);
    public static readonly SolidColorBrush LoupeBackground = Frozen(14, 14, 14);
    public static readonly SolidColorBrush HudBackground = Frozen(0, 0, 0, 115);
    public static readonly SolidColorBrush White = Frozen(255, 255, 255);
    public static readonly SolidColorBrush DarkText = Frozen(28, 28, 30);
    public static readonly SolidColorBrush Star = Frozen(255, 214, 10);
    public static readonly SolidColorBrush Danger = Frozen(255, 69, 59);
    public static readonly SolidColorBrush Secondary = Frozen(160, 160, 160);
    public static readonly SolidColorBrush Accent = Frozen(10, 132, 255);
    public static readonly SolidColorBrush AccentSoft = Frozen(10, 132, 255, 60);
    public static readonly SolidColorBrush RubberFill = Frozen(255, 255, 255, 26);
    public static readonly SolidColorBrush Hover = Frozen(255, 255, 255, 22);
    public static readonly SolidColorBrush Bar = Frozen(34, 34, 34);
    public static readonly SolidColorBrush Hairline = Frozen(255, 255, 255, 26);
    public static readonly SolidColorBrush ChipActive = Frozen(255, 255, 255, 42);
    public static readonly SolidColorBrush Primary = Frozen(236, 236, 236);
    public static readonly SolidColorBrush Tertiary = Frozen(120, 120, 124);
    public static readonly SolidColorBrush DangerSoft = Frozen(255, 69, 59, 56);
    public static readonly SolidColorBrush Tile = Frozen(255, 255, 255, 13);
    public static readonly SolidColorBrush TileHover = Frozen(255, 255, 255, 26);
    public static readonly SolidColorBrush Toast = Frozen(58, 58, 60);
    public static readonly SolidColorBrush Scrim = Frozen(0, 0, 0, 120);

    public static readonly Pen Ring = FrozenPen(Frozen(255, 255, 255, 235), 2.5);
    public static readonly Pen RubberPen = FrozenPen(Frozen(255, 255, 255, 140), 1);
    public static readonly Pen BadgeX = FrozenPen(White, 2);

    private static readonly Dictionary<ColorLabel, SolidColorBrush> labelBrushes =
        ColorLabels.All.ToDictionary(l => l, l => { var (r, g, b) = l.Rgb(); return Frozen(r, g, b); });

    public static SolidColorBrush LabelBrush(ColorLabel label) => labelBrushes[label];
    public static SolidColorBrush LabelTextBrush(ColorLabel label) => label.UsesDarkText() ? DarkText : White;

    public static SolidColorBrush LabelBrush(ColorLabel label, byte alpha)
    {
        var (r, g, b) = label.Rgb();
        return Frozen(r, g, b, alpha);
    }

    private static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI");

    public static FormattedText Text(string text, double size, Brush brush, double pixelsPerDip,
                                     FontWeight? weight = null, double maxWidth = 0)
    {
        var ft = new FormattedText(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
            new Typeface(Font, FontStyles.Normal, weight ?? FontWeights.Normal, FontStretches.Normal), size, brush, pixelsPerDip);
        if (maxWidth > 0)
        {
            ft.MaxTextWidth = maxWidth;
            ft.MaxLineCount = 1;
            ft.Trimming = TextTrimming.CharacterEllipsis;
        }
        return ft;
    }

    /// <summary>The largest rectangle with the image's aspect ratio that fits (centered) inside <paramref name="area"/>.</summary>
    public static Rect AspectFit(double width, double height, Rect area)
    {
        if (width <= 0 || height <= 0) return area;
        double scale = Math.Min(area.Width / width, area.Height / height);
        double w = width * scale, h = height * scale;
        return new Rect(area.X + (area.Width - w) / 2, area.Y + (area.Height - h) / 2, w, h);
    }
}
