using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using Winnow.App.Imaging;
using Winnow.App.Services;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>The contact sheet. Drawn by hand (only the visible rows, every frame) rather than built from
/// elements — that is what keeps scrolling a 5,000-photo card smooth. Implements <see cref="IScrollInfo"/>
/// so a plain ScrollViewer provides the scroll bar and mouse wheel.</summary>
public sealed class PhotoGrid : FrameworkElement, IScrollInfo
{
    private const double Pad = 18, Gap = 14, CaptionH = 30;

    private readonly Library lib;
    private readonly ImagePipeline pipeline;
    private readonly DispatcherTimer prefetchTimer;
    private readonly HashSet<int> requested = new();

    private double cellSize = 200;
    private int cols = 1;
    private double x0;
    private Size viewport = new(800, 600);
    private double extentHeight;
    private double offsetY;

    // interaction state (content coordinates: y includes the scroll offset)
    private Point downPoint;
    private int? downId;
    private bool collapseOnUp, dragStarted;
    private Rect? rubber;
    private HashSet<int> rubberBase = new();

    /// <summary>Raised by the context menu; the window owns the dialogs.</summary>
    public event Action? ExportRequested;
    public event Action? DeleteRequested;
    /// <summary>Double-click on a photo.</summary>
    public event Action? OpenRequested;

    public PhotoGrid(Library lib, ImagePipeline pipeline)
    {
        this.lib = lib;
        this.pipeline = pipeline;
        Focusable = true;
        ClipToBounds = true;
        SnapsToDevicePixels = true;
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);

