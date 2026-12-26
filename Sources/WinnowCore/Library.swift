import Foundation
import Observation

enum ViewMode { case grid, loupe }

struct TypeCount: Equatable {
    let type: String
    let count: Int
}

enum SortKey: String, CaseIterable, Identifiable {
    case name = "File Name"
    case captureTime = "Capture Time"
    case modified = "Date Modified"
    case fileSize = "File Size"
    var id: String { rawValue }
}

struct PhotoFilter: Equatable {
    var colors: Set<ColorLabel> = []
    var onlyLabeled = false
    var onlyUnlabeled = false
    var minRating = 0
    var hideRejected = false
    var onlyRejected = false
    /// Only the bursts still to be decided: more than one shot not rejected, and at least one of them not marked.
    var openBursts = false
    /// A file type in capitals ("ARW", "JPG"), or `anyRAW` for every RAW format; nil shows all types.
    var fileType: String?

    /// `fileType` value meaning "any RAW format".
    static let anyRAW = "RAW"

    var isActive: Bool {
        !colors.isEmpty || onlyLabeled || onlyUnlabeled || minRating > 0 || hideRejected || onlyRejected || openBursts || fileType != nil
    }

    /// Whether "Delete N…" (everything shown) is offered. Never with a star filter on: those are photos you chose to rate.
    var offersDeleteShown: Bool { onlyUnlabeled && minRating == 0 && !openBursts }

    /// The star filter in words: "Any Stars", "★★★ and up", "★★★★★".
    static func starsTitle(_ rating: Int) -> String {
        rating <= 0 ? "Any Stars" : String(repeating: "★", count: rating) + (rating < 5 ? " and up" : "")
    }

    /// A photo's type as the filter sees it: its extension in capitals.
    static func typeOf(_ p: Photo) -> String { p.url.pathExtension.uppercased() }

    private func typeMatches(_ p: Photo) -> Bool {
        switch fileType {
        case nil: return true
        case Self.anyRAW?: return p.isRAW
        case let t?: return Self.typeOf(p) == t
        }
    }

    func matches(_ p: Photo) -> Bool {
        if !typeMatches(p) { return false }
        if hideRejected && p.rejected { return false }
        if onlyRejected && !p.rejected { return false }
        if p.rating < minRating { return false }
        if !colors.isEmpty { return p.label.map(colors.contains) ?? false }
        if onlyLabeled && p.label == nil { return false }
        if onlyUnlabeled && p.label != nil { return false }
        return true
    }
}

/// The grid view implements this so the model can tell it exactly what changed
/// (no SwiftUI diffing on a 5,000-photo folder).
protocol GridEventSink: AnyObject {
    func libraryReloaded()
    func libraryItemsChanged(_ ids: [Int])
    func librarySelectionChanged(_ ids: Set<Int>, scrollToCursor: Bool)
    func scrollToTop()
}

@Observable
final class Library {
    static let shared = Library()

    // MARK: Observed state (drives SwiftUI)
    var folderURL: URL?
    var isScanning = false
    var viewMode: ViewMode = .grid
    var filter = PhotoFilter()
    var sort: SortKey = .name
    var totalCount = 0
    var visibleCount = 0
    var selectionCount = 0
    var cursorID: Int?
    /// Bumped whenever the cursor photo's data changes (labels, metadata) so the inspector refreshes.
    var revision = 0
    var labelCounts: [ColorLabel: Int] = [:]
    var labeledCount = 0
    var rejectedCount = 0
    /// Photos per file type ("ARW" → 120), sorted by type, for the Type menu.
    /// True once the grid is scrolled more than a screen down — when the back-to-top button shows.
    var gridScrolledDown = false
    var typeCounts: [TypeCount] = []
    var rawCount = 0
    var toast: String?
    var zoomed = false
    var fullLoading = false
    var thumbsDone = 0
    var metaDone = 0
    var currentExif: ExifDetail?
    var showShortcuts = false
    var showExport = false
    var unlabeledCount = 0
    /// Bursts still to be decided, in the whole folder.
    var openBurstCount = 0
    /// A drag-to-folder copy that is running (or just finished).
    var copyJob: ExportJob?

    // MARK: Plain state
    @ObservationIgnored var photos: [Photo] = []
    @ObservationIgnored private(set) var visible: [Int] = []
    @ObservationIgnored private(set) var posByID: [Int: Int] = [:]
    @ObservationIgnored private(set) var selection: Set<Int> = []
    @ObservationIgnored var columns = 1
    @ObservationIgnored weak var grid: GridEventSink?

    /// Photos being dragged out of the grid right now (so the sidebar knows what a drop means).
    @ObservationIgnored var dragIDs: [Int] = []
    @ObservationIgnored private(set) var deepFallback = true
    @ObservationIgnored private var anchor: Int?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var thumbsFinished = 0
    @ObservationIgnored private var metaFinished = 0
    @ObservationIgnored private var toastWork: DispatchWorkItem?

