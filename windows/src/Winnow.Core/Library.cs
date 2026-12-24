using System.ComponentModel;
using System.Runtime.CompilerServices;

namespace Winnow.Core;

/// <summary>The brain of the app: the open folder's photos, what's visible (filter + sort), the selection and
/// cursor, labeling with undo, and the background work that fills in thumbnails and metadata.
/// Everything except <see cref="OpenAsync"/>'s folder scan runs on the UI thread; background results are
/// marshalled back through <see cref="IUiContext"/>.
///
/// The grid view listens to <see cref="Reloaded"/>, <see cref="ItemsChanged"/> and <see cref="SelectionChanged"/>
/// so it can invalidate exactly what changed (no data-binding churn on a 5,000-photo folder); everything else
/// (toolbar, status bar, inspector) binds to the INotifyPropertyChanged properties.</summary>
public sealed class Library : INotifyPropertyChanged
{
    // MARK: Events

    public event PropertyChangedEventHandler? PropertyChanged;
    /// <summary>The visible list was rebuilt (filter, sort, open, delete).</summary>
    public event Action? Reloaded;
    /// <summary>Photos were copied somewhere: Copy to Folder, a sidebar drop or a drag out (for the first-run tips).</summary>
    public event Action? PhotosCopied;
    /// <summary>These photos' cells changed (label, thumbnail arrived).</summary>
    public event Action<IReadOnlyCollection<int>>? ItemsChanged;
    /// <summary>Selection/cursor changed for these photos; bool = scroll the cursor into view.</summary>
    public event Action<IReadOnlyCollection<int>, bool>? SelectionChanged;

