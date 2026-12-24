using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Winnow.App.Imaging;
using Winnow.Core;

namespace Winnow.App.Controls;

/// <summary>The other shots of the same moment, under the big photo: click one to see it, then keep the best and reject
/// the rest. Mirrors BurstStrip.swift.</summary>
public sealed class BurstStrip : Border
{
    public const double StripHeight = 104;
    /// <summary>Shots shown on each side of the current one. A timelapse is one long burst: showing all of it would hold
    /// thousands of pictures in memory.</summary>
    private const int Reach = 40;

    private readonly Library lib;
    private readonly ImagePipeline pipeline;
    private readonly TextBlock counter = new() { FontSize = 11, Foreground = Theme.Secondary, VerticalAlignment = VerticalAlignment.Center };
    private readonly Chip keep = new() { Active = true, ToolTip = "Reject the shots of this burst you haven't marked (K)", HorizontalAlignment = HorizontalAlignment.Right };
    private readonly TextBlock keepText;
    private readonly Chip rejectAll = new() { Active = true, ActiveForeground = Theme.Danger, ToolTip = "Reject every shot of this burst you haven't marked (Shift+X)", Margin = new Thickness(0, 0, 8, 0) };
    private readonly TextBlock rejectAllText;
    private readonly StackPanel shots = new() { Orientation = Orientation.Horizontal };
    private readonly ScrollViewer scroll;
    private int? current;

    public BurstStrip(Library lib, ImagePipeline pipeline)
    {
        this.lib = lib;
        this.pipeline = pipeline;
        Height = StripHeight;
        Background = Theme.Bar;
        Padding = new Thickness(14, 8, 14, 8);
        keepText = keep.Label("", 12.5);
        keep.Click += () => { if (lib.CursorId is { } id) lib.KeepFromBurst(id); };

        rejectAllText = rejectAll.Label("", 12.5);
        rejectAll.Click += () => { if (lib.CursorId is { } id) lib.RejectBurst(id); };

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(rejectAll);
        buttons.Children.Add(keep);
        var header = new Grid { Height = 28, Margin = new Thickness(0, 0, 0, 8) };
        header.Children.Add(counter);
        header.Children.Add(buttons);

        scroll = new ScrollViewer
        {
            Content = shots, Focusable = false,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        scroll.PreviewMouseWheel += (_, e) => { scroll.ScrollToHorizontalOffset(scroll.HorizontalOffset - e.Delta); e.Handled = true; };

        var column = new DockPanel { MaxWidth = 700 };
        DockPanel.SetDock(header, Dock.Top);
        column.Children.Add(header);
        column.Children.Add(scroll);
        Child = column;
    }

    /// <summary>Call whenever the current photo, its burst or a mark changes.</summary>
    public void Sync(IReadOnlyList<int> burst)
    {
        if (burst.Count == 0 || lib.CursorId is not { } id) { shots.Children.Clear(); current = null; return; }

        int place = 0;
        while (place < burst.Count && burst[place] != id) place++;
        int start = Math.Max(0, place - Reach);
        var photos = burst.Skip(start).Take(place + Reach + 1 - start).Select(i => lib.Photos[i]).ToList();
        var old = shots.Children.Cast<BurstShot>().ToList();
        bool changed = !old.Select(s => s.Photo).SequenceEqual(photos);
        if (changed)
        {
            var known = old.ToDictionary(s => s.Photo);
            shots.Children.Clear();
            foreach (var photo in photos)
                shots.Children.Add(known.GetValueOrDefault(photo) ?? new BurstShot(photo, pipeline, () => lib.SetSelection(new[] { photo.Id }, photo.Id)));
        }
        foreach (BurstShot shot in shots.Children) shot.Update(shot.Photo.Id == id);

        int at = place - start, others = lib.Rejectable(id).Count, all = lib.UnmarkedInBurst(id).Count;
        counter.Text = $"{place + 1} of {burst.Count} in this burst";
        keepText.Text = $"Keep This, Reject {others}";
        rejectAllText.Text = all < burst.Count ? $"Reject {all} Unmarked" : $"Reject All {all}";
        // With this shot marked to keep, it would do the same as the button beside it.
        rejectAll.Visibility = all != others ? Visibility.Visible : Visibility.Collapsed;
        // Its place stays when there is nothing left to reject, so the strip never jumps.
        keep.Visibility = others > 0 ? Visibility.Visible : Visibility.Hidden;

        if (!changed && current == id) return;
        current = id;
        // Once laid out, bring the current shot to the middle.
        Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () =>
            scroll.ScrollToHorizontalOffset(at * BurstShot.Step + BurstShot.ShotWidth / 2 - scroll.ViewportWidth / 2));
    }
}

