using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Winnow.App.Imaging;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>One photo, big. Shows an instant thumbnail, swaps in the embedded preview as soon as it's decoded,
/// and (for 100%) the largest decode available. Neighbors are pre-loaded so arrowing never waits.</summary>
public sealed class LoupeView : FrameworkElement
{
    private readonly Library lib;
    private readonly ImagePipeline pipeline;

    private Photo? shown;
    private BitmapSource? image;
    private bool imageIsFull;
    private bool shownZoomed;
    private bool loadingFull;
    private bool unreadable;                    // the preview failed to decode and there is nothing else to show
    private Vector pan;                         // as a share of the photo's size, see ZoomPan
    private Point? dragLast;

    public LoupeView(Library lib, ImagePipeline pipeline)
    {
        this.lib = lib;
        this.pipeline = pipeline;
        ClipToBounds = true;
        Focusable = false;
        SnapsToDevicePixels = true;
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
    }

    /// <summary>Call whenever the cursor photo, zoom state or the photo's data changes.</summary>
    public void Sync()
    {
        if (lib.CurrentPhoto is not { } photo)
        {
            shown = null; image = null; loadingFull = false; unreadable = false;
            InvalidateVisual();
            return;
        }

        if (!ReferenceEquals(photo, shown))
        {
            // From shot to shot of a burst, stay on the same spot so the same eyes can be compared.
            bool compares = lib.Zoomed && shownZoomed && shown is { } last && lib.CurrentBurst.Any(id => ReferenceEquals(lib.Photos[id], last));
            shown = photo;
            shownZoomed = lib.Zoomed;
            if (!compares) pan = default;
            loadingFull = false;
            imageIsFull = false;
            unreadable = false;
            image = (lib.Zoomed ? pipeline.CachedFull(photo) : null) ?? pipeline.CachedPreview(photo) ?? pipeline.CachedThumbnail(photo);
            if (lib.Zoomed && pipeline.CachedFull(photo) is not null) imageIsFull = true;

            PrefetchNeighbors(photo);
            pipeline.LoadPreviewImage(photo, Priority.Current, img => Dispatcher.BeginInvoke(() => OnPreview(photo, img)));
            if (lib.Zoomed) RequestFull(photo);
        }
        else if (lib.Zoomed != shownZoomed)
        {
            shownZoomed = lib.Zoomed;
            pan = default;
            if (lib.Zoomed) RequestFull(photo);
            else loadingFull = false;
        }
        InvalidateVisual();
    }

    /// <summary>Call when the grid takes over: the next zoom starts in the middle again.</summary>
    public void Leave() => shownZoomed = false;

    private void OnPreview(Photo photo, BitmapSource? preview)
    {
        if (!ReferenceEquals(shown, photo)) return;
        if (preview is null)
        {
            // A cancelled load never calls back, so null here means the file really couldn't be decoded.
            if (image is null) { unreadable = true; InvalidateVisual(); }
            return;
        }
        if (imageIsFull) return;
        unreadable = false;
        image = preview;
        InvalidateVisual();
    }

    private void RequestFull(Photo photo)
    {
        if (pipeline.CachedFull(photo) is { } cached)
        {
            image = cached; imageIsFull = true; loadingFull = false;
            return;
        }
        loadingFull = true;
        pipeline.LoadFullImage(photo, img => Dispatcher.BeginInvoke(() =>
        {
            if (!ReferenceEquals(shown, photo)) return;
            loadingFull = false;
            if (img is not null && lib.Zoomed) { image = img; imageIsFull = true; }
            InvalidateVisual();
        }));
    }

    private void PrefetchNeighbors(Photo photo)
    {
        var neighbors = lib.NeighborIds(3);
        var keep = new HashSet<string>(neighbors.Select(n => lib.Photos[n].Path)) { photo.Path };
        pipeline.CancelPreviews(keep);
        for (int i = 0; i < neighbors.Count; i++)
            pipeline.LoadPreviewImage(lib.Photos[neighbors[i]], Priority.Neighbor - i, _ => { });
    }