        prefetchTimer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(40) };
        prefetchTimer.Tick += (_, _) => { prefetchTimer.Stop(); PrefetchNearby(); };

        lib.Reloaded += () =>
        {
            requested.Clear();
            RecomputeLayout();
            InvalidateVisual();
            SchedulePrefetch();
        };
        lib.ItemsChanged += _ => InvalidateVisual();
        lib.SelectionChanged += (_, scroll) =>
        {
            InvalidateVisual();
            if (scroll) EnsureCursorVisible(center: false);
        };
    }

    public double CellSize
    {
        get => cellSize;
        set
        {
            value = Math.Clamp(value, 110, 420);
            if (Math.Abs(value - cellSize) < 0.5) return;
            cellSize = value;
            RecomputeLayout();
            InvalidateVisual();
            EnsureCursorVisible(center: true);
        }
    }

    private double CellH => cellSize + CaptionH;

    // MARK: Layout

    protected override Size MeasureOverride(Size available)
    {
        var size = new Size(double.IsInfinity(available.Width) ? 800 : available.Width,
                            double.IsInfinity(available.Height) ? 600 : available.Height);
        SetViewport(size);
        return size;
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        SetViewport(finalSize);
        return finalSize;
    }

    private void SetViewport(Size size)
    {
        if (size == viewport) return;
        viewport = size;
        RecomputeLayout();
        InvalidateVisual();
    }

    private void RecomputeLayout()
    {
        double usable = Math.Max(1, viewport.Width - 2 * Pad);
        cols = Math.Max(1, (int)((usable + Gap) / (cellSize + Gap)));
        double used = cols * cellSize + (cols - 1) * Gap;
        x0 = Math.Max(Pad, (viewport.Width - used) / 2);
        lib.Columns = cols;

        int rows = (lib.Visible.Count + cols - 1) / cols;
        extentHeight = Pad * 2 + rows * (CellH + Gap) - (rows > 0 ? Gap : 0);
        offsetY = Math.Clamp(offsetY, 0, Math.Max(0, extentHeight - viewport.Height));
        ScrollOwner?.InvalidateScrollInfo();
    }

    private Rect RectFor(int pos)
    {
        int row = pos / cols, col = pos % cols;
        return new Rect(x0 + col * (cellSize + Gap), Pad + row * (CellH + Gap), cellSize, CellH);
    }

    /// <summary>Position in the visible list under a content-space point, or null for gaps and empty space.</summary>
    private int? PosAt(Point p)
    {
        double fx = (p.X - x0) / (cellSize + Gap), fy = (p.Y - Pad) / (CellH + Gap);
        if (fx < 0 || fy < 0) return null;
        int col = (int)fx, row = (int)fy;
        if (col >= cols) return null;
        if ((fx - col) * (cellSize + Gap) > cellSize || (fy - row) * (CellH + Gap) > CellH) return null;
        int pos = row * cols + col;
        return pos < lib.Visible.Count ? pos : null;
    }

    private (int Start, int End) PositionsIn(double top, double bottom, int extraRows = 0)
    {
        double rowH = CellH + Gap;
        int r0 = Math.Max(0, (int)Math.Floor((top - Pad) / rowH) - extraRows);
        int r1 = Math.Max(r0, (int)Math.Floor((bottom - Pad) / rowH) + extraRows);
        int n = lib.Visible.Count;
        return (Math.Min(n, r0 * cols), Math.Min(n, (r1 + 1) * cols));
    }

    // MARK: IScrollInfo

    public bool CanVerticallyScroll { get; set; } = true;
    public bool CanHorizontallyScroll { get; set; }
    public double ExtentWidth => viewport.Width;
    public double ExtentHeight => extentHeight;
    public double ViewportWidth => viewport.Width;
    public double ViewportHeight => viewport.Height;
    public double HorizontalOffset => 0;
    public double VerticalOffset => offsetY;
    public ScrollViewer? ScrollOwner { get; set; }

    public void LineUp() => SetVerticalOffset(offsetY - 40);
    public void LineDown() => SetVerticalOffset(offsetY + 40);
    public void PageUp() => SetVerticalOffset(offsetY - viewport.Height * 0.9);
    public void PageDown() => SetVerticalOffset(offsetY + viewport.Height * 0.9);
    public void MouseWheelUp() => SetVerticalOffset(offsetY - 110);
    public void MouseWheelDown() => SetVerticalOffset(offsetY + 110);

    /// <summary>IScrollInfo's MouseWheelUp/Down don't say how far the wheel turned, so ScrollViewer would move a full notch
    /// per event. A notched mouse sends Delta 120 per click (110 DIP, same as before); a precision touchpad or a free-spinning
    /// wheel sends many small deltas, which now add up in proportion instead of each scrolling a whole notch.</summary>
    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        base.OnMouseWheel(e);
        if (e.Handled) return;
        SetVerticalOffset(offsetY - e.Delta / 120.0 * 110);
        e.Handled = true;
    }
    public void LineLeft() { }
    public void LineRight() { }
    public void PageLeft() { }
    public void PageRight() { }
    public void MouseWheelLeft() { }
    public void MouseWheelRight() { }
    public void SetHorizontalOffset(double offset) { }
    public Rect MakeVisible(Visual visual, Rect rectangle) => rectangle;

    public void SetVerticalOffset(double offset)
    {
        offset = Math.Clamp(offset, 0, Math.Max(0, extentHeight - viewport.Height));
        if (Math.Abs(offset - offsetY) < 0.01) return;
        offsetY = offset;
        ScrollOwner?.InvalidateScrollInfo();
        InvalidateVisual();
        SchedulePrefetch();
    }

    private void EnsureCursorVisible(bool center)
    {
        if (lib.CursorId is not { } id || lib.PositionOf(id) is not { } pos) return;
        var r = RectFor(pos);
        if (center) SetVerticalOffset(r.Y + r.Height / 2 - viewport.Height / 2);
        else if (r.Y - Gap < offsetY) SetVerticalOffset(r.Y - Gap);
        else if (r.Bottom + Gap > offsetY + viewport.Height) SetVerticalOffset(r.Bottom + Gap - viewport.Height);
        SchedulePrefetch();
    }

    // MARK: Drawing

    protected override void OnRender(DrawingContext dc)
    {
        dc.DrawRectangle(Theme.Window, null, new Rect(0, 0, viewport.Width, viewport.Height));
        if (lib.Visible.Count == 0) return;

        double dip = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        var (start, end) = PositionsIn(offsetY, offsetY + viewport.Height);
        for (int pos = start; pos < end; pos++) DrawCell(dc, pos, dip);

        if (rubber is { } rb)
            dc.DrawRectangle(Theme.RubberFill, Theme.RubberPen, new Rect(rb.X, rb.Y - offsetY, rb.Width, rb.Height));
    }

    private void DrawCell(DrawingContext dc, int pos, double dip)
    {
        int id = lib.Visible[pos];
        var photo = lib.Photos[id];
        bool selected = lib.Selection.Contains(id);

        var content = RectFor(pos);
        var r = new Rect(content.X, content.Y - offsetY, content.Width, content.Height);
        dc.DrawRoundedRectangle(selected ? Theme.CardSelected : Theme.Card, null, r, 8, 8);

        // thumbnail
        var area = new Rect(r.X + 6, r.Y + 6, r.Width - 12, cellSize - 12);
        var image = pipeline.CachedThumbnail(photo);
        if (image is not null)
        {
            var fitted = Theme.AspectFit(image.PixelWidth, image.PixelHeight, area);
            if (photo.Rejected) dc.PushOpacity(0.28);
            dc.DrawImage(image, fitted);
            if (photo.Rejected) dc.Pop();
        }
        else
        {
            dc.DrawRoundedRectangle(Theme.Placeholder, null, new Rect(area.X, area.Y + area.Height * 0.17, area.Width, area.Height * 0.66), 4, 4);
            RequestThumbnail(id, photo, Priority.Visible);
        }

        // caption (filled with the label color when the photo is labeled)
        var cap = new Rect(r.X, r.Y + cellSize, r.Width, CaptionH);
        if (photo.Label is { } label)
        {
            dc.PushClip(new RectangleGeometry(r, 8, 8));
            dc.DrawRectangle(Theme.LabelBrush(label), null, cap);
            dc.Pop();
        }
        Brush textBrush = photo.Label is { } l ? Theme.LabelTextBrush(l) : selected ? Theme.CaptionSelected : Theme.Caption;

        double starWidth = 0;
        if (photo.Rating > 0)
        {
            var stars = Theme.Text(new string('★', photo.Rating), 10, photo.Label is null ? Theme.Star : textBrush, dip, FontWeights.Bold);
            starWidth = stars.Width + 6;
            dc.DrawText(stars, new Point(cap.Right - stars.Width - 9, cap.Y + (CaptionH - stars.Height) / 2));
        }
        var name = Theme.Text(photo.Name, 11, textBrush, dip, FontWeights.Medium, Math.Max(10, cap.Width - 20 - starWidth));
        dc.DrawText(name, new Point(cap.X + 10, cap.Y + (CaptionH - name.Height) / 2));

        if (photo.Rejected)
        {
            var badge = new Rect(area.Right - 24, area.Y + 4, 20, 20);
            dc.DrawEllipse(Theme.Danger, null, new Point(badge.X + 10, badge.Y + 10), 10, 10);
            dc.DrawLine(Theme.BadgeX, new Point(badge.X + 6.5, badge.Y + 6.5), new Point(badge.Right - 6.5, badge.Bottom - 6.5));
            dc.DrawLine(Theme.BadgeX, new Point(badge.Right - 6.5, badge.Y + 6.5), new Point(badge.X + 6.5, badge.Bottom - 6.5));
        }

        if (selected)
            dc.DrawRoundedRectangle(null, Theme.Ring, new Rect(r.X + 1, r.Y + 1, r.Width - 2, r.Height - 2), 7.5, 7.5);
    }

    // MARK: Thumbnail requests

    private void RequestThumbnail(int id, Photo photo, int priority)
    {
        if (!requested.Add(id)) return;
        pipeline.LoadThumbnailImage(photo, priority, image => Dispatcher.BeginInvoke(() =>
        {
            // A photo that can't be decoded stays "requested" (placeholder) until the folder reloads.
            // Forgetting it made every repaint queue the same failing decode again, forever.
            if (image is not null) requested.Remove(id);
            InvalidateVisual();
        }));
    }

    private void SchedulePrefetch()
    {
        prefetchTimer.Stop();
        prefetchTimer.Start();
    }

    /// <summary>Raise the priority of what's on screen and a few screens either side.</summary>
    private void PrefetchNearby()
    {
        if (lib.Visible.Count == 0) return;
        var (onStart, onEnd) = PositionsIn(offsetY, offsetY + viewport.Height);
        var (start, end) = PositionsIn(offsetY, offsetY + viewport.Height, extraRows: 6);
        for (int pos = start; pos < end; pos++)
        {
            int id = lib.Visible[pos];
            var photo = lib.Photos[id];
            if (pipeline.CachedThumbnail(photo) is not null) continue;
            int priority = pos >= onStart && pos < onEnd ? Priority.Visible : Priority.Near;
            if (requested.Contains(id)) pipeline.LoadThumbnailImage(photo, priority, _ => { });   // joins the job, raising its priority
            else RequestThumbnail(id, photo, priority);
        }
    }

    // MARK: Mouse

    private Point ToContent(MouseEventArgs e)
    {
        var p = e.GetPosition(this);
        return new Point(p.X, p.Y + offsetY);
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        Focus();
        var p = ToContent(e);
        var mods = Keyboard.Modifiers;
        bool shift = mods.HasFlag(ModifierKeys.Shift), ctrl = mods.HasFlag(ModifierKeys.Control);
        bool extending = shift || ctrl;
        downPoint = p; dragStarted = false; collapseOnUp = false; rubber = null;

        if (PosAt(p) is { } pos)
        {
            int id = lib.Visible[pos];
            downId = id;
            if (e.ClickCount >= 2) { lib.ShowLoupe(); OpenRequested?.Invoke(); return; }
            if (extending) lib.Click(id, shift, ctrl);
            else if (lib.Selection.Contains(id) && lib.Selection.Count > 1)
            {
                collapseOnUp = true;                               // might be the start of a drag
                lib.SetCursorKeepingSelection(id);
            }
            else lib.Click(id, false, false);
        }
        else
        {
            downId = null;
            rubberBase = extending ? new HashSet<int>(lib.Selection) : new HashSet<int>();
            if (!extending) lib.DeselectAll();
        }
        CaptureMouse();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (!IsMouseCaptured || e.LeftButton != MouseButtonState.Pressed) return;
        var p = ToContent(e);

        if (downId is { } id)
        {
            if (dragStarted) return;
            if (Math.Abs(p.X - downPoint.X) < SystemParameters.MinimumHorizontalDragDistance &&
                Math.Abs(p.Y - downPoint.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            dragStarted = true;
            collapseOnUp = false;
            if (!lib.Selection.Contains(id)) lib.Click(id, false, false);
            BeginDrag();
            return;
        }

        // rubber-band selection, scrolling when the pointer leaves the top or bottom edge
        var local = e.GetPosition(this);
        if (local.Y < 12) SetVerticalOffset(offsetY - (12 - local.Y));
        else if (local.Y > viewport.Height - 12) SetVerticalOffset(offsetY + (local.Y - (viewport.Height - 12)));
        p = ToContent(e);

        var r = new Rect(new Point(Math.Min(downPoint.X, p.X), Math.Min(downPoint.Y, p.Y)),
                         new Point(Math.Max(downPoint.X, p.X), Math.Max(downPoint.Y, p.Y)));
        rubber = r;
        var ids = new HashSet<int>(rubberBase);
        var (start, end) = PositionsIn(r.Top, r.Bottom);
        for (int pos = start; pos < end; pos++)
            if (RectFor(pos).IntersectsWith(r)) ids.Add(lib.Visible[pos]);
        if (!ids.SetEquals(lib.Selection)) lib.SetSelectionFromRubberBand(ids);
        InvalidateVisual();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (collapseOnUp && downId is { } id && !dragStarted) lib.Click(id, false, false);
        rubber = null; collapseOnUp = false; dragStarted = false; downId = null;
        if (IsMouseCaptured) ReleaseMouseCapture();
        InvalidateVisual();
    }

    // MARK: Drag out (always a copy — never moves originals)

    private void BeginDrag()
    {
        var ids = lib.TargetIds;
        if (ids.Count == 0) return;
        var files = ids.SelectMany(i => Library.FilesToTransfer(lib.Photos[i])).Where(File.Exists).ToArray();
        if (files.Length == 0) return;

        var data = new DataObject();
        data.SetData(DataFormats.FileDrop, files);
        lib.DragIds = ids.ToList();
        if (IsMouseCaptured) ReleaseMouseCapture();
        try
        {
            // Dropped somewhere that took the files (Explorer, an editor): counts as copying them out.
            if (DragDrop.DoDragDrop(this, data, DragDropEffects.Copy) != DragDropEffects.None) lib.ReportCopied();
        }
        finally
        {
            lib.DragIds = new List<int>();
            downId = null; dragStarted = false; collapseOnUp = false;
        }
    }

    // MARK: Context menu

    protected override void OnMouseRightButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseRightButtonDown(e);
        Focus();
        if (PosAt(ToContent(e)) is not { } pos) return;
        int id = lib.Visible[pos];
        if (!lib.Selection.Contains(id)) lib.Click(id, false, false);
        BuildMenu().IsOpen = true;
        e.Handled = true;
    }

    private ContextMenu BuildMenu()
    {
        var menu = new ContextMenu { PlacementTarget = this, Placement = PlacementMode.MousePoint };

        var labelItem = new MenuItem { Header = "Label" };
        foreach (var label in ColorLabels.All)
        {
            var item = new MenuItem
            {
                Header = $"{label.DisplayName()}   ({(int)label})",
                Icon = new Ellipse { Width = 11, Height = 11, Fill = Theme.LabelBrush(label) },
            };
            var captured = label;
            item.Click += (_, _) => lib.SetLabel(captured, toggle: false);
            labelItem.Items.Add(item);
        }
        labelItem.Items.Add(new Separator());
        var clear = new MenuItem { Header = "Clear Label   (0)" };
        clear.Click += (_, _) => lib.SetLabel(null, toggle: false);
        labelItem.Items.Add(clear);
        menu.Items.Add(labelItem);

        menu.Items.Add(Item("Reject / Un-reject   (X)", () => lib.ToggleReject()));
        menu.Items.Add(new Separator());
        menu.Items.Add(Item("Copy to Folder…", () => ExportRequested?.Invoke()));
        menu.Items.Add(Item("Show in Explorer", () => Shell.Reveal(lib.TargetIds.Select(i => lib.Photos[i].Path))));
        menu.Items.Add(Item("Open in Default App", () =>
        {
            foreach (var id in lib.TargetIds.Take(10)) Shell.OpenWithDefaultApp(lib.Photos[id].Path);
        }));
        menu.Items.Add(new Separator());
        menu.Items.Add(Item("Delete from Disk…", () => DeleteRequested?.Invoke()));
        return menu;
    }

    private static MenuItem Item(string header, Action action)
    {
        var item = new MenuItem { Header = header };
        item.Click += (_, _) => action();
        return item;
    }
}