/// <summary>One small picture in the strip, with its marks.</summary>
internal sealed class BurstShot : FrameworkElement
{
    public const double ShotWidth = 66, ShotHeight = 46, Step = ShotWidth + 6;
    private static readonly Pen Ring = MakeRing();

    private readonly Action choose;
    private BitmapSource? image;
    private bool current;
    private MarkState marks;

    public Photo Photo { get; }

    public BurstShot(Photo photo, ImagePipeline pipeline, Action choose)
    {
        Photo = photo;
        this.choose = choose;
        Width = ShotWidth;
        Height = ShotHeight;
        Margin = new Thickness(0, 0, Step - ShotWidth, 0);
        Focusable = false;
        Cursor = Cursors.Hand;
        ToolTip = photo.Name;
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
        image = pipeline.CachedThumbnail(photo);
        if (image is null)
            pipeline.LoadThumbnailImage(photo, Priority.Visible, img => Dispatcher.BeginInvoke(() => { image = img; InvalidateVisual(); }));
    }

    public void Update(bool isCurrent)
    {
        if (current == isCurrent && marks == Photo.MarkState) return;
        current = isCurrent;
        marks = Photo.MarkState;
        InvalidateVisual();
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        e.Handled = true;
        choose();
    }

    protected override void OnRender(DrawingContext dc)
    {
        var box = new Rect(0, 0, ShotWidth, ShotHeight);
        dc.PushClip(new RectangleGeometry(box, 6, 6));
        dc.DrawRectangle(Theme.Placeholder, null, box);
        if (Photo.Rejected) dc.PushOpacity(0.35);
        if (image is { } img)
        {
            // Fills the box, cut at the edges.
            double scale = Math.Max(box.Width / img.PixelWidth, box.Height / img.PixelHeight);
            double w = img.PixelWidth * scale, h = img.PixelHeight * scale;
            dc.DrawImage(img, new Rect((box.Width - w) / 2, (box.Height - h) / 2, w, h));
        }
        if (Photo.Rejected) dc.Pop();
        if (Photo.Label is { } label) dc.DrawRectangle(Theme.LabelBrush(label), null, new Rect(0, box.Height - 5, box.Width, 5));
        if (Photo.Rejected)
        {
            var middle = new Point(box.Right - 9, 9);
            dc.DrawEllipse(Theme.Danger, null, middle, 6.5, 6.5);
            dc.DrawLine(Theme.BadgeX, middle + new Vector(-2.5, -2.5), middle + new Vector(2.5, 2.5));
            dc.DrawLine(Theme.BadgeX, middle + new Vector(2.5, -2.5), middle + new Vector(-2.5, 2.5));
        }
        else if (Photo.Rating > 0)
        {
            var stars = Theme.Text($"{Photo.Rating}★", 10, Theme.Star, VisualTreeHelper.GetDpi(this).PixelsPerDip, FontWeights.Bold);
            dc.DrawRoundedRectangle(Theme.HudBackground, null, new Rect(box.Right - stars.Width - 7, 2, stars.Width + 5, stars.Height + 1), 3, 3);
            dc.DrawText(stars, new Point(box.Right - stars.Width - 4.5, 2.5));
        }
        dc.Pop();
        if (current) dc.DrawRoundedRectangle(null, Ring, new Rect(1, 1, box.Width - 2, box.Height - 2), 5, 5);
    }

    private static Pen MakeRing()
    {
        var pen = new Pen(Theme.White, 2);
        pen.Freeze();
        return pen;
    }
}
