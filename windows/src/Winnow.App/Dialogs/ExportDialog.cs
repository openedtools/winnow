using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;
using Winnow.App.Controls;
using Winnow.App.Imaging;
using Winnow.App.Services;
using Winnow.Core;
using Path = System.IO.Path;

namespace Winnow.App.Dialogs;

/// <summary>"Copy to Folder": copies the selected (or all shown) photos somewhere else — verified, never overwriting,
/// originals untouched, either as shot or as a JPG of each at a chosen size. When every original copied cleanly it offers
/// to clear the rest off the card; after making JPGs it never does.</summary>
public sealed class ExportDialog : DialogBase
{
    private readonly Library lib;
    private readonly AppSettings settings;
    private readonly ExportJob job = new(new JpegRenderer());
    private readonly ExportJob.Options options = new();

    private bool selectedOnly;
    private string? destination;
    private List<Photo> exported = new();
    private List<Photo> cleanup = new();

    private readonly TextBlock scopeSummary = new() { FontSize = 12.5, Foreground = Theme.Secondary, Margin = new Thickness(0, 8, 0, 0) };
    private readonly TextBlock destinationText = new() { FontSize = 12.5, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBox subfolder = new() { Padding = new Thickness(6, 4, 6, 4), VerticalContentAlignment = VerticalAlignment.Center };
    private Chip? copyButton;
    private ProgressBar? bar;
    private TextBlock? progressText;

    private ExportDialog(Window? owner, Library lib, AppSettings settings) : base(owner, "Copy to Folder", 480)
    {
        this.lib = lib;
        this.settings = settings;
        selectedOnly = lib.SelectionCount > 1;
        Closing += (_, e) => { if (job.State == ExportJob.JobState.Running) e.Cancel = true; };
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Escape && job.State != ExportJob.JobState.Running)
            {
                e.Handled = true;
                DialogResult = false;
            }
        };