    // MARK: Drawing

    protected override void OnRenderSizeChanged(SizeChangedInfo sizeInfo)
    {
        base.OnRenderSizeChanged(sizeInfo);
        InvalidateVisual();
    }

    private Rect ImageRect(BitmapSource img)
    {
        var view = new Rect(0, 0, ActualWidth, ActualHeight);
        double w = img.PixelWidth, h = img.PixelHeight;
        if (!lib.Zoomed) return Theme.AspectFit(w, h, view);

        var full = FullSize(img);
        // Held back only for drawing: a small thumbnail shown first must not lose the spot.
        double x = ZoomPan.Clamp(pan.X, full.Width, view.Width) * full.Width, y = ZoomPan.Clamp(pan.Y, full.Height, view.Height) * full.Height;
        return new Rect((view.Width - full.Width) / 2 + x, (view.Height - full.Height) / 2 + y, full.Width, full.Height);
    }

    /// <summary>At 100%: one image pixel per screen pixel.</summary>
    private Size FullSize(BitmapSource img)
    {
        double scale = 1.0 / VisualTreeHelper.GetDpi(this).DpiScaleX;
        return new Size(img.PixelWidth * scale, img.PixelHeight * scale);
    }

    private void PanBy(Vector distance)
    {
        if (image is null) return;
        var full = FullSize(image);
        pan = new Vector(ZoomPan.Drag(pan.X, distance.X, full.Width, ActualWidth), ZoomPan.Drag(pan.Y, distance.Y, full.Height, ActualHeight));
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        dc.DrawRectangle(Theme.LoupeBackground, null, new Rect(0, 0, ActualWidth, ActualHeight));
        if (image is not null) dc.DrawImage(image, ImageRect(image));
        else if (unreadable) DrawUnreadable(dc);
        if (shown is { } photo) DrawHud(dc, photo);
    }

    /// <summary>Said instead of leaving a silent black screen when a file can't be shown (damaged, or no Windows codec for it).</summary>
    private void DrawUnreadable(DrawingContext dc)
    {
        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        var title = Theme.Text("Can’t show this photo", 16, Theme.White, dip, FontWeights.SemiBold);
        var detail = Theme.Text("The file may be damaged, or Windows has no codec for this format.", 12, Theme.Secondary, dip);
        double y = ActualHeight / 2 - (title.Height + 6 + detail.Height) / 2;
        dc.DrawText(title, new Point((ActualWidth - title.Width) / 2, y));
        dc.DrawText(detail, new Point((ActualWidth - detail.Width) / 2, y + title.Height + 6));
    }

    private void DrawHud(DrawingContext dc, Photo photo)
    {
        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        const double margin = 14, padX = 12, padY = 7;

        // top-left: name + position
        var name = Theme.Text(photo.Name, 13, Theme.White, dip, FontWeights.SemiBold);
        int position = (lib.PositionOf(photo.Id) ?? 0) + 1;
        var where = Theme.Text($"{position} of {lib.VisibleCount}", 11, Theme.Secondary, dip);
        double boxW = Math.Max(name.Width, where.Width) + padX * 2, boxH = name.Height + where.Height + padY * 2 + 3;
        dc.DrawRoundedRectangle(Theme.HudBackground, null, new Rect(margin, margin, boxW, boxH), 10, 10);
        dc.DrawText(name, new Point(margin + padX, margin + padY));
        dc.DrawText(where, new Point(margin + padX, margin + padY + name.Height + 3));

        // top-right: zoom state
        string zoomText = lib.Zoomed ? (photo.IsRaw ? "100% of preview" : "100%") : "Fit";
        if (loadingFull) zoomText += "  …";
        var zoom = Theme.Text(zoomText, 11, Theme.White, dip, FontWeights.Medium);
        double zw = zoom.Width + 20, zh = zoom.Height + 12;
        dc.DrawRoundedRectangle(Theme.HudBackground, null, new Rect(ActualWidth - margin - zw, margin, zw, zh), zh / 2, zh / 2);
        dc.DrawText(zoom, new Point(ActualWidth - margin - zw + 10, margin + 6));

        // bottom-left: exposure summary
        if (lib.CurrentExif is { } exif && exif.Summary.Length > 0)
        {
            var summary = Theme.Text(exif.Summary, 12, Theme.White, dip, FontWeights.Medium);
            double sw = summary.Width + 24, sh = summary.Height + 14;
            dc.DrawRoundedRectangle(Theme.HudBackground, null, new Rect(margin, ActualHeight - margin - sh, sw, sh), sh / 2, sh / 2);
            dc.DrawText(summary, new Point(margin + 12, ActualHeight - margin - sh + 7));
        }

        // bottom-right: current marks, large enough to read at a glance
        DrawMarkBadge(dc, photo, dip, margin);
    }