    private let marks: MarkStore
    private let sidecars: SidecarWriter
    private let pipeline: ImagePipeline
    private let culling: Culling
    private let presence: FolderPresence

    /// The app uses the shared stores; a test passes its own. The library takes over `sidecars.onError`, so a writer
    /// belongs to one library.
    init(marks: MarkStore = .shared, sidecars: SidecarWriter = .shared, pipeline: ImagePipeline = .shared) {
        self.marks = marks
        self.sidecars = sidecars
        self.pipeline = pipeline
        culling = Culling(marks: marks, sidecars: sidecars)
        presence = FolderPresence(marks: marks, sidecars: sidecars)
        sidecars.onError = { [weak self] message in
            // Writes failing because the card was just pulled: the "card removed" notice says it better.
            guard let self, self.pulledFolder == nil || self.hasFolder else { return }
            self.flash(message, duration: 6)
        }
    }

    var hasFolder: Bool { folderURL != nil }
    var hasPhotos: Bool { !photos.isEmpty }

    var currentPhoto: Photo? {
        guard let id = cursorID, photos.indices.contains(id) else { return nil }
        return photos[id]
    }

    /// Status-bar text for the selection: "DSC0001.ARW  ·  24.6 MB", or "3 selected  ·  71.2 MB" in total,
    /// so the size is in view while deciding what to cull.
    var selectionSummary: String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        if selectionCount > 1 {
            let total = selection.reduce(Int64(0)) { $0 + (photos.indices.contains($1) ? photos[$1].fileSize : 0) }
            return "\(selectionCount) selected  ·  \(size(total))"
        }
        guard let p = currentPhoto else { return "" }
        return "\(p.name)  ·  \(size(p.fileSize))"
    }

    var folderTitle: String { folderURL?.lastPathComponent ?? "Winnow" }

    // MARK: - Opening folders

    /// - Parameter deepFallback: if the folder holds no photos itself, look inside its subfolders
    ///   (right for a card root or DCIM; wrong for browsing Home, so the sidebar turns it off).
    func open(_ url: URL, selecting fileName: String? = nil, deepFallback: Bool = true) {
        presence.stopWaiting()
        self.deepFallback = deepFallback
        isScanning = true
        folderURL = url
        Recents.add(url)
        scanGeneration += 1
        let generation = scanGeneration
        let recursive = Pref.includeSubfolders
        let deepFallback = deepFallback
        sidecars.resetErrorState()

        DispatchQueue.global(qos: .userInitiated).async { [marks, sidecars] in
            // Label writes a pulled card (or a quit) interrupted, for photos in this folder: written before the scan
            // reads the sidecars, so the card's older ones don't win.
            sidecars.retryFailed(under: url)
            var found = FolderScanner.scan(url, recursive: recursive, marks: marks)
            // A card root or DCIM folder has no photos of its own — look one level deeper.
            if found.isEmpty && !recursive && deepFallback { found = FolderScanner.scan(url, recursive: true, marks: marks) }
            DispatchQueue.main.async {
                guard generation == self.scanGeneration else { return }
                self.finishOpen(found, selecting: fileName)
            }
        }
    }

    func reload() { if let url = folderURL { open(url, deepFallback: deepFallback) } }

    /// Turns "include subfolders" on or off and re-reads the open folder at once, so the grid changes right away
    /// instead of on the next open.
    func toggleSubfolders() {
        Pref.includeSubfolders.toggle()
        guard hasFolder else { return }
        reload()
        flash(Pref.includeSubfolders ? "Showing photos in subfolders too" : "Showing only this folder’s photos")
    }

    /// Scroll the grid back to the first row (the cursor stays where it is; Home moves it).
    func scrollGridToTop() { grid?.scrollToTop() }

    func closeFolder() {
        scanGeneration += 1
        gridScrolledDown = false
        pipeline.resetForNewFolder()
        photos = []
        culling.forgetUndo()
        folderURL = nil
        filter = PhotoFilter()
        viewMode = .grid
        zoomed = false
        recount()
        rebuildVisible(preserveCursor: false)
        setSelection([], cursor: nil, scroll: false)
    }

    // MARK: - Folders and cards that go away

    /// If the open folder was moved, renamed or deleted outside Winnow (or its card was pulled), close it and say why,
    /// instead of leaving photos on screen that no longer exist. Returns true if it closed.
    @discardableResult
    func closeFolderIfGone() -> Bool {
        guard let url = folderURL, FolderPresence.isMissing(url) else { return false }
        close(url, because: .missing)
        return true
    }

    /// The check the app runs each time it comes back to the front. The disk is asked off the main thread, and a
    /// folder opened in the meantime is left alone.
    func checkOpenFolderStillExists() {
        guard let url = folderURL else { return }
        presence.check(url) { [weak self] in
            guard let self, self.folderURL == url else { return }
            self.close(url, because: .missing)
        }
    }

    /// A card or drive went away (ejected or pulled). Closes the open folder at once if it was on it, instead of
    /// leaving photos on screen whose labels can no longer be written. The labels are already in Winnow's own record.
    func volumeDidUnmount(_ volume: URL) {
        guard let url = folderURL, FolderPresence.isInside(url, volume) else { return }
        close(url, because: .volumeRemoved(volume))
    }

    /// A card or drive appeared. Label writes that a pull interrupted are finished, and if it is the card whose photos
    /// were closed, they open again where you were, unless another folder was opened in the meantime. `done` runs on
    /// the main queue at the end.
    func volumeDidMount(_ volume: URL, done: (() -> Void)? = nil) {
        presence.volumeReturned(volume) { [weak self] place in
            defer { done?() }
            guard let self, let place, self.folderURL == nil else { return }
            self.open(place, selecting: self.pulledCursorName)
            self.flash("“\(volume.lastPathComponent)” is back, so its photos are open again.", duration: 4)
        }
    }

    /// The folder closed because its card was removed, and the photo the cursor was on.
    var pulledFolder: URL? { presence.pulledFolder }
    var pulledCursorName: String? { presence.pulledCursorName }

    /// The one way a folder closes that the user didn't ask to close.
    private func close(_ url: URL, because reason: FolderPresence.Departure) {
        let notice = presence.willClose(url, because: reason, cursor: currentPhoto, first: photos.first)
        closeFolder()
        flash(notice.text, duration: notice.duration)
    }

    private func finishOpen(_ found: [Photo], selecting fileName: String?) {
        pipeline.resetForNewFolder()
        photos = found
        culling.forgetUndo()
        thumbsFinished = 0; thumbsDone = 0
        metaFinished = 0; metaDone = 0
        zoomed = false
        viewMode = .grid
        selection = []; anchor = nil; cursorID = nil
        recount()
        rebuildVisible(preserveCursor: false)

        let start = fileName.flatMap { name in found.first(where: { $0.name == name })?.id } ?? visible.first
        if let start { anchor = start; setSelection([start], cursor: start) } else { setSelection([], cursor: nil, scroll: false) }
        isScanning = false
        startBackgroundWork()
    }

    private func startBackgroundWork() {
        let ids = visible
        // Cache the whole folder at background priority; anything on screen jumps the queue.
        for id in ids {
            let photo = photos[id]
            pipeline.loadThumbnail(photo, priority: Priority.background) { [weak self] _ in
                guard let self else { return }
                self.thumbsFinished += 1
                if self.thumbsFinished % 8 == 0 || self.thumbsFinished == self.totalCount { self.thumbsDone = self.thumbsFinished }
                self.grid?.libraryItemsChanged([id])
                // The thumbnail job read the capture time and size in the same open. Only a photo it couldn't read
                // (or an old cache file) needs a separate metadata read.
                if let meta = self.pipeline.cachedMeta(photo) {
                    self.applyMeta(meta, id: id, photo: photo)
                } else {
                    self.pipeline.loadMeta(photo, priority: Priority.background) { [weak self] meta in
                        self?.applyMeta(meta, id: id, photo: photo)
                    }
                }
            }
        }
    }

    private func applyMeta(_ meta: PhotoMeta?, id: Int, photo: Photo) {
        guard photos.indices.contains(id), photos[id].url == photo.url else { return }
        if let meta {
            photos[id].captured = meta.captured
            photos[id].pixelSize = meta.size
        }
        metaFinished += 1
        if metaFinished % 16 == 0 || metaFinished == totalCount { metaDone = metaFinished; countOpenBursts() }
        if id == cursorID { revision += 1 }
        if metaFinished == totalCount, sort == .captureTime || filter.openBursts {
            rebuildVisible(preserveCursor: true, scroll: false)
        }
    }

    // MARK: - Visible list (filter + sort)

    func setFilter(_ new: PhotoFilter) {
        guard new != filter else { return }
        filter = new
        rebuildVisible(preserveCursor: true)
    }

    func setSort(_ key: SortKey) {
        sort = key
        rebuildVisible(preserveCursor: true)
    }

    func rebuildVisible(preserveCursor: Bool, scroll: Bool = true) {
        let oldPos = cursorID.flatMap { posByID[$0] }, before = visible
        var ids = photos.indices.filter { filter.matches(photos[$0]) }
        switch sort {
        case .name: break
        case .captureTime:
            ids.sort {
                let a = photos[$0], b = photos[$1]
                return a.sortDate == b.sortDate ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.sortDate < b.sortDate
            }
        case .modified:
            ids.sort { photos[$0].modified < photos[$1].modified }
        case .fileSize:
            // Biggest first; equal sizes keep their name order (ids are in name order), so the result is stable.
            ids.sort {
                let a = photos[$0].fileSize, b = photos[$1].fileSize
                return a == b ? $0 < $1 : a > b
            }
        }
        if filter.openBursts { ids = runs(in: ids).filter(isOpen).flatMap { $0 } }
        visible = ids
        posByID = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        visibleCount = ids.count

        let kept = selection.filter { posByID[$0] != nil }
        var cursor = cursorID
        if let c = cursor, posByID[c] == nil {
            // The cursor photo was filtered out: land on the next one after it that is still shown. Its old position
            // won't do: photos before it may have gone too, when several were marked at once.
            let next = oldPos.flatMap { p in before[p...].first { posByID[$0] != nil } }
            cursor = next ?? (ids.isEmpty ? nil : ids[min(oldPos ?? 0, ids.count - 1)])
            selection = cursor.map { [$0] } ?? []
        } else if !preserveCursor && cursor == nil {
            cursor = ids.first
            selection = cursor.map { [$0] } ?? []
        } else {
            selection = kept
        }
        if cursor != cursorID { cursorID = cursor; cursorChanged() }
        selectionCount = selection.count
        grid?.libraryReloaded()
        if let c = cursorID { grid?.librarySelectionChanged([c], scrollToCursor: scroll) }
    }

    func recount() {
        var counts: [ColorLabel: Int] = [:]
        var types: [String: Int] = [:]
        var labeled = 0, rejected = 0, raws = 0
        for p in photos {
            if let l = p.label { counts[l, default: 0] += 1; labeled += 1 }
            if p.rejected { rejected += 1 }
            if p.isRAW { raws += 1 }
            types[PhotoFilter.typeOf(p), default: 0] += 1
        }
        typeCounts = types.keys.sorted().map { TypeCount(type: $0, count: types[$0] ?? 0) }
        rawCount = raws
        labelCounts = counts
        labeledCount = labeled
        unlabeledCount = photos.count - labeled
        rejectedCount = rejected
        totalCount = photos.count
        countOpenBursts()
    }

    func position(of id: Int) -> Int? { posByID[id] }

    // MARK: - Selection & navigation

    func setSelection(_ new: Set<Int>, cursor newCursor: Int?, scroll: Bool = true) {
        let old = selection
        let oldCursor = cursorID
        selection = new
        cursorID = newCursor
        selectionCount = new.count
        if let c = newCursor, new == [c] { anchor = c }         // a Shift selection starts from the photo you are on
        var changed = old.symmetricDifference(new)
        if let c = oldCursor { changed.insert(c) }
        if let c = newCursor { changed.insert(c) }
        grid?.librarySelectionChanged(changed, scrollToCursor: scroll && newCursor != oldCursor)
        if newCursor != oldCursor { cursorChanged() }
    }

    private func cursorChanged() {
        revision += 1
        currentExif = nil
        guard let photo = currentPhoto else { return }
        let id = photo.id
        pipeline.loadExif(photo) { [weak self] detail in
            guard let self, self.cursorID == id else { return }
            self.currentExif = detail
            if let size = detail?.size, size != .zero, self.photos[id].pixelSize != size { self.photos[id].pixelSize = size }
        }
    }

    func click(id: Int, shift: Bool, command: Bool) {
        if shift, let a = anchor ?? cursorID, let ap = posByID[a], let p = posByID[id] {
            setSelection(Set(visible[min(ap, p)...max(ap, p)]), cursor: id)
        } else if command {
            var s = selection
            if s.contains(id) {
                s.remove(id)
                let next = s.max(by: { (posByID[$0] ?? 0) < (posByID[$1] ?? 0) })
                setSelection(s, cursor: next)
            } else {
                s.insert(id)
                setSelection(s, cursor: id)
            }
            anchor = id
        } else {
            anchor = id
            setSelection([id], cursor: id)
        }
    }

    /// Keep the multi-selection, but make `id` the cursor (clicking inside a selection to start a drag).
    func setCursorKeepingSelection(_ id: Int) {
        setSelection(selection, cursor: id, scroll: false)
    }

    func selectAll() {
        guard !visible.isEmpty else { return }
        setSelection(Set(visible), cursor: cursorID ?? visible.first, scroll: false)
        flash(visible.count == totalCount ? "Selected all \(visible.count) photos" : "Selected all \(visible.count) shown photos")
    }

    func deselectAll() {
        setSelection(cursorID.map { [$0] } ?? [], cursor: cursorID, scroll: false)
    }

    func setSelectionFromRubberBand(_ ids: Set<Int>) {
        let cursor = ids.contains(cursorID ?? -1) ? cursorID : ids.min(by: { (posByID[$0] ?? 0) < (posByID[$1] ?? 0) })
        setSelection(ids, cursor: cursor, scroll: false)
    }

    func moveCursor(by delta: Int, extend: Bool = false) {
        guard !visible.isEmpty else { return }
        let current = cursorID.flatMap { posByID[$0] } ?? (delta >= 0 ? -1 : visible.count)
        let target = max(0, min(visible.count - 1, current + delta))
        goto(position: target, extend: extend)
    }

    func moveRow(_ rows: Int, extend: Bool = false) {
        guard !visible.isEmpty, let c = cursorID, let current = posByID[c] else { moveCursor(by: rows > 0 ? 1 : -1); return }
        guard let target = GridMath.row(from: current, by: rows, columns: columns, count: visible.count) else { return }
        goto(position: target, extend: extend)
    }

    func jump(toFirst: Bool, extend: Bool = false) {
        guard !visible.isEmpty else { return }
        goto(position: toFirst ? 0 : visible.count - 1, extend: extend)
    }

    private func goto(position: Int, extend: Bool) {
        let id = visible[position]
        if extend {
            let a = anchor ?? cursorID ?? id
            let ap = posByID[a] ?? position
            anchor = a
            setSelection(Set(visible[min(ap, position)...max(ap, position)]), cursor: id)
        } else {
            anchor = id
            setSelection([id], cursor: id)
        }
    }

    /// Photos the next label/rating/reject command applies to.
    var targetIDs: [Int] {
        if selection.count > 1 { return selection.sorted { (posByID[$0] ?? 0) < (posByID[$1] ?? 0) } }
        if let c = cursorID { return [c] }
        return []
    }

    /// Ids on either side of the cursor, nearest first — what the loupe pre-loads.
    func neighborIDs(radius: Int) -> [Int] {
        guard let c = cursorID, let pos = posByID[c] else { return [] }
        var out: [Int] = []
        for d in 1...max(1, radius) {
            if pos + d < visible.count { out.append(visible[pos + d]) }
            if pos - d >= 0 { out.append(visible[pos - d]) }
        }
        return out
    }

    // MARK: - Marking (label / rating / reject) with undo

    var canUndo: Bool { culling.canUndo }
    var canRedo: Bool { culling.canRedo }

    func setLabel(_ label: ColorLabel?, toggle: Bool = true) {
        mark { culling.setLabel(label, toggle: toggle, on: $0, in: &$1) }
    }

    func setRating(_ rating: Int, toggle: Bool = true) {
        mark { culling.setRating(rating, toggle: toggle, on: $0, in: &$1) }
    }

    func toggleReject() {
        mark { culling.toggleReject(on: $0, in: &$1) }
    }

    private func mark(_ command: (_ ids: [Int], _ photos: inout [Photo]) -> Culling.Result) {
        let ids = targetIDs
        guard !ids.isEmpty else { return }
        let marked = cursorID, mates = currentBurst           // before a filter takes the photo away
        let result = command(ids, &photos)
        marksDidChange(result.changed)
        flash(result.message)
        advanceIfWanted(from: marked, mates: mates, count: ids.count)
    }

    private func advanceIfWanted(from marked: Int?, mates: [Int], count: Int) {
        guard Pref.advanceAfterLabel, count == 1, let cursor = cursorID, let p = posByID[cursor] else { return }
        // If a filter just removed this photo, the next one already sits in its place. Compare the photo, not its
        // position.
        var next = cursor == marked ? p + 1 : p
        let rest = Set(mates)
        // Past the rest of a burst when it has already been rejected, unless rejects are what is being looked over.
        while !filter.onlyRejected, next < visible.count, rest.contains(visible[next]), photos[visible[next]].rejected { next += 1 }
        if next != p, next < visible.count { moveCursor(by: next - p) }
    }

    // MARK: - Bursts

    /// The shots on either side of this one in the list that were taken without a pause, this one included: each
    /// within a second of the next (cameras write whole seconds). Empty when there are fewer than three.
    func burst(around id: Int) -> [Int] {
        guard let here = posByID[id], photos[id].captured != nil else { return [] }
        func joined(_ a: Int, _ b: Int) -> Bool {
            guard visible.indices.contains(a), visible.indices.contains(b),
                  let one = photos[visible[a]].captured, let other = photos[visible[b]].captured else { return false }
            return abs(one.timeIntervalSince(other)) <= 1
        }
        var first = here, last = here
        while joined(first - 1, first) { first -= 1 }
        while joined(last, last + 1) { last += 1 }
        return last - first >= 2 ? Array(visible[first...last]) : []
    }

    /// Every burst in a list of photos, in its order.
    private func runs(in ids: [Int]) -> [[Int]] {
        var all: [[Int]] = [], run: [Int] = []
        for id in ids {
            if let last = run.last, let a = photos[last].captured, let b = photos[id].captured, abs(b.timeIntervalSince(a)) <= 1 {
                run.append(id)
            } else {
                if run.count > 2 { all.append(run) }
                run = [id]
            }
        }
        return run.count > 2 ? all + [run] : all
    }

    private func isOpen(_ burst: [Int]) -> Bool {
        let left = burst.filter { !photos[$0].rejected }
        return left.count > 1 && left.contains { photos[$0].markState.isEmpty }
    }

    private func countOpenBursts() { openBurstCount = runs(in: Array(photos.indices)).filter(isOpen).count }

    /// The burst of the photo in front of you, for the screens: reads what changes it, so they redraw.
    var currentBurst: [Int] {
        _ = (revision, metaDone)                        // marks, and capture times still arriving
        return cursorID.map { burst(around: $0) } ?? []
    }

    /// The shots `keepFromBurst` would reject: the ones nobody has marked yet.
    func rejectable(keeping id: Int) -> [Int] {
        guard photos.indices.contains(id), !photos[id].rejected else { return [] }
        return burst(around: id).filter { $0 != id && photos[$0].markState.isEmpty }
    }

    /// Whether keeping the photo in front of you would reject anything, for the screens.
    var canKeepFromBurst: Bool {
        _ = (revision, metaDone)
        return cursorID.map { !rejectable(keeping: $0).isEmpty } ?? false
    }

    /// Keeps this shot and rejects the rest of its burst, as one step to undo. Shots already marked are left alone.
    /// Stays on the photo, so it can be given a color next. With `openBursts` on, goes to the next burst instead.
    func keepFromBurst(_ id: Int) {
        let others = rejectable(keeping: id)
        guard !others.isEmpty else { return }
        marksDidChange(culling.keep(id, rejecting: others, in: &photos).changed)        // no message: the strip shows it
        if posByID[id] != nil { setSelection([id], cursor: id) }       // that shot alone: the whole burst may have been selected in the grid
    }

    /// The shots `rejectBurst` would reject: every one of this burst, this one too, that nobody has marked.
    func unmarkedInBurst(_ id: Int) -> [Int] { burst(around: id).filter { photos[$0].markState.isEmpty } }

    /// Whether there is a burst in front of you with anything left to reject, for the screens.
    var canRejectBurst: Bool { currentBurst.contains { photos[$0].markState.isEmpty } }

    /// Rejects the whole burst, as one step to undo, and moves on as after any mark. Shots already marked are left alone.
    func rejectBurst(_ id: Int) {
        let all = unmarkedInBurst(id), mates = burst(around: id)
        guard !all.isEmpty else { return }
        marksDidChange(culling.keep(id, rejecting: all, in: &photos).changed)
        flash("Rejected \(all.count) photo\(all.count == 1 ? "" : "s")")
        if posByID[id] != nil { setSelection([id], cursor: id) }
        advanceIfWanted(from: id, mates: mates, count: 1)
    }

    /// Gives several photos marks made somewhere else, as one step to undo. A photo marked here since is left alone.
    /// By file rather than id: deleting photos renumbers them.
    func addMarks(_ marks: [URL: MarkState]) {
        let ids = photos.indices.filter { photos[$0].markState.isEmpty && marks[photos[$0].url] != nil }
        let result = culling.add(marks, to: ids, in: &photos)
        marksDidChange(result.changed)
        flash(result.message)
    }

    /// How many photos in the folder have each mark, shown or hidden by a filter.
    var markTally: MarkTally { MarkTally(photos.lazy.map(\.markState)) }

    /// Takes marks off every photo in the folder, shown or hidden by a filter, as one step to undo.
    func clearMarks(_ what: ClearMarks) {
        let ids = photos.indices.filter { what.applied(to: photos[$0].markState) != photos[$0].markState }
        guard !ids.isEmpty else { return }
        let result = culling.clear(what, on: ids, in: &photos)
        marksDidChange(result.changed)
        flash(result.message)
    }

    func undo() { showReplay(culling.undo(in: &photos)) }
    func redo() { showReplay(culling.redo(in: &photos)) }

    /// Selects what an undo or redo changed, so it can be seen, unless the filter hides it.
    private func showReplay(_ result: Culling.Result?) {
        guard let result else { return }
        marksDidChange(result.changed)
        if let kept = result.kept, posByID[kept] != nil {
            setSelection([kept], cursor: kept)          // that shot alone, so the next mark can't hit the whole burst
        } else if result.kept != nil {
            // The kept shot is hidden by a filter: still never the whole burst.
            if let first = result.changed.first(where: { posByID[$0] != nil }) { setSelection([first], cursor: first) }
        } else if let first = result.changed.first, posByID[first] != nil {
            setSelection(Set(result.changed.filter { posByID[$0] != nil }), cursor: first)
        }
        flash(result.message)
    }

    private func marksDidChange(_ ids: [Int]) {
        guard !ids.isEmpty else { return }
        recount()
        revision += 1
        if filter.openBursts, openBurstCount == 0, let done = cursorID {
            clearFilters()          // the last burst is decided: back to all photos, on this one
            setSelection([done], cursor: done)
            flash("Every burst is decided")
            return
        }
        if filter.onlyRejected, rejectedCount == 0, let last = cursorID {
            clearFilters()          // the last reject was taken back: all photos again, on this one
            setSelection([last], cursor: last)
            return
        }
        if filter.isActive { rebuildVisible(preserveCursor: true) } else { grid?.libraryItemsChanged(ids) }
    }

    // MARK: - Filters

    func toggleColorFilter(_ label: ColorLabel) {
        var f = filter
        f.onlyLabeled = false; f.onlyUnlabeled = false; f.openBursts = false; f.onlyRejected = false
        if f.colors.contains(label) { f.colors.remove(label) } else { f.colors.insert(label) }
        setFilter(f)
    }

    func toggleLabeledOnly() {
        var f = filter
        f.colors = []; f.onlyUnlabeled = false; f.openBursts = false; f.onlyRejected = false
        f.onlyLabeled.toggle()
        setFilter(f)
        flash(f.onlyLabeled ? "Showing labeled photos only" : "Showing all photos")
    }

    /// The photos you did *not* label — what's left to review or clear off the card.
    func toggleUnlabeledOnly() {
        var f = filter
        f.colors = []; f.onlyLabeled = false; f.openBursts = false; f.onlyRejected = false
        f.onlyUnlabeled.toggle()
        setFilter(f)
        flash(f.onlyUnlabeled ? "Showing unlabeled photos only" : "Showing all photos")
    }

    /// A to-do list of bursts: keep a shot and its burst leaves the list, which brings up the next one.
    func toggleOpenBursts() {
        var f = PhotoFilter()
        f.openBursts = !filter.openBursts
        setFilter(f)
        flash(f.openBursts ? "Showing bursts to decide" : "Showing all photos")
    }

    /// The rejects alone, to look them over before deleting them.
    func toggleRejectedOnly() {
        var f = PhotoFilter()
        f.onlyRejected = !filter.onlyRejected
        setFilter(f)
        flash(f.onlyRejected ? "Showing rejected photos only" : "Showing all photos")
    }

    func toggleHideRejected() {
        var f = filter
        f.onlyRejected = false
        f.hideRejected.toggle()
        setFilter(f)
    }

    func toggleAdvance() {
        Pref.advanceAfterLabel.toggle()
        flash(Pref.advanceAfterLabel ? "Auto-advance on" : "Auto-advance off")
    }

    func clearFilters() { setFilter(PhotoFilter()) }

    // MARK: - Copy to a folder (sidebar drops)

    /// Copy photos into `folder` (verified, never overwriting, sidecars along) with a progress toast.
    func copyPhotos(ids: [Int], to folder: URL, options: ExportJob.Options = .init()) {
        let chosen = ids.filter { photos.indices.contains($0) }.map { photos[$0] }
        guard !chosen.isEmpty else { return }
        if let running = copyJob, running.state == .running { flash("Still copying — one moment"); return }
        if folder.standardizedFileURL == folderURL?.standardizedFileURL { flash("Those photos are already in this folder"); return }

        let job = ExportJob()
        copyJob = job
        let name = folder.lastPathComponent
        job.onFinish = { [weak self, weak job] in
            guard let self, let job else { return }
            let failed = job.failures.count
            let smaller = job.smaller == 0 ? "" : " \(job.smaller) came out smaller than you picked: this device can't develop that camera's RAW files."
            if job.state == .cancelled { self.flash("Copy stopped." + smaller, duration: smaller.isEmpty ? 2 : 8) }
            else if let reason = job.stopReason {
                self.flash("Copy stopped: \(reason) \(job.copied + job.skipped) of \(job.total) safely in \(name), nothing half-written." + smaller, duration: 8)
            }
            else if failed > 0 { self.flash("\(job.copied + job.skipped) safely in \(name) · \(failed) problem\(failed == 1 ? "" : "s")" + (smaller.isEmpty ? "" : "." + smaller), duration: smaller.isEmpty ? 5 : 8) }
            else {
                let n = job.copied + job.skipped
                TipGuide.shared.handle(.copied)
                let what = job.madeJPEGs ? "JPG" : "photo"
                self.flash("Copied \(n) \(what)\(n == 1 ? "" : "s") to \(name)" + (job.skipped > 0 ? " (\(job.skipped) already there)" : "")
                           + (smaller.isEmpty ? "" : "." + smaller), duration: smaller.isEmpty ? 2.5 : 8)
            }
            self.copyJob = nil
        }
        job.start(photos: chosen, to: folder, options: options)
    }

    // MARK: - Deleting from disk

    /// Photos a delete command would act on: the selection (or the cursor photo).
    var photosForDeletion: [Photo] { targetIDs.map { photos[$0] } }

    /// Every rejected photo in the folder, shown or hidden by the filter: "mark as you go, then clear the rejects
    /// off the card in one go".
    var rejectedPhotos: [Photo] { photos.filter(\.rejected) }

    /// Remove photos from the list after their files are gone and re-pack ids. Matched by `Photo.stamp`, not id:
    /// a delete finishes later, after another delete renumbered the photos or another folder was opened.
    func removePhotos(_ deleted: Set<PhotoStamp>) {
        guard photos.contains(where: { deleted.contains($0.stamp) }) else { return }
        let oldPos = cursorID.flatMap { posByID[$0] } ?? 0
        let survivors = photos.filter { !deleted.contains($0.stamp) }
        photos = survivors.enumerated().map { index, photo in var p = photo; p.id = index; return p }
        culling.forgetUndo()
        thumbsFinished = min(thumbsFinished, photos.count); thumbsDone = thumbsFinished
        metaFinished = min(metaFinished, photos.count); metaDone = metaFinished
        selection = []; anchor = nil; cursorID = nil
        recount()
        rebuildVisible(preserveCursor: false)
        if visible.isEmpty && !photos.isEmpty { clearFilters() }       // e.g. the Unlabeled filter just emptied
        if let target = visible.isEmpty ? nil : visible[min(oldPos, visible.count - 1)] {
            anchor = target
            setSelection([target], cursor: target)
        } else {
            setSelection([], cursor: nil, scroll: false)
        }
        grid?.libraryReloaded()
    }

    /// Delete `photos`' files, then drop them from the grid. Reports the outcome in a toast.
    func delete(_ photos: [Photo], mode: CardCleaner.Mode, completion: ((CardCleaner.Outcome) -> Void)? = nil) {
        guard !photos.isEmpty else { return }
        flash("Deleting \(photos.count) photo\(photos.count == 1 ? "" : "s")…", duration: 30)
        sidecars.flush()                                               // no half-written sidecars racing the delete
        CardCleaner.run(photos, mode: mode, progress: { _, _ in }) { [weak self] outcome in
            guard let self else { return }
            // outcome.deleted holds ids of the `photos` passed in, which are fixed; the library's may have moved on.
            self.removePhotos(Set(photos.filter { outcome.deleted.contains($0.id) }.map(\.stamp)))
            let size = ByteCountFormatter.string(fromByteCount: outcome.bytes, countStyle: .file)
            let verb = mode == .trash ? "Moved" : "Deleted"
            if outcome.failures.isEmpty {
                self.flash("\(verb) \(outcome.deleted.count) photo\(outcome.deleted.count == 1 ? "" : "s") · \(size)", duration: 3)
            } else {
                self.flash("\(verb) \(outcome.deleted.count) · \(outcome.failures.count) could not be removed (\(outcome.failures[0]))", duration: 8)
            }
            completion?(outcome)
        }
    }

    // MARK: - Export / Finder helpers

    var exportSelectionCount: Int { selection.count > 1 ? selection.count : 0 }

    func photosForExport(selectedOnly: Bool) -> [Photo] {
        let ids = selectedOnly ? targetIDs : visible
        return ids.map { photos[$0] }
    }

    /// Every file that should travel with a photo when it's dragged or copied.
    func filesToTransfer(for p: Photo, includeSidecar: Bool = true, includeCompanions: Bool = true) -> [URL] {
        var urls = [p.url]
        if includeCompanions { urls += p.companions }
        if includeSidecar {
            let sidecar = p.sidecar ?? XMPSidecar.url(for: p.url)
            if FileManager.default.fileExists(atPath: sidecar.path) { urls.append(sidecar) }
        }
        return urls
    }

    // MARK: - Mode

    func toggleLoupe() {
        guard hasPhotos else { return }
        viewMode = viewMode == .grid ? .loupe : .grid
        if viewMode == .grid { zoomed = false }
    }

    func showGrid() { viewMode = .grid; zoomed = false }
    func showLoupe() { if hasPhotos { viewMode = .loupe } }

    func toggleZoom() {
        guard hasPhotos else { return }
        if viewMode == .grid { viewMode = .loupe }
        zoomed.toggle()
    }

    // MARK: - Toast

    func flash(_ message: String, duration: TimeInterval = 1.4) {
        toast = message
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