        job.Changed += () => Dispatcher.BeginInvoke(UpdateProgress);
        job.Finished += () => Dispatcher.BeginInvoke(() =>
        {
            ShowSummary();
            if (job.Copied + job.Skipped > 0) lib.ReportCopied();
        });
        ShowSetup();
    }

    /// <summary>Shows the dialog; if the user then asks to clear leftovers off the card, runs the delete flow.</summary>
    public static void Run(Window? owner, Library lib, AppSettings settings)
    {
        if (lib.VisibleCount == 0) return;
        var dialog = new ExportDialog(owner, lib, settings);
        dialog.ShowDialog();
        if (dialog.cleanup.Count > 0)
        {
            var name = Path.GetFileName((dialog.job.Destination ?? "").TrimEnd('\\', '/'));
            DeleteFlow.ConfirmAndDelete(owner, lib, dialog.cleanup,
                $"These weren’t copied and have no label or rating. The {dialog.exported.Count} you copied are safe in “{(name.Length > 0 ? name : "the destination")}”.");
        }
    }

    private List<Photo> Photos => lib.PhotosForExport(selectedOnly);

    // MARK: Setup

    private void ShowSetup()
    {
        Body.Children.Clear();
        Body.Children.Add(Heading("Copy to Folder"));

        var scope = new StackPanel { Orientation = Orientation.Horizontal };
        var selected = new Chip(7) { Padding = new Thickness(14, 6, 14, 6) };
        selected.Label($"Selected ({lib.SelectionCount})", 12.5);
        var shown = new Chip(7) { Padding = new Thickness(14, 6, 14, 6), Margin = new Thickness(6, 0, 0, 0) };
        shown.Label($"All shown ({lib.VisibleCount})", 12.5);
        selected.IsEnabled = lib.SelectionCount > 0;

        var asShot = new Chip(7) { Padding = new Thickness(14, 6, 14, 6) };
        var asShotText = asShot.Label("RAW files", 12.5);
        var asJpeg = new Chip(7) { Padding = new Thickness(14, 6, 14, 6), Margin = new Thickness(6, 0, 0, 0) };
        asJpeg.Label("JPG", 12.5);
        var sizes = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
        var formatDetail = Paragraph("", size: 12.5, bottom: 0);
        formatDetail.Margin = new Thickness(0, 8, 0, 0);
        var rawNote = Paragraph(CopyFormat.RawNote, size: 12.5, bottom: 0);
        rawNote.Margin = new Thickness(0, 6, 0, 0);
        var companions = new CheckBox { Content = "Include paired JPEGs", IsChecked = options.IncludeCompanions, Margin = new Thickness(0, 8, 0, 0), Foreground = Theme.Primary };

        void Refresh()
        {
            selected.Active = selectedOnly;
            shown.Active = !selectedOnly;
            var photos = Photos;
            bool jpeg = settings.CopyAsJpeg, hasRaw = photos.Any(p => p.IsRaw);
            // The size on disk is the originals'; nobody knows a JPG's before it is made.
            scopeSummary.Text = Format.Plural(photos.Count, "photo") + (jpeg ? "" : $" · {Format.Bytes(photos.Sum(p => p.FileSize))}");
            asShotText.Text = hasRaw ? "RAW files" : "Original files";
            asShot.Active = !jpeg;
            asJpeg.Active = jpeg;
            sizes.Visibility = jpeg ? Visibility.Visible : Visibility.Collapsed;
            foreach (Chip chip in sizes.Children) chip.Active = (int)chip.Tag == settings.CopyJpegEdge;
            formatDetail.Text = jpeg ? CopyFormat.EdgeDetail(settings.CopyJpegEdge) : "Exactly as shot, for editing later.";
            rawNote.Visibility = jpeg && hasRaw ? Visibility.Visible : Visibility.Collapsed;
            companions.Visibility = jpeg ? Visibility.Collapsed : Visibility.Visible;
            if (copyButton is not null)
            {
                copyButton.IsEnabled = destination is not null && photos.Count > 0;
                (copyButton.Row.Children[0] as TextBlock)!.Text = $"Copy {Format.Plural(photos.Count, "Photo")}";
            }
        }
        selected.Click += () => { selectedOnly = true; Refresh(); };
        shown.Click += () => { selectedOnly = false; Refresh(); };
        scope.Children.Add(selected);
        scope.Children.Add(shown);
        Body.Children.Add(scope);
        Body.Children.Add(scopeSummary);

        asShot.Click += () => { settings.CopyAsJpeg = false; Refresh(); };
        asJpeg.Click += () => { settings.CopyAsJpeg = true; Refresh(); };
        foreach (var edge in CopyFormat.Edges)
        {
            var chip = new Chip(7) { Padding = new Thickness(12, 5, 12, 5), Margin = new Thickness(0, 0, 6, 0), Tag = edge };
            chip.Label(CopyFormat.EdgeName(edge), 12.5);
            chip.Click += () => { settings.CopyJpegEdge = edge; Refresh(); };
            sizes.Children.Add(chip);
        }
        Body.Children.Add(new TextBlock { Text = "Copy as", FontSize = 13, FontWeight = FontWeights.Medium, Margin = new Thickness(0, 18, 0, 6) });
        Body.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Children = { asShot, asJpeg } });
        Body.Children.Add(sizes);
        Body.Children.Add(formatDetail);
        Body.Children.Add(rawNote);

        Body.Children.Add(new TextBlock { Text = "Destination", FontSize = 13, FontWeight = FontWeights.Medium, Margin = new Thickness(0, 18, 0, 6) });
        var dest = new Grid();
        dest.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        dest.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        destinationText.Text = destination ?? "Choose a folder…";
        destinationText.Foreground = destination is null ? Theme.Secondary : Theme.Primary;
        var choose = Button("Choose…", () =>
        {
            var dialog = new OpenFolderDialog { Title = "Where should the copies go?" };
            if (dialog.ShowDialog(this) == true)
            {
                destination = dialog.FolderName;
                destinationText.Text = destination;
                destinationText.Foreground = Theme.Primary;
                Refresh();
            }
        });
        Grid.SetColumn(choose, 1);
        dest.Children.Add(new Border
        {
            Background = Theme.Tile, CornerRadius = new CornerRadius(8), Padding = new Thickness(10, 8, 10, 8), Child = destinationText,
        });
        dest.Children.Add(choose);
        Body.Children.Add(dest);

        var sub = new Grid { Margin = new Thickness(0, 10, 0, 0) };
        sub.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
        sub.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sub.Children.Add(new TextBlock { Text = "New subfolder", Foreground = Theme.Secondary, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(subfolder, 1);
        subfolder.ToolTip = "optional";
        sub.Children.Add(subfolder);
        Body.Children.Add(sub);

        var sidecars = new CheckBox { Content = "Include XMP sidecars (labels & ratings travel with the files)", IsChecked = options.IncludeSidecars, Margin = new Thickness(0, 16, 0, 0), Foreground = Theme.Primary };
        sidecars.Click += (_, _) => options.IncludeSidecars = sidecars.IsChecked == true;
        companions.Click += (_, _) => options.IncludeCompanions = companions.IsChecked == true;
        Body.Children.Add(sidecars);
        Body.Children.Add(companions);

        Body.Children.Add(new TextBlock
        {
            Text = "Originals are never moved or changed — this only makes copies.",
            FontSize = 11.5, Foreground = Theme.Secondary, Margin = new Thickness(0, 14, 0, 0),
        });

        copyButton = Button("Copy", StartCopy, primary: true);
        Body.Children.Add(ButtonRow(Button("Cancel", () => DialogResult = false), copyButton));
        Refresh();
    }

    private string? FinalFolder()
    {
        if (destination is null) return null;
        var name = subfolder.Text.Trim();
        foreach (var c in Path.GetInvalidFileNameChars()) name = name.Replace(c, '-');
        return name.Length == 0 ? destination : Path.Combine(destination, name);
    }

    private void StartCopy()
    {
        if (FinalFolder() is not { } folder) return;
        var photos = Photos;
        if (photos.Count == 0) return;
        options.EmbedMarks = options.IncludeSidecars;
        options.Format = CopyFormat.From(settings.CopyAsJpeg, settings.CopyJpegEdge);
        exported = photos;
        ShowRunning();
        _ = job.StartAsync(photos, folder, options);
    }

    // MARK: Running

    private void ShowRunning()
    {
        Body.Children.Clear();
        Body.Children.Add(Heading("Copy to Folder"));
        bar = new ProgressBar { Height = 8, Minimum = 0, Maximum = 1, Foreground = Theme.Accent };
        progressText = new TextBlock { FontSize = 12.5, Foreground = Theme.Secondary, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 10, 0, 0) };
        Body.Children.Add(bar);
        Body.Children.Add(progressText);
        Body.Children.Add(ButtonRow(Button("Stop", job.Cancel)));
        UpdateProgress();
    }

    private void UpdateProgress()
    {
        if (bar is null || progressText is null || job.State != ExportJob.JobState.Running) return;
        bar.Value = job.Progress;
        progressText.Text = $"{(job.MadeJpegs ? "Making JPG" : "Copying")} {Math.Min(job.Done + 1, job.Total)} of {job.Total}  ·  {job.CurrentName}";
    }

    // MARK: Done

    private void ShowSummary()
    {
        Body.Children.Clear();
        Body.Children.Add(Heading("Copy to Folder"));

        bool stopped = job.State == ExportJob.JobState.Cancelled || job.StopReason is not null;
        Body.Children.Add(new TextBlock
        {
            Text = (stopped ? "⏸  Stopped" : "✓  Done"), FontSize = 15, FontWeight = FontWeights.SemiBold,
            Foreground = stopped ? Theme.LabelBrush(ColorLabel.Orange) : Theme.LabelBrush(ColorLabel.Green), Margin = new Thickness(0, 0, 0, 8),
        });
        var line = job.MadeJpegs ? $"{Format.Plural(job.Copied, "JPG")} made" : $"{job.Copied} copied";
        if (job.Skipped > 0) line += $" · {job.Skipped} already there";
        if (job.Failures.Count > 0) line += $" · {job.Failures.Count} failed";
        if (job.StopReason is { } reason)
            Body.Children.Add(new TextBlock { Text = reason, FontSize = 13, Foreground = Theme.Primary, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) });
        Body.Children.Add(new TextBlock { Text = line, FontSize = 13, Foreground = Theme.Primary, Margin = new Thickness(0, 0, 0, 8) });
        if (job.SmallerNote is { } smaller) Body.Children.Add(Paragraph(smaller, size: 12.5, bottom: 8));
        if (job.MadeJpegs && job.Copied + job.Skipped > 0)
            Body.Children.Add(Paragraph("JPGs are not a backup. Keep your original files.", size: 12.5, bottom: 8));
        if (stopped && job.Done < job.Total)
            Body.Children.Add(new TextBlock
            {
                Text = $"{job.Total - job.Done} not {(job.MadeJpegs ? "made" : "copied")} yet. Every photo in the destination is complete; nothing was left half-written. Run the copy again to finish: photos already there are skipped.",
                FontSize = 12.5, Foreground = Theme.Secondary, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8),
            });

        if (job.Failures.Count > 0)
        {
            Body.Children.Add(new ScrollViewer
            {
                MaxHeight = 90, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = new TextBlock { Text = string.Join("\n", job.Failures), FontSize = 11.5, Foreground = Theme.Danger, TextWrapping = TextWrapping.Wrap },
            });
        }

        OfferCleanup();

        var buttons = new List<UIElement>();
        if (job.Destination is { } dest && Directory.Exists(dest))
            buttons.Add(Button("Show in Explorer", () => Shell.OpenFolder(dest)));
        buttons.Add(Button("Done", () => { cleanup.Clear(); DialogResult = true; }, primary: true));
        Body.Children.Add(ButtonRow(buttons.ToArray()));
    }

    /// <summary>Offered only when every photo copied cleanly: the keepers are safe, so the photos
    /// you never labeled can be cleared off the card.</summary>
    private void OfferCleanup()
    {
        bool ok = job.AllSafe && exported.Count > 0;
        var leftovers = ok ? CardCleaner.Leftovers(lib.Photos, exported) : new List<Photo>();
        if (leftovers.Count == 0) return;

        var size = Format.Bytes(leftovers.Sum(p => p.FileSize));
        var panel = new StackPanel { Margin = new Thickness(0, 12, 0, 0) };
        panel.Children.Add(new Border { Height = 1, Background = Theme.Hairline, Margin = new Thickness(0, 0, 0, 12) });
        panel.Children.Add(new TextBlock { Text = "Free up space on the card", FontSize = 13, FontWeight = FontWeights.SemiBold });
        panel.Children.Add(new TextBlock
        {
            Text = $"{Format.Plural(leftovers.Count, "other photo")} ({size}) weren’t copied and have no label or rating. "
                 + $"Your {exported.Count} copied {(exported.Count == 1 ? "photo is" : "photos are")} safe in the destination.",
            FontSize = 12.5, Foreground = Theme.Secondary, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 8),
        });
        var delete = Button("Delete Them from the Card…", () => { cleanup = leftovers; DialogResult = true; }, danger: true);
        delete.Margin = new Thickness(0);
        delete.HorizontalAlignment = HorizontalAlignment.Left;
        panel.Children.Add(delete);
        Body.Children.Add(panel);
    }
}