    private void DrawMarkBadge(DrawingContext dc, Photo photo, double dip, double margin)
    {
        if (photo.Label is null && photo.Rating == 0 && !photo.Rejected) return;

        var parts = new List<(FormattedText Text, Brush? Dot)>();
        if (photo.Rejected) parts.Add((Theme.Text("✕ Rejected", 13, Theme.Danger, dip, FontWeights.SemiBold), null));
        if (photo.Rating > 0) parts.Add((Theme.Text(new string('★', photo.Rating), 13, Theme.Star, dip, FontWeights.SemiBold), null));
        if (photo.Label is { } label) parts.Add((Theme.Text(label.DisplayName(), 13, Theme.White, dip, FontWeights.SemiBold), Theme.LabelBrush(label)));

        const double gap = 12, dot = 12;
        double width = parts.Sum(p => p.Text.Width + (p.Dot is null ? 0 : dot + 6)) + gap * (parts.Count - 1) + 24;
        double height = parts.Max(p => p.Text.Height) + 14;
        double x = ActualWidth - margin - width, y = ActualHeight - margin - height;
        dc.DrawRoundedRectangle(Theme.HudBackground, null, new Rect(x, y, width, height), height / 2, height / 2);

        double cursor = x + 12;
        foreach (var (text, dotBrush) in parts)
        {
            if (dotBrush is not null)
            {
                dc.DrawEllipse(dotBrush, null, new Point(cursor + dot / 2, y + height / 2), dot / 2, dot / 2);
                cursor += dot + 6;
            }
            dc.DrawText(text, new Point(cursor, y + (height - text.Height) / 2));
            cursor += text.Width + gap;
        }
    }

    // MARK: Input — drag to pan at 100%, double-click to toggle zoom, wheel to move between photos

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        if (e.ClickCount >= 2) { lib.ToggleZoom(); e.Handled = true; return; }
        if (!lib.Zoomed) return;
        dragLast = e.GetPosition(this);
        Cursor = Cursors.SizeAll;
        CaptureMouse();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (dragLast is not { } last) return;
        var p = e.GetPosition(this);
        PanBy(p - last);
        dragLast = p;
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        dragLast = null;
        Cursor = null;
        if (IsMouseCaptured) ReleaseMouseCapture();
    }

    private double wheelRemainder;

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        base.OnMouseWheel(e);
        if (lib.Zoomed) PanBy(new Vector(0, e.Delta));
        else
        {
            // One notch (Delta 120) is one photo. A touchpad sends many small deltas: add them up so a gentle swipe
            // doesn't flick through dozens of photos.
            if (Math.Sign(e.Delta) != Math.Sign(wheelRemainder)) wheelRemainder = 0;
            wheelRemainder += e.Delta;
            int steps = (int)(wheelRemainder / 120);
            if (steps != 0)
            {
                wheelRemainder -= steps * 120;
                lib.MoveCursor(-steps);
            }
        }
        e.Handled = true;
    }
}