    private void Raise([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    private bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }

    // MARK: Observed state

    private string? folderPath; public string? FolderPath { get => folderPath; private set => Set(ref folderPath, value); }
    private bool isScanning; public bool IsScanning { get => isScanning; private set => Set(ref isScanning, value); }
    private ViewMode viewMode; public ViewMode ViewMode { get => viewMode; set => Set(ref viewMode, value); }
    private PhotoFilter filter; public PhotoFilter Filter { get => filter; private set => Set(ref filter, value); }
    private SortKey sort; public SortKey Sort { get => sort; private set => Set(ref sort, value); }
    private int totalCount; public int TotalCount { get => totalCount; private set => Set(ref totalCount, value); }
    private int visibleCount; public int VisibleCount { get => visibleCount; private set => Set(ref visibleCount, value); }
    private int selectionCount; public int SelectionCount { get => selectionCount; private set => Set(ref selectionCount, value); }
    private int? cursorId; public int? CursorId { get => cursorId; private set => Set(ref cursorId, value); }
    /// <summary>Bumped whenever the cursor photo's data changes (labels, metadata) so the inspector refreshes.</summary>
    private int revision; public int Revision { get => revision; private set => Set(ref revision, value); }
    private IReadOnlyDictionary<ColorLabel, int> labelCounts = new Dictionary<ColorLabel, int>();
    public IReadOnlyDictionary<ColorLabel, int> LabelCounts { get => labelCounts; private set { labelCounts = value; Raise(); } }
    /// <summary>Photos per file type ("ARW" → 120), sorted by type, for the type filter.</summary>
    private IReadOnlyDictionary<string, int> typeCounts = new SortedDictionary<string, int>();
    public IReadOnlyDictionary<string, int> TypeCounts { get => typeCounts; private set { typeCounts = value; Raise(); } }
    private int labeledCount; public int LabeledCount { get => labeledCount; private set => Set(ref labeledCount, value); }
    private int unlabeledCount; public int UnlabeledCount { get => unlabeledCount; private set => Set(ref unlabeledCount, value); }
    private int rejectedCount; public int RejectedCount { get => rejectedCount; private set => Set(ref rejectedCount, value); }
    private string? toast; public string? Toast { get => toast; private set => Set(ref toast, value); }
    private bool zoomed; public bool Zoomed { get => zoomed; set => Set(ref zoomed, value); }
    private int thumbsDone; public int ThumbsDone { get => thumbsDone; private set => Set(ref thumbsDone, value); }
    private int metaDone; public int MetaDone { get => metaDone; private set => Set(ref metaDone, value); }
    private ExifDetail? currentExif; public ExifDetail? CurrentExif { get => currentExif; private set => Set(ref currentExif, value); }
    private bool canUndo; public bool CanUndo { get => canUndo; private set => Set(ref canUndo, value); }
    private bool canRedo; public bool CanRedo { get => canRedo; private set => Set(ref canRedo, value); }
    /// <summary>A drag-to-folder copy that is running (or just finished).</summary>
    private ExportJob? copyJob; public ExportJob? CopyJob { get => copyJob; private set => Set(ref copyJob, value); }

    // MARK: Plain state

    public List<Photo> Photos { get; set; } = new();
    private List<int> visible = new();
    private Dictionary<int, int> posByID = new();
    private HashSet<int> selection = new();

    public IReadOnlyList<int> Visible => visible;
    public IReadOnlySet<int> Selection => selection;
    /// <summary>Grid columns, kept current by the grid so up/down arrows know the row width.</summary>
    public int Columns { get; set; } = 1;
    /// <summary>Photos being dragged out of the grid right now (so the sidebar knows what a drop means).</summary>
    public List<int> DragIds { get; set; } = new();
    public bool DeepFallback { get; private set; } = true;

    private int? anchor;
    private int scanGeneration;
    private int thumbsFinished, metaFinished;
    private IDisposable? toastTimer;

    private readonly record struct MarkChange(int Id, MarkState Before, MarkState After);
    /// <summary><c>Kept</c> is the shot that was kept when this step rejected the rest of its burst.</summary>
    private sealed record UndoStep(List<MarkChange> Changes, int? Kept);
    private readonly List<UndoStep> undoStack = new();
    private readonly List<UndoStep> redoStack = new();

    private readonly ILibrarySettings settings;
    private readonly MarkStore marks;
    private readonly SidecarWriter sidecars;
    private readonly IPhotoPipeline pipeline;
    private readonly IUiContext ui;

    public Library(ILibrarySettings settings, MarkStore marks, SidecarWriter sidecars,
                   IPhotoPipeline? pipeline = null, IUiContext? ui = null)
    {
        this.settings = settings;
        this.marks = marks;
        this.sidecars = sidecars;
        this.pipeline = pipeline ?? new NullPipeline();
        this.ui = ui ?? new ImmediateUi();
        sidecars.OnError = message => this.ui.Post(() =>
        {
            // Writes failing because the card was just pulled: the "card removed" notice says it better.
            if (PulledFolder is null || HasFolder) Flash(message, 6);
        });
    }

    public bool HasFolder => FolderPath is not null;
    public bool HasPhotos => Photos.Count > 0;
    public bool AdvanceAfterLabel => settings.AdvanceAfterLabel;

    /// <summary>Status-bar text for the selection: "DSC0001.ARW  ·  24.6 MB", or "3 selected  ·  71.2 MB" in total,
    /// so the size is in view while deciding what to cull.</summary>
    public string SelectionSummary
    {
        get
        {
            if (SelectionCount > 1)
                return $"{SelectionCount} selected  ·  {Format.Bytes(selection.Where(i => i >= 0 && i < Photos.Count).Sum(i => Photos[i].FileSize))}";
            return CurrentPhoto is { } p ? $"{p.Name}  ·  {Format.Bytes(p.FileSize)}" : "";
        }
    }

    public Photo? CurrentPhoto =>CursorId is { } id && id >= 0 && id < Photos.Count ? Photos[id] : null;

    public string FolderTitle
    {
        get
        {
            if (FolderPath is null) return "Winnow";
            var trimmed = FolderPath.TrimEnd('\\', '/');
            var name = Path.GetFileName(trimmed);
            return name.Length > 0 ? name : FolderPath;
        }
    }

    // MARK: Opening folders

    /// <param name="deepFallback">If the folder holds no photos itself, look inside its subfolders
    /// (right for a card root or DCIM; wrong for browsing Home, so the sidebar turns it off).</param>
    /// <returns>Completes once the folder is loaded (or superseded by a newer open).</returns>
    public Task OpenAsync(string path, string? selecting = null, bool deepFallback = true)
    {
        PulledFolder = null; PulledStamp = null; PulledLabel = null;
        openedLabel = null;
        DeepFallback = deepFallback;
        IsScanning = true;
        FolderPath = path;
        int generation = ++scanGeneration;
        bool recursive = settings.IncludeSubfolders;
        sidecars.ResetErrorState();

        var done = new TaskCompletionSource();
        Task.Run(() =>
        {
            List<Photo> found;
            try
            {
                // Label writes a pulled card (or a quit) interrupted, for photos in this folder: written before the
                // scan reads the sidecars, so the card's older ones don't win.
                sidecars.RetryFailed(path);
                var label = UnwrittenSidecar.VolumeLabelOf(path);
                ui.Post(() => { if (generation == scanGeneration) openedLabel = label; });
                found = FolderScanner.Scan(path, recursive, marks);
                // A card root or DCIM folder has no photos of its own — look one level deeper.
                if (found.Count == 0 && !recursive && deepFallback) found = FolderScanner.Scan(path, true, marks);
            }
            catch (Exception e)
            {
                ui.Post(() =>
                {
                    if (generation == scanGeneration) { IsScanning = false; Flash($"Couldn't read that folder: {e.Message}", 5); }
                    done.TrySetResult();
                });
                return;
            }
            ui.Post(() =>
            {
                try
                {
                    if (generation == scanGeneration) Load(found, selecting);
                    done.TrySetResult();
                }
                catch (Exception e) { done.TrySetException(e); }
            });
        });
        return done.Task;
    }

    public Task ReloadAsync() => FolderPath is { } path ? OpenAsync(path, deepFallback: DeepFallback) : Task.CompletedTask;

    public void CloseFolder()
    {
        scanGeneration++;
        pipeline.Reset();
        Photos = new();
        undoStack.Clear(); redoStack.Clear();   // undo steps name photos by their place in the list
        UpdateUndoFlags();
        FolderPath = null;
        IsScanning = false;
        Filter = default;
        ViewMode = ViewMode.Grid;
        Zoomed = false;
        Recount();
        RebuildVisible(preserveCursor: false);
        SetSelection(Array.Empty<int>(), null, scroll: false);
    }

    /// <summary>If the open folder was moved, renamed or deleted outside Winnow (or its card was pulled), close it
    /// and say why, instead of leaving photos on screen that no longer exist. Returns true if it closed.</summary>
    public bool CloseIfFolderGone()
    {
        if (FolderPath is not { } path || Directory.Exists(path)) return false;
        var name = FolderTitle;
        CloseFolder();
        Flash($"“{name}” was moved or deleted outside Winnow, so it was closed.", 5);
        return true;
    }

    // MARK: Cards pulled and put back

    /// <summary>The folder closed because its card was removed, and the photo the cursor was on. Opened again when the
    /// same card comes back, unless another folder was opened in the meantime.</summary>
    public string? PulledFolder { get; private set; }
    public string? PulledCursorName { get; private set; }
    /// <summary>One photo from the pulled folder, to recognise the card when something arrives at the same path.</summary>
    public PhotoStamp? PulledStamp { get; private set; }
    /// <summary>The pulled card's name, read while it was in: a card back under a new drive letter must match it.</summary>
    public string? PulledLabel { get; private set; }
    private string? openedLabel;

    /// <summary>A card or drive went away (ejected or pulled). Closes the open folder at once if it was on it, instead
    /// of leaving photos on screen whose labels can no longer be written. The labels are already in Winnow's record.</summary>
    public bool VolumeRemoved(string root)
    {
        if (FolderPath is not { } path || !IsInside(path, root)) return false;
        var cursorName = CurrentPhoto?.Name;
        var reference = CurrentPhoto ?? Photos.FirstOrDefault();
        marks.Flush();
        sidecars.Flush();                   // anything still queued fails now and is kept for the card's return
        CloseFolder();
        PulledFolder = path;
        PulledCursorName = cursorName;
        PulledStamp = reference?.Stamp;
        PulledLabel = openedLabel;
        Flash($"“{VolumeName(root)}” was removed, so its photos were closed. Your labels are saved. Put it back in to carry on.", 8);
        return true;
    }

    /// <summary>A card or drive appeared. Finishes label writes the pull interrupted and, if it is the card whose
    /// photos were closed, opens them again where you were. The card is checked by one of its photos (same size and
    /// modified time), not just its drive letter. The disk work runs off the UI thread, and the folder reopens only
    /// after the label writes finished, so the scan reads the new sidecars.</summary>
    public async Task VolumeArrived(string root)
    {
        var target = PulledFolder; var stamp = PulledStamp;
        var reopen = await Task.Run(() =>
        {
            sidecars.RetryFailed(root);
            if (target is null || stamp is null) return null;
            // The same place on this drive: itself, or the same folder under a new drive letter.
            string? place = null;
            if (IsInside(target, root) && stamp.IsPresent) place = target;
            // A new letter only for the same card: same name (a backup drive holding a copy has another) and photo.
            else if (PhotoStamp.IsDriveRoot(root) && PulledLabel is { } label
                     && UnwrittenSidecar.VolumeLabelOf(root) == label && stamp.OnDrive(root).IsPresent)
                place = System.IO.Path.Combine(root, PhotoStamp.PathOnDrive(target));
            return place is not null && Directory.Exists(place) ? place : null;
        });
        if (reopen is null || PulledFolder != target || HasFolder) return;
        var task = OpenAsync(reopen, PulledCursorName);
        Flash($"“{VolumeName(root)}” is back, so its photos are open again.", 4);
        await task;
    }

    public static bool IsInside(string path, string root)
    {
        var full = System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(path));
        var r = System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(root));
        return full.Equals(r, StringComparison.OrdinalIgnoreCase)
            || full.StartsWith(r + System.IO.Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)
            || (r.EndsWith(System.IO.Path.DirectorySeparatorChar) && full.StartsWith(r, StringComparison.OrdinalIgnoreCase));
    }

    private static string VolumeName(string root)
    {
        var trimmed = System.IO.Path.TrimEndingDirectorySeparator(root);
        var name = System.IO.Path.GetFileName(trimmed);
        return string.IsNullOrEmpty(name) ? trimmed : name;        // "E:" for a drive root
    }

    /// <summary>Installs a freshly scanned photo list and starts the background thumbnail/metadata work.
    /// <see cref="OpenAsync"/> calls this; tests call it directly.</summary>
    public void Load(List<Photo> found, string? selecting = null)
    {
        pipeline.Reset();
        Photos = found;
        undoStack.Clear(); redoStack.Clear();
        UpdateUndoFlags();
        thumbsFinished = 0; ThumbsDone = 0;
        metaFinished = 0; MetaDone = 0;
        Zoomed = false;
        ViewMode = ViewMode.Grid;
        selection = new(); anchor = null; CursorId = null;
        Recount();
        RebuildVisible(preserveCursor: false);

        int? start = visible.Count > 0 ? visible[0] : null;
        if (selecting is not null && found.FirstOrDefault(p => p.Name == selecting) is { } match) start = match.Id;
        if (start is { } s) { anchor = s; SetSelection(new[] { s }, s); }
        else SetSelection(Array.Empty<int>(), null, scroll: false);
        IsScanning = false;
        StartBackgroundWork();
    }

    private void StartBackgroundWork()
    {
        int generation = scanGeneration;
        // Cache the whole folder at background priority; anything on screen jumps the queue.
        foreach (var id in visible.ToArray())
        {
            var photo = Photos[id];
            pipeline.LoadThumbnail(photo, Priority.Background, _ =>
            {
                // The thumbnail job read the capture time and size in the same pass over the RAW. Only a photo it
                // couldn't read (or an old cache file) needs a separate metadata read.
                var meta = pipeline.CachedMeta(photo);
                ui.Post(() =>
                {
                    if (generation != scanGeneration) return;
                    thumbsFinished++;
                    if (thumbsFinished % 8 == 0 || thumbsFinished == TotalCount) ThumbsDone = thumbsFinished;
                    if (IsCurrent(photo)) ItemsChanged?.Invoke(new[] { photo.Id });
                    if (meta is not null) ApplyMeta(photo, meta, generation);
                });
                if (meta is null)
                    pipeline.LoadMeta(photo, Priority.Background, read => ui.Post(() => ApplyMeta(photo, read, generation)));
            });
        }
    }

    private void ApplyMeta(Photo photo, PhotoMeta? meta, int generation)
    {
        if (generation != scanGeneration || !IsCurrent(photo)) return;
        if (meta is { } m)
        {
            photo.Captured = m.Captured;
            photo.PixelSize = m.Size;
        }
        metaFinished++;
        if (metaFinished % 16 == 0 || metaFinished == TotalCount) MetaDone = metaFinished;
        if (photo.Id == CursorId) Revision++;
        if (metaFinished == TotalCount && Sort == SortKey.CaptureTime)
            RebuildVisible(preserveCursor: true, scroll: false);
    }

    private bool IsCurrent(Photo photo) => photo.Id >= 0 && photo.Id < Photos.Count && ReferenceEquals(Photos[photo.Id], photo);

    // MARK: Visible list (filter + sort)

    public void SetFilter(PhotoFilter value)
    {
        if (value == Filter) return;
        Filter = value;
        RebuildVisible(preserveCursor: true);
    }

    public void SetSort(SortKey key)
    {
        Sort = key;
        RebuildVisible(preserveCursor: true);
    }

    public void RebuildVisible(bool preserveCursor, bool scroll = true)
    {
        int? oldPos = CursorId is { } oc && posByID.TryGetValue(oc, out var op) ? op : null;
        var before = visible;

        IEnumerable<int> ids = Enumerable.Range(0, Photos.Count).Where(i => Filter.Matches(Photos[i]));
        ids = Sort switch
        {
            SortKey.CaptureTime => ids.OrderBy(i => Photos[i].SortDate).ThenBy(i => Photos[i].Name, NaturalComparer.Instance),
            SortKey.Modified => ids.OrderBy(i => Photos[i].Modified),
            SortKey.FileSize => ids.OrderByDescending(i => Photos[i].FileSize),    // biggest first; stable, so ties keep name order
            _ => ids,
        };
        visible = ids.ToList();
        posByID = new Dictionary<int, int>(visible.Count);
        for (int i = 0; i < visible.Count; i++) posByID[visible[i]] = i;
        VisibleCount = visible.Count;

        var kept = selection.Where(posByID.ContainsKey).ToHashSet();
        int? cursor = CursorId;
        if (cursor is { } c && !posByID.ContainsKey(c))
        {
            // The cursor photo was filtered out: land on the next one after it that is still shown. Its old position
            // won't do: photos before it may have gone too, when several were marked at once.
            int next = oldPos is { } from ? before.FindIndex(from, posByID.ContainsKey) : -1;
            cursor = next >= 0 ? before[next] : visible.Count == 0 ? null : visible[Math.Min(oldPos ?? 0, visible.Count - 1)];
            selection = cursor is { } nc ? new HashSet<int> { nc } : new HashSet<int>();
        }
        else if (!preserveCursor && cursor is null)
        {
            cursor = visible.Count > 0 ? visible[0] : null;
            selection = cursor is { } nc ? new HashSet<int> { nc } : new HashSet<int>();
        }
        else
        {
            selection = kept;
        }
        if (cursor != CursorId) { CursorId = cursor; CursorChanged(); }
        SelectionCount = selection.Count;
        Reloaded?.Invoke();
        if (CursorId is { } cur) SelectionChanged?.Invoke(new[] { cur }, scroll);
    }

    public void Recount()
    {
        var counts = new Dictionary<ColorLabel, int>();
        var types = new SortedDictionary<string, int>(StringComparer.Ordinal);
        int labeled = 0, rejected = 0;
        foreach (var p in Photos)
        {
            if (p.Label is { } l) { counts[l] = counts.GetValueOrDefault(l) + 1; labeled++; }
            if (p.Rejected) rejected++;
            var t = PhotoFilter.TypeOf(p);
            types[t] = types.GetValueOrDefault(t) + 1;
        }
        LabelCounts = counts;
        TypeCounts = types;
        LabeledCount = labeled;
        UnlabeledCount = Photos.Count - labeled;
        RejectedCount = rejected;
        TotalCount = Photos.Count;
    }

    public int? PositionOf(int id) => posByID.TryGetValue(id, out var p) ? p : null;

    // MARK: Selection & navigation

    public void SetSelection(IEnumerable<int> ids, int? cursor, bool scroll = true)
    {
        var old = selection;
        var oldCursor = CursorId;
        selection = new HashSet<int>(ids);
        CursorId = cursor;
        SelectionCount = selection.Count;
        if (cursor is { } alone && selection.Count == 1 && selection.Contains(alone)) anchor = alone;    // a Shift selection starts from the photo you are on
        var changed = new HashSet<int>(old);
        changed.SymmetricExceptWith(selection);
        if (oldCursor is { } oc) changed.Add(oc);
        if (cursor is { } nc) changed.Add(nc);
        SelectionChanged?.Invoke(changed, scroll && cursor != oldCursor);
        if (cursor != oldCursor) CursorChanged();
    }

    private void CursorChanged()
    {
        Revision++;
        CurrentExif = null;
        if (CurrentPhoto is not { } photo) return;
        int generation = scanGeneration;
        pipeline.LoadExif(photo, detail => ui.Post(() =>
        {
            if (generation != scanGeneration || !IsCurrent(photo) || CursorId != photo.Id) return;
            CurrentExif = detail;
            if (detail is { } d && d.Size.Width > 0 && d.Size.Height > 0 && photo.PixelSize != d.Size)
                photo.PixelSize = d.Size;
        }));
    }

    private IReadOnlyList<int> Range(int a, int b) => visible.GetRange(Math.Min(a, b), Math.Abs(a - b) + 1);

    public void Click(int id, bool shift, bool command)
    {
        if (shift && (anchor ?? CursorId) is { } a && posByID.TryGetValue(a, out var ap) && posByID.TryGetValue(id, out var p))
        {
            SetSelection(Range(ap, p), id);
        }
        else if (command)
        {
            var s = new HashSet<int>(selection);
            if (s.Remove(id))
            {
                int? next = s.Count == 0 ? null : s.OrderBy(i => posByID.GetValueOrDefault(i)).Last();
                SetSelection(s, next);
            }
            else
            {
                s.Add(id);
                SetSelection(s, id);
            }
            anchor = id;
        }
        else
        {
            anchor = id;
            SetSelection(new[] { id }, id);
        }
    }

    /// <summary>Keep the multi-selection, but make <paramref name="id"/> the cursor (clicking inside a selection to start a drag).</summary>
    public void SetCursorKeepingSelection(int id) => SetSelection(selection.ToList(), id, scroll: false);

    public void SelectAll()
    {
        if (visible.Count == 0) return;
        SetSelection(visible, CursorId ?? visible[0], scroll: false);
        Flash(visible.Count == TotalCount ? $"Selected all {visible.Count} photos" : $"Selected all {visible.Count} shown photos");
    }

    public void DeselectAll() => SetSelection(CursorId is { } c ? new[] { c } : Array.Empty<int>(), CursorId, scroll: false);

    public void SetSelectionFromRubberBand(IReadOnlyCollection<int> ids)
    {
        int? cursor = CursorId is { } c && ids.Contains(c)
            ? c
            : ids.Count == 0 ? null : ids.OrderBy(i => posByID.GetValueOrDefault(i)).First();
        SetSelection(ids, cursor, scroll: false);
    }

    public void MoveCursor(int delta, bool extend = false)
    {
        if (visible.Count == 0) return;
        int current = CursorId is { } c && posByID.TryGetValue(c, out var p) ? p : (delta >= 0 ? -1 : visible.Count);
        int target = Math.Max(0, Math.Min(visible.Count - 1, current + delta));
        GoTo(target, extend);
    }

    public void MoveRow(int rows, bool extend = false)
    {
        if (visible.Count == 0 || CursorId is not { } c || !posByID.TryGetValue(c, out var current))
        {
            MoveCursor(rows > 0 ? 1 : -1);
            return;
        }
        int cols = Math.Max(1, Columns);
        int target = current + rows * cols;
        if (target < 0) return;                                   // already on the first row
        if (target >= visible.Count)
        {
            int lastRow = (visible.Count - 1) / cols;
            if (current / cols >= lastRow) return;                // already on the last row
            target = visible.Count - 1;
        }
        GoTo(target, extend);
    }

    public void Jump(bool toFirst, bool extend = false)
    {
        if (visible.Count == 0) return;
        GoTo(toFirst ? 0 : visible.Count - 1, extend);
    }

    private void GoTo(int position, bool extend)
    {
        int id = visible[position];
        if (extend)
        {
            int a = anchor ?? CursorId ?? id;
            int ap = posByID.GetValueOrDefault(a, position);
            anchor = a;
            SetSelection(Range(ap, position), id);
        }
        else
        {
            anchor = id;
            SetSelection(new[] { id }, id);
        }
    }

    /// <summary>Photos the next label/rating/reject command applies to.</summary>
    public IReadOnlyList<int> TargetIds
    {
        get
        {
            if (selection.Count > 1) return selection.OrderBy(i => posByID.GetValueOrDefault(i)).ToList();
            if (CursorId is { } c) return new[] { c };
            return Array.Empty<int>();
        }
    }

    /// <summary>Ids on either side of the cursor, nearest first — what the loupe pre-loads.</summary>
    public List<int> NeighborIds(int radius)
    {
        var result = new List<int>();
        if (CursorId is not { } c || !posByID.TryGetValue(c, out var pos)) return result;
        for (int d = 1; d <= Math.Max(1, radius); d++)
        {
            if (pos + d < visible.Count) result.Add(visible[pos + d]);
            if (pos - d >= 0) result.Add(visible[pos - d]);
        }
        return result;
    }

    // MARK: Marking (label / rating / reject) with undo

    public void SetLabel(ColorLabel? label, bool toggle = true)
    {
        var ids = TargetIds;
        if (ids.Count == 0) return;
        bool allHave = label is not null && ids.All(i => Photos[i].Label == label && !Photos[i].Rejected);
        ColorLabel? next = toggle && allHave ? null : label;
        int? marked = CursorId;
        var mates = CurrentBurst;                                // before a filter takes the photo away
        ApplyMarks(ids, photo => { photo.Label = next; if (next is not null) photo.Rejected = false; });
        Flash(MarkMessage(next is { } l ? l.DisplayName() : "Label cleared", ids.Count));
        AdvanceIfWanted(marked, mates, ids.Count);
    }

    public void SetRating(int rating, bool toggle = true)
    {
        var ids = TargetIds;
        if (ids.Count == 0) return;
        bool allHave = rating > 0 && ids.All(i => Photos[i].Rating == rating && !Photos[i].Rejected);
        int next = toggle && allHave ? 0 : rating;
        int? marked = CursorId;
        var mates = CurrentBurst;                                // before a filter takes the photo away
        ApplyMarks(ids, photo => { photo.Rating = next; if (next > 0) photo.Rejected = false; });
        Flash(MarkMessage(next == 0 ? "Rating cleared" : new string('★', next), ids.Count));
        AdvanceIfWanted(marked, mates, ids.Count);
    }

    public void ToggleReject()
    {
        var ids = TargetIds;
        if (ids.Count == 0) return;
        bool allRejected = ids.All(i => Photos[i].Rejected);
        int? marked = CursorId;
        var mates = CurrentBurst;                                // before a filter takes the photo away
        ApplyMarks(ids, photo => photo.Rejected = !allRejected);
        Flash(MarkMessage(allRejected ? "Un-rejected" : "Rejected", ids.Count));
        AdvanceIfWanted(marked, mates, ids.Count);
    }

    private static string MarkMessage(string text, int count) => count > 1 ? $"{text} · {count} photos" : text;

    private void AdvanceIfWanted(int? marked, IReadOnlyList<int> mates, int count)
    {
        if (!settings.AdvanceAfterLabel || count != 1 || CursorId is not { } cursor || !posByID.TryGetValue(cursor, out var p)) return;
        // If a filter just removed this photo, the next one already sits in its place. Compare the photo, not its
        // position.
        int next = cursor == marked ? p + 1 : p;
        // Past the rest of a burst when it has already been rejected, unless rejects are what is being looked over.
        var rest = mates.ToHashSet();
        while (!Filter.OnlyRejected && next < visible.Count && rest.Contains(visible[next]) && Photos[visible[next]].Rejected) next++;
        if (next != p && next < visible.Count) MoveCursor(next - p);
    }

    // MARK: Bursts

    /// <summary>The shots on either side of this one in the list that were taken without a pause, this one included:
    /// each within a second of the next (cameras write whole seconds). Empty when there are fewer than three.</summary>
    public IReadOnlyList<int> Burst(int id)
    {
        if (!posByID.TryGetValue(id, out var here) || Photos[id].Captured is null) return Array.Empty<int>();
        bool Joined(int a, int b) =>
            a >= 0 && b < visible.Count && Photos[visible[a]].Captured is { } one && Photos[visible[b]].Captured is { } other
            && (one - other).Duration() <= TimeSpan.FromSeconds(1);
        int first = here, last = here;
        while (Joined(first - 1, first)) first--;
        while (Joined(last, last + 1)) last++;
        return last - first >= 2 ? visible.GetRange(first, last - first + 1) : Array.Empty<int>();
    }

    /// <summary>The burst of the photo in front of you.</summary>
    public IReadOnlyList<int> CurrentBurst => CursorId is { } c ? Burst(c) : Array.Empty<int>();

    /// <summary>The shots <see cref="KeepFromBurst"/> would reject: the ones nobody has marked yet.</summary>
    public IReadOnlyList<int> Rejectable(int keeping)
    {
        if (keeping < 0 || keeping >= Photos.Count || Photos[keeping].Rejected) return Array.Empty<int>();
        return Burst(keeping).Where(i => i != keeping && Photos[i].MarkState.IsEmpty).ToList();
    }

    /// <summary>Keeps this shot and rejects the rest of its burst, as one step to undo. Shots already marked are left
    /// alone. Stays on the photo, so it can be given a color next.</summary>
    public void KeepFromBurst(int id)
    {
        var others = Rejectable(id);
        if (others.Count == 0) return;
        ApplyMarks(others, photo => photo.Rejected = true, kept: id);     // no message: the strip shows it
        SetSelection(new[] { id }, id);         // that shot alone: the whole burst may have been selected in the grid
    }

    /// <summary>The shots <see cref="RejectBurst"/> would reject: every one of this burst, this one too, that nobody has
    /// marked.</summary>
    public IReadOnlyList<int> UnmarkedInBurst(int id) => Burst(id).Where(i => Photos[i].MarkState.IsEmpty).ToList();

    /// <summary>Rejects the whole burst, as one step to undo, and moves on as after any mark. Shots already marked are
    /// left alone.</summary>
    public void RejectBurst(int id)
    {
        var all = UnmarkedInBurst(id);
        var mates = Burst(id);
        if (all.Count == 0) return;
        ApplyMarks(all, photo => photo.Rejected = true, kept: id);
        Flash($"Rejected {all.Count} photo{(all.Count == 1 ? "" : "s")}");
        if (posByID.ContainsKey(id)) SetSelection(new[] { id }, id);
        AdvanceIfWanted(id, mates, 1);
    }

    private void ApplyMarks(IReadOnlyList<int> ids, Action<Photo> mutate, int? kept = null)
    {
        var changes = new List<MarkChange>();
        foreach (var id in ids)
        {
            var photo = Photos[id];
            var before = photo.MarkState;
            mutate(photo);
            var after = photo.MarkState;
            if (before != after) changes.Add(new MarkChange(id, before, after));
        }
        if (changes.Count == 0) return;
        undoStack.Add(new UndoStep(changes, kept));
        if (undoStack.Count > 500) undoStack.RemoveAt(0);
        redoStack.Clear();
        UpdateUndoFlags();
        MarksDidChange(changes.Select(c => c.Id).ToList());
    }

    public void Undo()
    {
        if (undoStack.Count == 0) return;
        var step = undoStack[^1]; undoStack.RemoveAt(undoStack.Count - 1);
        redoStack.Add(step);
        Replay(step, forward: false, "Undo");
    }

    public void Redo()
    {
        if (redoStack.Count == 0) return;
        var step = redoStack[^1]; redoStack.RemoveAt(redoStack.Count - 1);
        undoStack.Add(step);
        Replay(step, forward: true, "Redo");
    }

    private void Replay(UndoStep step, bool forward, string verb)
    {
        var changes = step.Changes;
        foreach (var c in changes) Photos[c.Id].MarkState = forward ? c.After : c.Before;
        UpdateUndoFlags();
        MarksDidChange(changes.Select(c => c.Id).ToList());
        // The kept shot alone, so the next mark can't hit the whole burst.
        if (step.Kept is { } kept && posByID.ContainsKey(kept)) SetSelection(new[] { kept }, kept);
        else if (step.Kept is not null)
        {
            // The kept shot is hidden by a filter: still never the whole burst.
            if (changes.Where(c => posByID.ContainsKey(c.Id)).Select(c => (int?)c.Id).FirstOrDefault() is { } first)
                SetSelection(new[] { first }, first);
        }
        else if (changes.Count > 0 && posByID.ContainsKey(changes[0].Id))
            SetSelection(changes.Select(c => c.Id).Where(posByID.ContainsKey), changes[0].Id);
        Flash($"{verb} · {Format.Plural(changes.Count, "photo")}");
    }

    private void UpdateUndoFlags() { CanUndo = undoStack.Count > 0; CanRedo = redoStack.Count > 0; }

    private void MarksDidChange(IReadOnlyList<int> ids)
    {
        foreach (var id in ids) Persist(id);
        Recount();
        Revision++;
        if (Filter.OnlyRejected && RejectedCount == 0 && CursorId is { } last)
        {
            ClearFilters();                                      // the last reject was taken back: all photos again, on this one
            SetSelection(new[] { last }, last);
            return;
        }
        if (Filter.IsActive) RebuildVisible(preserveCursor: true);
        else ItemsChanged?.Invoke(ids);
    }

    private void Persist(int id)
    {
        var p = Photos[id];
        marks.Set(p.MarkState, p.Fingerprint);
        if (settings.WriteSidecars)
            sidecars.Enqueue(p.Sidecar ?? XmpSidecar.PathFor(p.Path), p.Stamp, p.Label, p.Rating, p.Rejected);
    }

    // MARK: Filters

    public void ToggleColorFilter(ColorLabel label) =>
        SetFilter((Filter with { OnlyLabeled = false, OnlyUnlabeled = false, OnlyRejected = false }).ToggleColor(label));

    /// <summary>Tells listeners photos were copied out (the export dialog and drags out call this).</summary>
    public void ReportCopied() => PhotosCopied?.Invoke();

    public void ToggleLabeledOnly()
    {
        var f = Filter with { ColorMask = 0, OnlyUnlabeled = false, OnlyRejected = false };
        f = f with { OnlyLabeled = !f.OnlyLabeled };
        SetFilter(f);
        Flash(f.OnlyLabeled ? "Showing labeled photos only" : "Showing all photos");
    }

    /// <summary>The photos you did *not* label — what's left to review or clear off the card.</summary>
    public void ToggleUnlabeledOnly()
    {
        var f = Filter with { ColorMask = 0, OnlyLabeled = false, OnlyRejected = false };
        f = f with { OnlyUnlabeled = !f.OnlyUnlabeled };
        SetFilter(f);
        Flash(f.OnlyUnlabeled ? "Showing unlabeled photos only" : "Showing all photos");
    }

    /// <summary>The rejects alone, to look them over before deleting them.</summary>
    public void ToggleRejectedOnly()
    {
        var f = default(PhotoFilter) with { OnlyRejected = !Filter.OnlyRejected };
        SetFilter(f);
        Flash(f.OnlyRejected ? "Showing rejected photos only" : "Showing all photos");
    }

    public void ToggleHideRejected() => SetFilter(Filter with { OnlyRejected = false, HideRejected = !Filter.HideRejected });

    public void ToggleAdvance()
    {
        settings.AdvanceAfterLabel = !settings.AdvanceAfterLabel;
        Raise(nameof(AdvanceAfterLabel));
        Flash(settings.AdvanceAfterLabel ? "Auto-advance on" : "Auto-advance off");
    }

    public void ClearFilters() => SetFilter(default);

    // MARK: Copy to a folder (sidebar drops)

    /// <summary>Copy photos into <paramref name="folder"/> (verified, never overwriting, sidecars along) with a progress toast.</summary>
    public Task CopyPhotos(IEnumerable<int> ids, string folder)
    {
        var chosen = ids.Where(i => i >= 0 && i < Photos.Count).Select(i => Photos[i]).ToList();
        if (chosen.Count == 0) return Task.CompletedTask;
        if (CopyJob is { State: ExportJob.JobState.Running })
        {
            Flash("Still copying — one moment");
            return Task.CompletedTask;
        }
        if (FolderPath is not null && FolderBrowser.IsInside(FolderPath, folder) && FolderBrowser.IsInside(folder, FolderPath))
        {
            Flash("Those photos are already in this folder");
            return Task.CompletedTask;
        }

        var job = new ExportJob();
        CopyJob = job;
        var name = Path.GetFileName(folder.TrimEnd('\\', '/'));
        if (name.Length == 0) name = folder;
        job.Finished += () => ui.Post(() =>
        {
            int failed = job.Failures.Count;
            if (job.State == ExportJob.JobState.Cancelled) Flash("Copy stopped");
            else if (job.StopReason is { } reason)
                Flash($"Copy stopped: {reason} {job.Copied + job.Skipped} of {job.Total} safely in {name}, nothing half-written.", 8);
            else if (failed > 0) Flash($"{job.Copied + job.Skipped} safely in {name} · {Format.Plural(failed, "problem")}", 5);
            else
            {
                Flash($"Copied {Format.Plural(job.Copied + job.Skipped, "photo")} to {name}" + (job.Skipped > 0 ? $" ({job.Skipped} already there)" : ""), 2.5);
                ReportCopied();
            }
            CopyJob = null;
        });
        return job.StartAsync(chosen, folder, new ExportJob.Options());
    }

    // MARK: Deleting from disk

    /// <summary>Photos a delete command would act on: the selection (or the cursor photo).</summary>
    public List<Photo> PhotosForDeletion() => TargetIds.Select(i => Photos[i]).ToList();

    /// <summary>Every rejected photo in the folder, shown or hidden by the filter: "mark as you go, then clear the
    /// rejects off the card in one go".</summary>
    public List<Photo> RejectedPhotos() => Photos.Where(p => p.Rejected).ToList();

    /// <summary>Remove photos from the list after their files are gone and re-pack ids. Matched by
    /// <see cref="Photo.Stamp"/>, not id: a delete finishes later, after another delete renumbered the photos or
    /// another folder was opened.</summary>
    public void RemovePhotos(ISet<PhotoStamp> deleted)
    {
        if (!Photos.Any(photo => deleted.Contains(photo.Stamp))) return;
        int oldPos = CursorId is { } c && posByID.TryGetValue(c, out var p) ? p : 0;
        var survivors = Photos.Where(photo => !deleted.Contains(photo.Stamp)).ToList();
        for (int i = 0; i < survivors.Count; i++) survivors[i].Id = i;
        Photos = survivors;
        undoStack.Clear(); redoStack.Clear();
        UpdateUndoFlags();
        thumbsFinished = Math.Min(thumbsFinished, Photos.Count); ThumbsDone = thumbsFinished;
        metaFinished = Math.Min(metaFinished, Photos.Count); MetaDone = metaFinished;
        selection = new(); anchor = null; CursorId = null;
        Recount();
        RebuildVisible(preserveCursor: false);
        if (visible.Count == 0 && Photos.Count > 0) ClearFilters();    // e.g. the Unlabeled filter just emptied
        int? target = visible.Count == 0 ? null : visible[Math.Min(oldPos, visible.Count - 1)];
        if (target is { } t) { anchor = t; SetSelection(new[] { t }, t); }
        else SetSelection(Array.Empty<int>(), null, scroll: false);
        Reloaded?.Invoke();
    }

    /// <summary>Delete <paramref name="toDelete"/>'s files, then drop them from the grid. Reports the outcome in a toast.</summary>
    public async Task<CardCleaner.Outcome> DeleteAsync(IReadOnlyList<Photo> toDelete, DeleteMode mode, IFileRemover remover)
    {
        var list = toDelete.ToList();
        if (list.Count == 0) return new CardCleaner.Outcome();
        Flash($"Deleting {Format.Plural(list.Count, "photo")}…", 30);
        sidecars.Flush();                                              // no half-written sidecars racing the delete

        var outcome = await CardCleaner.DeleteAsync(list, mode, remover).ConfigureAwait(false);

        var finished = new TaskCompletionSource();
        ui.Post(() =>
        {
            try
            {
                RemovePhotos(outcome.DeletedStamps);
                var size = Format.Bytes(outcome.Bytes);
                var verb = mode == DeleteMode.Trash ? "Moved to the Recycle Bin:" : "Deleted";
                if (outcome.Failures.Count == 0)
                    Flash($"{verb} {Format.Plural(outcome.Deleted.Count, "photo")} · {size}", 3);
                else
                    Flash($"{verb} {outcome.Deleted.Count} · {outcome.Failures.Count} could not be removed ({outcome.Failures[0]})", 8);
                finished.SetResult();
            }
            catch (Exception e) { finished.SetException(e); }
        });
        await finished.Task.ConfigureAwait(false);
        return outcome;
    }

    // MARK: Export / transfer helpers

    public int ExportSelectionCount => selection.Count > 1 ? selection.Count : 0;

    public List<Photo> PhotosForExport(bool selectedOnly) =>
        (selectedOnly ? TargetIds : visible).Select(i => Photos[i]).ToList();

    /// <summary>Every file that should travel with a photo when it's dragged or copied.</summary>
    public static List<string> FilesToTransfer(Photo p, bool includeSidecar = true, bool includeCompanions = true)
    {
        var files = new List<string> { p.Path };
        if (includeCompanions) files.AddRange(p.Companions);
        if (includeSidecar)
        {
            var sidecar = p.Sidecar ?? XmpSidecar.PathFor(p.Path);
            if (File.Exists(sidecar)) files.Add(sidecar);
        }
        return files;
    }

    // MARK: Mode

    public void ToggleLoupe()
    {
        if (!HasPhotos) return;
        ViewMode = ViewMode == ViewMode.Grid ? ViewMode.Loupe : ViewMode.Grid;
        if (ViewMode == ViewMode.Grid) Zoomed = false;
    }

    public void ShowGrid() { ViewMode = ViewMode.Grid; Zoomed = false; }
    public void ShowLoupe() { if (HasPhotos) ViewMode = ViewMode.Loupe; }

    public void ToggleZoom()
    {
        if (!HasPhotos) return;
        if (ViewMode == ViewMode.Grid) ViewMode = ViewMode.Loupe;
        Zoomed = !Zoomed;
    }

    // MARK: Toast

    public void Flash(string message, double seconds = 1.4)
    {
        Toast = message;
        toastTimer?.Dispose();
        toastTimer = ui.Delay(TimeSpan.FromSeconds(seconds), () => Toast = null);
    }
}
