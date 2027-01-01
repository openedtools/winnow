import SwiftUI
import Photos

/// The photos already on this iPhone or iPad, seen through Apple's Photos library. Marks live in Winnow (Photos has no
/// place for colors), and photos leave only through iOS's own question, into Recently Deleted for 30 days.
@MainActor @Observable
final class PhotosSession: NSObject {
    enum Kind: String, CaseIterable, Identifiable {
        case raw, all, together, screenshots, labeled, rejected
        var id: String { rawValue }
        /// Goes by what the person marked, not by what the photo is.
        var byMarks: Bool { self == .labeled || self == .rejected }
        var name: String {
            switch self {
            case .raw: "RAW"
            case .all: "All"
            case .together: "Taken Together"
            case .screenshots: "Screenshots"
            case .labeled: "Labeled"
            case .rejected: "Rejected"
            }
        }
    }
    enum Access { case unknown, allowed, some, denied }

    private(set) var access = Access.unknown
    private(set) var kind = Kind.all
    /// Which colors and stars `labeled` shows.
    private(set) var filter = MarkFilter()
    /// Where turning a filter by marks off goes back to.
    @ObservationIgnored private var before = Kind.all
    /// Newest first. Photos hands these out as they are asked for, so a library of any size opens at once.
    private(set) var assets = PHFetchResult<PHAsset>()
    private(set) var counts: [Kind: Int] = [:]
    private(set) var marks: [String: MarkState] = [:]
    /// Of the marked photos Winnow can still see: some may have been deleted in Photos.
    private(set) var tally = MarkTally()
    @ObservationIgnored private var present: Set<String> = []
    /// The place in `assets` of the photo shown large.
    var viewing: Int? { didSet { if let viewing { place(viewing); remember() } } }
    /// The place with the white frame in the grid: the last photo looked at, or where the arrow keys went.
    private(set) var cursor: Int?
    /// The person put the frame there, and the same photo is still in it. Only then may a Shift-click start from it.
    @ObservationIgnored private var placed = false
    /// Photos picked to delete together, by Photos' own ids: places shift when the library changes. nil when not selecting.
    private(set) var picked: Set<String>?
    /// The last photo picked, where "to here" starts.
    @ObservationIgnored private var lastPicked: String?
    var problem: String?
    /// iOS never asked about a delete, and it is still waiting.
    var unasked = false
    /// iOS didn't ask last time: these photos, by Photos' own ids, can go in an album instead, to delete in Photos.
    var choosing: [String]?
    /// Big RAW photos kept out of the delete, by Photos' own ids: iOS may never ask about them, so they are offered the album.
    var heldBack: [String]?
    /// A delete iOS hasn't answered. Photos takes one change at a time from an app, so everything after it waits too.
    @ObservationIgnored private var unanswered = 0
    /// Kept for the next time Winnow opens: only a fresh start gets past a delete that hangs.
    private static let silentKey = "photosDeleteNotAsked"
    /// The rejects are in the album, and the person is told where to find it.
    var inAlbum = false
    /// The list of keys is up.
    var showingKeys = false
    /// Which delete iOS is being asked about; nil when none is waiting.
    private(set) var waiting: Int?
    var deleting: Bool { waiting != nil }
    /// iOS's question is, or was, on screen for the waiting delete.
    @ObservationIgnored private var asked = false
    @ObservationIgnored private var attempts = 0

    @ObservationIgnored private let store = CameraMarks(file: MarkStore.defaultDirectory.appendingPathComponent("photos-marks.json"))
    /// One step to undo: the photos it changed, as they were, and the one to go back to.
    private struct Step { let at: String; var old: [String: MarkState] }
    @ObservationIgnored private var undos: [Step] = []
    private(set) var canUndo = false
    @ObservationIgnored let images = PHCachingImageManager()
    @ObservationIgnored private var watching = false
    /// Near copies, found in the background: a big library takes a moment to go through.
    private(set) var together = TakenTogether()
    @ObservationIgnored private var search: Task<Void, Never>?
    /// The photo looked at last time, offered until one is opened.
    private(set) var leftOff: LeftOff?
    @ObservationIgnored private var begun = false

    struct LeftOff { let kind: Kind, id: String, date: Date }

    // MARK: Opening

    func open() async {
        let answer = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        access = switch answer {
        case .authorized: .allowed
        case .limited: .some
        default: .denied
        }
        guard access != .denied else { return }
        marks = store.all.mapValues(\.marks)
        if !watching { PHPhotoLibrary.shared().register(self); watching = true }
        count()
        show((counts[.raw] ?? 0) > 0 ? .raw : .all)
        offerToGoOn()
    }

    func close() {
        if watching { PHPhotoLibrary.shared().unregisterChangeObserver(self); watching = false }
        search?.cancel()
        images.stopCachingImagesForAllAssets()
    }

    // MARK: Going on where it stopped

    private static let placeKey = "photosLeftOff"

    /// A big library takes more than one sitting. Photos picked out by their marks come and go, so those aren't a place.
    private func remember() {
        begun = true
        leftOff = nil
        if !kind.byMarks, let asset = asset(viewing) {
            UserDefaults.standard.set([kind.rawValue, asset.localIdentifier, String(asset.creationDate?.timeIntervalSince1970 ?? 0)], forKey: Self.placeKey)
        }
    }

    private func offerToGoOn() {
        guard !begun, leftOff == nil, let saved = UserDefaults.standard.stringArray(forKey: Self.placeKey), saved.count == 3,
              let kind = Kind(rawValue: saved[0]), kind != .together || counts[.together] != nil, let time = Double(saved[2]) else { return }
        let last = LeftOff(kind: kind, id: saved[1], date: Date(timeIntervalSince1970: time))
        if let place = place(of: last, in: fetch(kind)), place > 0 { leftOff = last }       // the first photo is where it opens anyway
    }

    /// That photo, or the next older one when it was deleted: rejecting and deleting is the usual end of a sitting.
    private func place(of last: LeftOff, in assets: PHFetchResult<PHAsset>) -> Int? {
        if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [last.id], options: nil).firstObject {
            let found = assets.index(of: asset)
            if found != NSNotFound { return found }
        }
        return GridMath.place(at: last.date, count: assets.count) { assets.object(at: $0).creationDate ?? .distantPast }
    }

    func goOn() {
        guard let leftOff else { return }
        show(leftOff.kind)
        if let at = place(of: leftOff, in: assets) { viewing = at } else { self.leftOff = nil }
    }

    func show(_ kind: Kind, _ filter: MarkFilter = MarkFilter()) {
        let framed = asset(cursor)?.localIdentifier
        if kind != self.kind || filter != self.filter { cursor = nil; if picked != nil { select() } }
        if !kind.byMarks { before = kind }
        self.kind = kind
        self.filter = filter
        assets = fetch(kind)
        if let at = cursor, at >= assets.count { cursor = assets.count == 0 ? nil : assets.count - 1 }
        if asset(cursor)?.localIdentifier != framed { placed = false }
        if !kind.byMarks { counts[kind] = assets.count }
    }

    /// A chip for marks: tapped again it goes back to where the person was.
    func toggle(_ kind: Kind) { if self.kind == kind, filter == MarkFilter() { show(before) } else { show(kind) } }

    /// Several colors can be on at once, as on a card.
    func toggle(_ color: ColorLabel) {
        var new = filter
        if new.colors.remove(color) == nil { new.colors.insert(color) }
        showMarked(new)
    }

    func showStars(_ atLeast: Int) {
        var new = filter
        new.minRating = atLeast
        showMarked(new)
    }

    private func showMarked(_ filter: MarkFilter) { if filter == MarkFilter() { show(before) } else { show(.labeled, filter) } }

    private func count() {
        for kind in Kind.allCases where kind != .together && !kind.byMarks { counts[kind] = fetch(kind).count }
        present = ids(PHAsset.fetchAssets(withLocalIdentifiers: Array(marks.keys), options: nil))
        countMarks()
        findTogether()
    }

    private func countMarks() {
        tally = MarkTally(marks.lazy.filter { self.present.contains($0.key) }.map(\.value))
        counts[.labeled] = tally.labeled
        counts[.rejected] = tally.rejected
    }

    private func ids(_ assets: PHFetchResult<PHAsset>) -> Set<String> {
        var all: Set<String> = []
        assets.enumerateObjects { asset, _, _ in all.insert(asset.localIdentifier) }
        return all
    }

    private func findTogether() {
        search?.cancel()
        let first = counts[.together] == nil
        search = Task {
            if !first { try? await Task.sleep(for: .seconds(1)) }         // iCloud can bring changes many times a second
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { Self.goThroughLibrary() }.value
            guard !Task.isCancelled else { return }
            together = found
            counts[.together] = found.count
            if kind == .together, viewing == nil { reload() }               // nothing jumps while a photo is open
            offerToGoOn()
        }
    }

    nonisolated private static func goThroughLibrary() -> TakenTogether {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        var shots: [(id: String, date: Date?)] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            // Asked here: Photos finds nothing at all when its own search is told to leave screenshots out.
            if !asset.mediaSubtypes.contains(.photoScreenshot) { shots.append((asset.localIdentifier, asset.creationDate)) }
        }
        return TakenTogether(shots)
    }

    private func fetch(_ kind: Kind) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let image = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.predicate = image
        switch kind {
        case .all: return PHAsset.fetchAssets(with: options)
        case .raw:
            // iOS keeps this album itself; asking each photo for its files takes seconds in a big library.
            let albums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil)
            guard let album = albums.firstObject else { return PHFetchResult() }
            return PHAsset.fetchAssets(in: album, options: options)
        case .together: return PHAsset.fetchAssets(withLocalIdentifiers: together.ids, options: options)
        case .screenshots:
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                image, NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)])
            return PHAsset.fetchAssets(with: options)
        case .labeled:
            return PHAsset.fetchAssets(withLocalIdentifiers: marks.filter { filter.matches($0.value) }.map(\.key), options: options)
        case .rejected:
            return PHAsset.fetchAssets(withLocalIdentifiers: marks.filter(\.value.rejected).map(\.key), options: options)
        }
    }

    /// Moves the frame, because the person asked for it.
    func place(_ n: Int) { cursor = n; placed = true }

    // MARK: Selecting

    /// Starts over with nothing picked.
    func select() { picked = []; lastPicked = nil }
    func stopSelecting() { picked = nil; lastPicked = nil }

    func pickAll() {
        picked = ids(assets)
        lastPicked = nil
    }

    func pick(_ asset: PHAsset) {
        let id = asset.localIdentifier
        var all = picked ?? []
        if all.remove(id) == nil { all.insert(id) }
        picked = all
        lastPicked = id
    }

    /// Everything from the last photo picked to the one at `place`, both included. The first pick starts from the frame
    /// if the person put it somewhere, else it is just that one.
    func pick(to place: Int) {
        guard let end = asset(place) else { return }
        let start = lastPicked.flatMap { index(of: $0) } ?? (picked == nil && placed ? cursor : nil) ?? place
        var all = picked ?? []
        for n in min(start, place)...max(start, place) { all.insert(assets.object(at: n).localIdentifier) }
        picked = all
        lastPicked = end.localIdentifier
    }

    // MARK: Marking

    func asset(_ index: Int?) -> PHAsset? {
        guard let index, index >= 0, index < assets.count else { return nil }
        return assets.object(at: index)
    }

    func mark(_ asset: PHAsset, _ mark: Mark) {
        let id = asset.localIdentifier, old = marks[id] ?? .none
        undos.append(Step(at: id, old: [id: old]))
        canUndo = true
        set([id: old.applying(mark)])
    }

    /// The photos `keep` would reject.
    func rejectable(keeping asset: PHAsset) -> [String] { together.rejectable(keeping: asset.localIdentifier, marks: marks) }

    /// Keeps this photo and rejects the others of its moment nobody has marked, as one step to undo.
    func keep(_ asset: PHAsset) {
        reject(rejectable(keeping: asset), at: asset)
    }

    /// The photos `rejectMoment` would reject.
    func unmarked(with asset: PHAsset) -> [String] { together.unmarked(with: asset.localIdentifier, marks: marks) }

    /// Rejects every photo of this moment nobody has marked, this one too, as one step to undo.
    func rejectMoment(_ asset: PHAsset) { reject(unmarked(with: asset), at: asset) }

    /// Only for photos without marks: undo gives them none back.
    private func reject(_ ids: [String], at asset: PHAsset) {
        guard !ids.isEmpty else { return }
        undos.append(Step(at: asset.localIdentifier, old: Dictionary(uniqueKeysWithValues: ids.map { ($0, .none) })))
        canUndo = true
        set(Dictionary(uniqueKeysWithValues: ids.map { ($0, MarkState(label: nil, rating: 0, rejected: true)) }))
    }

    /// Where the next moment starts, after the one this place is in.
    func nextMoment(after place: Int) -> Int? {
        guard let id = asset(place)?.localIdentifier else { return nil }
        let run = Set(together.run(of: id))
        return (place + 1..<max(place + 1, assets.count)).first { !run.contains(assets.object(at: $0).localIdentifier) }
    }

    /// Takes back the last mark and says where that photo is, if it is in view.
    func undo() -> Int? {
        guard let last = undos.popLast() else { return nil }
        canUndo = !undos.isEmpty
        set(last.old)
        if kind.byMarks, viewing == nil { reload() }
        return index(of: last.at)
    }

    /// The marked photos a clear is about: the ones shown while colors or stars are picked out, else all of them.
    private var clearable: [String: MarkState] {
        let shown = filter == MarkFilter() ? present : ids(assets)
        return marks.filter { shown.contains($0.key) }
    }
    func clearCount(_ what: ClearMarks) -> Int { what.count(in: MarkTally(clearable.values)) }

    /// Takes marks off many photos, as one step to undo. No photo is touched.
    func clear(_ what: ClearMarks) {
        let old = clearable.filter { what.applied(to: $0.value) != $0.value }
        guard !old.isEmpty else { return }
        undos.append(Step(at: asset(cursor)?.localIdentifier ?? "", old: old))
        canUndo = true
        set(old.mapValues(what.applied))
        guard kind.byMarks else { return }
        reload()
        if assets.count == 0 { show(before) }
    }

    private func set(_ changes: [String: MarkState]) {
        var all = marks
        for (id, new) in changes {
            all[id] = new.isEmpty ? nil : new
            present.insert(id)
        }
        marks = all
        countMarks()
        if !store.set(changes.mapValues { $0.isEmpty ? nil : .init(marks: $0, pending: false) }) {
            problem = "That mark couldn't be saved. This \(ThisDevice.name) may be out of space."
        }
    }

    func index(of id: String) -> Int? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let found = assets.index(of: asset)
        return found == NSNotFound ? nil : found
    }

    func closeViewer() {
        viewing = nil
        if kind.byMarks || kind == .together { reload() }          // ones taken back leave only now, so nothing jumps mid-swipe
    }

    // MARK: Deleting

    func deletePicked() { delete(PHAsset.fetchAssets(withLocalIdentifiers: Array(picked ?? []), options: nil)) }
    func deleteRejected() { delete(fetch(.rejected)) }
    func delete(_ asset: PHAsset) { delete(PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil)) }

    /// The person wants iOS to be asked again, after it didn't ask last time.
    func askAgain(_ ids: [String]) { delete(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil), again: true) }

    /// iOS asks first, every time; there is no way around its question. Nothing is forgotten unless it was deleted.
    private func delete(_ going: PHFetchResult<PHAsset>, again: Bool = false) {
        guard !deleting else { return }
        var list: [PHAsset] = []
        going.enumerateObjects { asset, _, _ in if asset.canPerform(.delete) { list.append(asset) } }
        let locked = going.count - list.count
        guard !list.isEmpty else {
            problem = "Photos doesn't let other apps delete \(going.count == 1 ? "this one" : "these"). Synced and shared photos are like that."
            return
        }
        let big = bigRAWs(in: list)
        list.removeAll { big.contains($0.localIdentifier) }
        guard !list.isEmpty else { heldBack = Array(big); return }
        if unanswered > 0 { unasked = true; return }                // another try would only wait behind the first
        if !again, UserDefaults.standard.bool(forKey: Self.silentKey) { choosing = list.map(\.localIdentifier); return }
        attempts += 1
        let attempt = attempts
        waiting = attempt
        asked = false
        let ids = list.map(\.localIdentifier)
        let wasPicked = picked.map { !$0.isEmpty && $0.isSuperset(of: ids) } ?? false     // asked now: the library's own news may empty it first
        // On a real iPhone iOS never showed its question and never answered, which left the button dead. The question
        // belongs to iOS's own photo service, so closing Winnow doesn't free it; restarting the iPhone starts that
        // service afresh. It can still turn up later, and then its answer counts as usual.
        giveBack(attempt, after: 12)
        Task {
            unanswered += 1
            defer {                                                 // answered, whatever the answer: iOS does ask
                unanswered -= 1
                unasked = false
                UserDefaults.standard.removeObject(forKey: Self.silentKey)
                if waiting == attempt { waiting = nil }
            }
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(list as NSArray) }
                let gone = Set(ids)
                undos = undos.compactMap { step in
                    var step = step
                    step.old = step.old.filter { !gone.contains($0.key) }
                    return step.old.isEmpty ? nil : step
                }
                canUndo = !undos.isEmpty
                set(Dictionary(uniqueKeysWithValues: ids.filter { marks[$0] != nil }.map { ($0, .none) }))
                together.remove(gone)
                counts[.together] = together.count
                if wasPicked { stopSelecting() }
                refresh()
                if !big.isEmpty { heldBack = Array(big) } else if locked > 0 { problem = "\(locked) stayed: Photos doesn't let other apps delete synced or shared photos." }
            } catch {
                // Asked twice, answered twice: the second time the photos are already gone, and that is no problem.
                let left = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).count
                if left > 0, (error as? PHPhotosError)?.code != .userCancelled { problem = error.localizedDescription }
            }
        }
    }

    /// The RAW photos of 40 megapixels and up. Developers report, and Apple knows (FB18720533), that one 48 MP RAW in a
    /// delete can keep iOS from ever asking, and that every later delete then hangs too, until a restart. Which ones do
    /// it can't be told without reading the whole file, so all of them stay out. Photos itself can delete them.
    private func bigRAWs(in list: [PHAsset]) -> Set<String> {
        let big = list.filter { $0.pixelWidth * $0.pixelHeight >= 40_000_000 }
        guard !big.isEmpty else { return [] }
        let raws = fetch(.raw)
        return Set(big.filter { raws.contains($0) }.map(\.localIdentifier))
    }

    static let albumName = "Winnow Rejects"

    /// The way around when iOS never asks: Photos deletes from an album with its own question. Adding to an album
    /// needs no question and deletes nothing. The album holds only this delete: older leftovers would go along.
    func putInAlbum(_ ids: [String]) {
        Task {
            do {
                let list = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                let named = PHFetchOptions()
                named.predicate = NSPredicate(format: "localizedTitle == %@", Self.albumName)
                let old = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: named).firstObject
                try await PHPhotoLibrary.shared().performChanges {
                    if let old, let album = PHAssetCollectionChangeRequest(for: old) {
                        album.removeAssets(PHAsset.fetchAssets(in: old, options: nil))
                        album.addAssets(list)
                    } else {
                        PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: Self.albumName).addAssets(list)
                    }
                }
                inAlbum = true
            } catch { problem = "The album couldn't be made. \(error.localizedDescription)" }
        }
    }

    /// A system question covers the app: the one about deleting, when a delete is waiting.
    func covered() { if deleting { asked = true } }

    /// Winnow is in front again. After an answer iOS reports at once; if it doesn't, what covered the app was something
    /// else, such as Control Center, and the button must not stay gray for good.
    func uncovered() {
        guard let waiting, asked else { return }
        asked = false
        giveBack(waiting, after: 12)
    }

    private func giveBack(_ attempt: Int, after seconds: Int) {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard waiting == attempt, !asked else { return }
            waiting = nil
            UserDefaults.standard.set(true, forKey: Self.silentKey)
            unasked = true
        }
    }

    /// The library changed, here or in Photos. The photo being looked at stays; if it left, its neighbor takes over.
    private func refresh() { count(); reload() }

    private func reload() {
        let here = viewing ?? cursor, looking = viewing != nil, id = asset(here)?.localIdentifier
        assets = fetch(kind)
        if !kind.byMarks { counts[kind] = assets.count }
        if let old = picked, !old.isEmpty {                 // never keep hold of a photo that is no longer in view
            var still: Set<String> = []
            PHAsset.fetchAssets(withLocalIdentifiers: Array(old), options: nil).enumerateObjects { asset, _, _ in
                if self.assets.contains(asset) { still.insert(asset.localIdentifier) }
            }
            picked = still
        }
        guard let here else { return }
        let now = id.flatMap { index(of: $0) } ?? (assets.count == 0 ? nil : min(here, assets.count - 1))
        cursor = now
        if asset(now)?.localIdentifier != id { placed = false }
        if looking { viewing = now }
    }
}

extension PhotosSession: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ change: PHChange) {
        Task { @MainActor in
            guard change.changeDetails(for: self.assets) != nil else { return }
            self.refresh()
        }
    }
}

// MARK: - Screens

struct PhotosView: View {
    @State private var session = PhotosSession()
    @State private var clearing: ClearMarks?
    /// An iPhone on its side has no height for a second row of chips.
    @Environment(\.verticalSizeClass) private var heightClass
    @AppStorage(ThumbSize.key) private var size = ThumbSize.medium
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(session.picked.map { $0.isEmpty ? "Select Photos" : "\($0.count) selected" } ?? "On This \(ThisDevice.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if session.picked != nil { Button("Done") { session.stopSelecting() }.fontWeight(.semibold) }
                        else { Button("Close") { session.close(); dismiss() } }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        if session.picked == nil { KeysButton { session.showingKeys = true } }
                        // Only here: screenshots are often all clutter, and other photos deserve a look first.
                        if session.picked != nil, session.kind == .screenshots {
                            Button("Select All") { session.pickAll() }.disabled(session.picked?.count == session.assets.count)
                        }
                        if session.picked == nil { Button("Select") { session.select() }.disabled(session.assets.count == 0) }
                        Menu {
                            Picker("Thumbnails", selection: $size) { ForEach(ThumbSize.allCases) { Text($0.name).tag($0) } }
                        } label: { Label("Thumbnail size", systemImage: "square.grid.3x3") }
                    }
                }
        }
        .accessibilityHidden(session.viewing != nil)
        .overlay { if session.viewing != nil { PhotosViewer(session: session) } }
        .sheet(isPresented: $session.showingKeys) { KeysSheet(place: .photos) }
        .clearMarksAlert($clearing, count: session.clearCount) { session.clear($0) }
        .task { await session.open() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { session.uncovered() } else { session.covered() } }
        .alert("iOS didn't ask", isPresented: $session.unasked) { } message: {
            Text("iOS has to ask before Winnow deletes, and it didn't. Nothing is deleted, and your rejects are saved. Restarting your \(ThisDevice.name) may clear this.\n\nCan't restart now? Swipe Winnow away in the app switcher and open it again. Then tap Delete, and Winnow offers another way.")
        }
        .alert("iOS didn't ask last time", isPresented: Binding(get: { session.choosing != nil }, set: { if !$0 { session.choosing = nil } }), presenting: session.choosing) { ids in
            Button("Ask Again") { session.askAgain(ids) }
            Button("Put in an Album") { session.putInAlbum(ids) }
            Button("Cancel", role: .cancel) { }
        } message: { ids in
            Text("If you restarted your \(ThisDevice.name), ask again. If not, Winnow can put \(ids.count == 1 ? "the photo" : "the \(ids.count) photos") in an album, and you delete from there in Photos.")
        }
        .alert("Large RAW photos need Photos", isPresented: Binding(get: { session.heldBack != nil }, set: { if !$0 { session.heldBack = nil } }), presenting: session.heldBack) { ids in
            Button("Put in an Album") { session.putInAlbum(ids) }
            Button("Not Now", role: .cancel) { }
        } message: { ids in
            Text("iOS can get stuck when another app deletes RAW photos this large, so Winnow left \(ids.count == 1 ? "one" : "\(ids.count)") alone. Winnow can put \(ids.count == 1 ? "it" : "them") in an album, and you delete from there in Photos.")
        }
        .alert("They're in “\(PhotosSession.albumName)”", isPresented: $session.inAlbum) { } message: {
            Text("In Photos, open that album. Tap Select, then Select All. Then tap the trash and choose Delete, not Remove from Album.")
        }
        .alert("That didn't work", isPresented: Binding(get: { session.problem != nil }, set: { if !$0 { session.problem = nil } })) { } message: {
            Text(session.problem ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        switch session.access {
        case .unknown: ProgressView()
        case .denied:
            ContentUnavailableView {
                Label("Winnow can't see your photos", systemImage: "lock")
            } description: {
                Text("In Settings, tap Photos and choose Full Access. Your photos stay on this \(ThisDevice.name): Winnow sends them nowhere.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        case .allowed, .some:
            VStack(spacing: 0) {
                chips
                if session.access == .some {
                    Text("You let Winnow see only some photos. To cull them all, choose Full Access in Settings ▸ Winnow ▸ Photos.")
                        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8)
                }
                if session.picked == nil, let last = session.leftOff { goOn(last) }
                if session.assets.count == 0 { empty } else { PhotosGrid(session: session, size: $size) }
            }
            .safeAreaInset(edge: .bottom) {
                if let picked = session.picked {
                    deleteBar(picked.count == 1 ? "Delete Photo…" : "Delete \(picked.count) Photos…", session.deletePicked).disabled(picked.isEmpty)
                } else if session.kind != .labeled, let n = session.counts[.rejected], n > 0 { deleteBar(n == 1 ? "Delete 1 Rejected…" : "Delete All \(n) Rejected…", session.deleteRejected) }
            }
        }
    }

    private func goOn(_ last: PhotosSession.LeftOff) -> some View {
        Button { session.goOn() } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.forward.circle.fill").foregroundStyle(.tint)
                Text("Go On Where You Left Off").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(last.date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
            }
            .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    /// What the photos are on top, and below it the person's own marks, once there are any.
    @ViewBuilder private var chips: some View {
        let kinds = PhotosSession.Kind.allCases.filter { !$0.byMarks }
        if !hasMarks { chipRow { ForEach(kinds) { chip($0) } } }
        else if heightClass == .compact {
            HStack(spacing: 0) { chipRow { ForEach(kinds) { chip($0) }; markChips }; undoAndClear }
        } else {
            VStack(spacing: 0) {
                chipRow { ForEach(kinds) { chip($0) } }
                HStack(spacing: 0) { chipRow { markChips }; undoAndClear }.padding(.top, -6)
            }
        }
    }

    /// Stays while there is something to undo, or the marks just cleared couldn't be brought back.
    private var hasMarks: Bool { session.tally.marked > 0 || session.canUndo || session.kind.byMarks }

    private func chipRow(@ViewBuilder _ chips: @escaping () -> some View) -> some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8, content: chips).padding(.horizontal, 12).padding(.vertical, 8)
            }
            .onChange(of: session.kind) { _, kind in withAnimation { scroll.scrollTo(kind.id, anchor: .center) } }
        }
    }

    @ViewBuilder private var markChips: some View {
        chip(.rejected)             // first: deleting them is what most people come for
        ForEach(ColorLabel.allCases) { color in
            let n = session.tally.colors[color] ?? 0, on = session.filter.colors.contains(color)
            if n > 0 || on {
                Button { session.toggle(color) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(color.color).frame(width: 16, height: 16)
                        Text(n.formatted())
                    }
                    .chipFace(on: false)
                    .overlay { if on { Capsule().strokeBorder(.white, lineWidth: 2) } }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(color.name), \(n)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        if session.tally.starred > 0 || session.filter.minRating > 0 {
            let least = session.filter.minRating
            Menu {
                Picker("Stars", selection: Binding(get: { least }, set: { session.showStars($0) })) {
                    Text("Any").tag(0)
                    ForEach(Array((1...5).reversed()), id: \.self) { Text(PhotoFilter.starsTitle($0)).tag($0) }
                }
            } label: { Text(least == 0 ? "Stars" : least == 5 ? "5★" : "\(least)★ and up").chipFace(on: least > 0) }
            .accessibilityLabel("Filter by stars")
        }
        chip(.labeled)
    }

    private var undoAndClear: some View {
        HStack(spacing: 0) {
            Divider().frame(height: 24)
            Button { if let back = session.undo() { session.place(back) } } label: {
                Image(systemName: "arrow.uturn.backward").fontWeight(.semibold).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(!session.canUndo)
            .accessibilityLabel("Undo")
            Menu {
                Section(session.filter == MarkFilter() ? "Every marked photo" : "Only the photos shown") {
                    ForEach(ClearMarks.allCases) { what in Button(what.title) { clearing = what }.disabled(session.clearCount(what) == 0) }
                }
            } label: { Text("Clear").fontWeight(.semibold).frame(minHeight: 44).contentShape(Rectangle()) }
            .disabled(session.tally.marked == 0)
        }
        .font(.callout).padding(.trailing, 14)
    }

    private func chip(_ kind: PhotosSession.Kind) -> some View {
        let on = session.kind == kind && session.filter == MarkFilter()
        return Button { if kind.byMarks { session.toggle(kind) } else { session.show(kind) } } label: {
            Text(kind.name + (session.counts[kind].map { " \($0.formatted())" } ?? "")).chipFace(on: on)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var empty: some View {
        Group {
            if session.counts[session.kind] == nil { ProgressView("Looking for photos taken together…") }
            else {
                ContentUnavailableView {
                    Label(nothing, systemImage: "photo.on.rectangle")
                } description: {
                    if session.kind == .raw { Text("There are no RAW photos in this \(ThisDevice.name)'s library that Winnow may see.") }
                    if session.kind == .together { Text("Photos taken within a few seconds of each other show here, so you can keep the best one.") }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var nothing: String {
        switch session.kind {
        case .labeled: "Nothing has \(session.filter == MarkFilter() ? "a color" : "those marks")"
        case .rejected: "Nothing rejected"
        case .raw: "No RAW photos"
        case .together: "No photos taken together"
        case .screenshots: "No screenshots"
        case .all: "No photos"
        }
    }

    private func deleteBar(_ title: String, _ delete: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            Button(role: .destructive, action: delete) {
                HStack(spacing: 10) {
                    if session.deleting { ProgressView() }
                    Text(session.deleting ? "Waiting for iOS to ask…" : title).fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large).disabled(session.deleting)
            Text("They stay in Recently Deleted in Photos for up to 30 days.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }
}

private extension View {
    func chipFace(on: Bool) -> some View {
        font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 38)
            .background(on ? Color.accentColor : Color.white.opacity(0.1), in: Capsule())
            .foregroundStyle(on ? Color.white : Color.primary)
    }
}

private struct PhotosGrid: View {
    let session: PhotosSession
    @Binding var size: ThumbSize

    var body: some View {
        GeometryReader { geo in
            let columns = size.columns(in: geo.size.width - 12)
            let side = (geo.size.width - 12 - CGFloat(columns - 1) * 4) / CGFloat(columns)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                        ForEach(0..<session.assets.count, id: \.self) { n in
                            if let asset = session.asset(n) { tile(asset, n, side) }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: session.viewing) { old, new in if let new, old != nil { scroll.scrollTo(new, anchor: .center) } }
                .onChange(of: session.cursor) { _, new in
                    if let new, session.viewing == nil { withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(new) } }
                }
            }
            .background { if session.viewing == nil { ShiftClicks() } }
            .background { if session.viewing == nil { keys(columns) } }
            .simultaneousGesture(MagnifyGesture().onEnded { pinch in
                if pinch.magnification > 1.2, let larger = size.larger { size = larger }
                if pinch.magnification < 0.8, let smaller = size.smaller { size = smaller }
            })
        }
    }

    private func keys(_ columns: Int) -> some View {
        PhotosKeys(mark: mark, move: move,
                   row: { rows in
                       guard let at = session.cursor else { move(1); return }
                       if let to = GridMath.row(from: at, by: rows, columns: columns, count: session.assets.count) { session.place(to) }
                   },
                   toggle: { if session.asset(session.cursor) != nil { session.viewing = session.cursor } },
                   showKeys: { session.showingKeys = true },
                   undo: { if let back = session.undo() { session.place(back) } },
                   stopSelecting: session.picked == nil ? nil : { session.stopSelecting() })
    }

    private func move(_ step: Int) {
        guard session.assets.count > 0 else { return }
        session.place(session.cursor.map { min(max($0 + step, 0), session.assets.count - 1) } ?? 0)
    }

    private func mark(_ mark: Mark) {
        guard let asset = session.asset(session.cursor) else { return }
        session.mark(asset, mark)
        if Pref.advanceAfterLabel { move(1) }
    }

    private func tile(_ asset: PHAsset, _ n: Int, _ side: CGFloat) -> some View {
        let marks = session.marks[asset.localIdentifier] ?? .none
        let picked = session.picked.map { $0.contains(asset.localIdentifier) }
        let run = session.kind == .together ? session.together.run(of: asset.localIdentifier) : []
        let starts = run.first == asset.localIdentifier         // shows where one moment ends and the next begins
        return Button {
            if ShiftClicks.take() { session.pick(to: n) } else if picked != nil { session.pick(asset) } else { session.viewing = n }
        } label: {
            AssetImage(asset: asset, pixels: side * 3, fill: true, manager: session.images)
                // After a delete a place holds another photo, so the picture belongs to the photo, not the place.
                .id(asset.localIdentifier)
                .frame(width: side, height: side).clipped()
                .opacity(marks.rejected ? 0.35 : 1)
                .overlay(alignment: .topLeading) { MarkBadge(marks: marks).padding(5) }
                .overlay(alignment: .bottomLeading) {
                    if starts {
                        Label("\(run.count)", systemImage: "square.stack").font(.caption.weight(.semibold)).monospacedDigit()
                            .padding(4).background(.black.opacity(0.6), in: Capsule()).padding(5)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let picked {
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle").font(.title3)
                            .symbolRenderingMode(.palette).foregroundStyle(.white, picked ? Color.accentColor : .clear)
                            .shadow(radius: 2).padding(5)
                    }
                }
                .overlay {
                    if picked == true { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
                    else if picked == nil, n == session.cursor { Rectangle().strokeBorder(.white, lineWidth: 3) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if picked != nil { Button("Select to Here", systemImage: "arrow.left.and.right") { session.pick(to: n) } }
            else { Button("Select", systemImage: "checkmark.circle") { session.pick(asset) } }
        }
        .accessibilityAddTraits(picked == true ? .isSelected : [])
        .accessibilityLabel("Photo, \(asset.creationDate?.formatted(date: .long, time: .shortened) ?? "no date")\(marks.rejected ? ", rejected" : "")\(starts ? ", first of \(run.count) taken together" : "")")
    }
}

private struct MarkBadge: View {
    let marks: MarkState
    var body: some View {
        if !marks.isEmpty {
            HStack(spacing: 4) {
                if marks.rejected { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                if let color = marks.label.flatMap(ColorLabel.init(rawValue:)) { Circle().fill(color.color).frame(width: 14, height: 14) }
                if marks.rating > 0 { Text("\(marks.rating)★").fontWeight(.semibold).foregroundStyle(.yellow) }
            }
            .font(.caption).padding(4).background(.black.opacity(0.6), in: Capsule())
        }
    }
}

/// One photo's picture: a soft one at once, then the sharp one, from iCloud when it isn't on the device.
private struct AssetImage: View {
    let asset: PHAsset
    let pixels: CGFloat
    let fill: Bool
    let manager: PHImageManager
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            else if failed { Label("Couldn't load", systemImage: "icloud.slash").foregroundStyle(.secondary).labelStyle(.iconOnly) }
            else if fill { Color.white.opacity(0.05) } else { ProgressView().controlSize(.large) }
        }
        .task(id: "\(asset.localIdentifier) \(Int(pixels))") { await load() }
    }

    private func load() async {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = fill ? .fast : .exact
        let request = Request(manager)
        let pictures = AsyncStream<(UIImage?, Bool)> { stream in
            request.id = manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                              contentMode: fill ? .aspectFill : .aspectFit, options: options) { picture, info in
                let more = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                stream.yield((picture, more))
                if !more { stream.finish() }
            }
            stream.onTermination = { reason in if case .cancelled = reason { request.cancel() } }
        }
        for await (picture, more) in pictures {
            if more, image != nil { continue }                 // zooming in never goes soft first
            if let picture { image = picture; failed = false } else if !more, image == nil { failed = true }
        }
    }

    private final class Request: @unchecked Sendable {
        let manager: PHImageManager
        var id: PHImageRequestID = PHInvalidImageRequestID
        init(_ manager: PHImageManager) { self.manager = manager }
        func cancel() { manager.cancelImageRequest(id) }
    }
}

/// One photo large: swipe for the next, pinch or double-tap to check focus, mark with the same bar as anywhere.
private struct PhotosViewer: View {
    @Bindable var session: PhotosSession
    @GestureState(resetTransaction: Transaction(animation: Self.slide)) private var drag: CGFloat = 0
    @State private var zoom: CGFloat = 1
    @State private var shift = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var pan = CGSize.zero
    @State private var viewSize = CGSize.zero
    /// The next photo keeps the zoom and the spot, as on the Mac: a key went there, to compare the same detail.
    @State private var comparing = false

    /// An iPhone on its side has no room for the strip.
    @Environment(\.verticalSizeClass) private var heightClass

    private static var slide: Animation { .spring(response: 0.25, dampingFraction: 0.95) }
    private var here: Int { session.viewing ?? 0 }
    private var asset: PHAsset? { session.asset(session.viewing) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                pages
                if session.kind == .together, heightClass != .compact { TogetherStrip(session: session, keep: keep, rejectAll: rejectAll) }
                MarkBar(marks: asset.map { session.marks[$0.localIdentifier] ?? .none }) { mark($0) }
            }
        }
        .onChange(of: asset?.localIdentifier) { _, _ in           // after a delete the place stays, the photo changes
            if comparing { settle(viewSize) } else { zoom = 1; shift = .zero }
            comparing = false
        }
        .background {
            PhotosKeys(viewer: true, mark: { mark($0, comparing: true) }, move: { move($0, comparing: true) }, row: { move($0, comparing: true) },
                       toggle: session.closeViewer, showKeys: { session.showingKeys = true }, zoom: { toggleZoom(at: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)) })
        }
    }

    private var pages: some View {
        GeometryReader { geo in
            ZStack {
                ForEach([here - 1, here, here + 1].filter { session.asset($0) != nil }, id: \.self) { n in
                    if let asset = session.asset(n) {
                        let current = n == here
                        AssetImage(asset: asset, pixels: current && zoom > 1 ? 6000 : 2048, fill: false, manager: session.images)
                            .id(asset.localIdentifier)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(current ? max(1, zoom * pinch) : 1)
                            .offset(current ? CGSize(width: shift.width + pan.width, height: shift.height + pan.height) : .zero)
                            .offset(x: CGFloat(n - here) * geo.size.width + drag)
                            .accessibilityHidden(!current)
                            .accessibilityLabel("Photo \(n + 1) of \(session.assets.count)")
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onChange(of: geo.size, initial: true) { _, size in viewSize = size; settle(size) }
            .onTapGesture(count: 2) { toggleZoom(at: $0) }
            .gesture(DragGesture(minimumDistance: 12)
                .updating($pan) { value, pan, _ in if zoom > 1 { pan = value.translation } }
                .updating($drag) { value, drag, _ in
                    if zoom == 1, drag != 0 || abs(value.translation.width) > abs(value.translation.height) { drag = value.translation.width }
                }
                .onEnded { value in
                    let t = value.translation, flick = value.predictedEndTranslation
                    if zoom > 1 { shift.width += t.width; shift.height += t.height; withAnimation(Self.slide) { settle(geo.size) }; return }
                    if t.height > 120 || flick.height > 400, t.height > abs(t.width) { session.closeViewer(); return }
                    move(SwipeMath.step(moved: t.width, flick: flick.width, width: geo.size.width))
                })
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, pinch, _ in pinch = value.magnification }
                .onEnded { value in
                    zoom = min(8, max(1, zoom * value.magnification))
                    withAnimation(Self.slide) { settle(geo.size) }
                })
        }
        .ignoresSafeArea(edges: .horizontal)
        .clipped()
    }

    private func toggleZoom(at point: CGPoint) {
        withAnimation(Self.slide) {
            if zoom > 1 { zoom = 1; shift = .zero; return }
            shift = ZoomMath.offset(zoomingAt: point, from: 1, .zero, to: 4, view: viewSize)
            zoom = 4
            settle(viewSize)
        }
    }

    /// Keeps a zoomed photo's edges from being dragged into the middle of the screen.
    private func settle(_ view: CGSize) {
        guard zoom > 1.05, let asset else { zoom = 1; shift = .zero; return }
        let fitted = ZoomMath.fitted(CGSize(width: asset.pixelWidth, height: asset.pixelHeight), in: view)
        shift = ZoomMath.clamped(shift, scale: zoom, fitted: fitted, view: view)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            icon("square.grid.2x2", "Back to all photos") { session.closeViewer() }
            VStack(alignment: .leading, spacing: 2) {
                Text(asset?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "No date").font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                Text("\(here + 1) of \(session.assets.count)" + (asset.map { "  ·  \($0.pixelWidth) × \($0.pixelHeight)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            KeysButton { session.showingKeys = true }
            icon("trash", "Delete this photo") { if let asset { session.delete(asset) } }.disabled(session.deleting)
            icon("arrow.uturn.backward", "Undo") { undo() }.disabled(!session.canUndo)
                .keyboardShortcut("z", modifiers: .command)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
            .accessibilityLabel(label)
    }

    private func mark(_ mark: Mark, comparing: Bool = false) {
        guard let asset else { return }
        session.mark(asset, mark)
        if Pref.advanceAfterLabel { move(1, comparing: comparing) }
    }

    /// On to the next moment: this one is decided.
    private func keep() {
        guard let asset, !session.rejectable(keeping: asset).isEmpty else { return }
        session.keep(asset)
        goToNextMoment()
    }

    private func rejectAll() {
        guard let asset, !session.unmarked(with: asset).isEmpty else { return }
        session.rejectMoment(asset)
        goToNextMoment()
    }

    private func goToNextMoment() {
        guard let at = session.viewing else { return }
        if let next = session.nextMoment(after: at) { withAnimation(Self.slide) { session.viewing = next } }
    }

    private func undo() {
        if let back = session.undo() { withAnimation(Self.slide) { session.viewing = back } }
    }

    private func move(_ step: Int, comparing: Bool = false) {
        guard step != 0, session.asset(here + step) != nil else { return }
        self.comparing = comparing && zoom > 1
        // Zoomed in, the next photo takes this one's place at once: sliding would lose the spot.
        withAnimation(self.comparing ? nil : Self.slide) { session.viewing = here + step }
    }
}

/// The photos of one moment, under the large one: tap one to see it, then keep the best. All of them show, so nothing is
/// rejected unseen.
private struct TogetherStrip: View {
    let session: PhotosSession
    let keep: () -> Void
    let rejectAll: () -> Void

    var body: some View {
        let asset = session.asset(session.viewing)
        let run = asset.map { session.together.run(of: $0.localIdentifier) } ?? []
        let others = asset.map { session.rejectable(keeping: $0).count } ?? 0, all = asset.map { session.unmarked(with: $0).count } ?? 0
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if let asset, let n = run.firstIndex(of: asset.localIdentifier) {
                    Label("\(n + 1) of \(run.count)", systemImage: "square.stack")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                // Its place stays when there is nothing left to reject, so the strip never jumps.
                // With this photo marked to keep, it would do the same as the button beside it.
                if all != others {
                    Button(action: rejectAll) { HStack(spacing: 6) { Text(TakenTogether.rejectAllTitle(all, of: run.count)); KeyHint(key: "⇧X") } }
                        .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        .buttonStyle(.bordered).tint(.red)
                        .background { RejectAllKeys(reject: rejectAll) }
                }
                Button(action: keep) { HStack(spacing: 6) { Text("Keep This, Reject \(others)"); KeyHint(key: "K") } }
                    .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .buttonStyle(.bordered).tint(.white).keyboardShortcut("k", modifiers: [])
                    .opacity(others > 0 ? 1 : 0).disabled(others == 0).accessibilityHidden(others == 0)
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) { ForEach(run, id: \.self) { thumb($0, current: $0 == asset?.localIdentifier) } }
                }
                .frame(height: 52)
                .onChange(of: asset?.localIdentifier, initial: true) { _, id in if let id { scroll.scrollTo(id, anchor: .center) } }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: 700).frame(maxWidth: .infinity)
        .background(.ultraThinMaterial.opacity(0.9))
    }

    @ViewBuilder private func thumb(_ id: String, current: Bool) -> some View {
        if let at = session.index(of: id), let asset = session.asset(at) {
            let marks = session.marks[id] ?? .none
            Button { session.viewing = at } label: {
                AssetImage(asset: asset, pixels: 156, fill: true, manager: session.images)
                    .frame(width: 52, height: 52).clipped()
                    .opacity(marks.rejected ? 0.35 : 1)
                    .overlay(alignment: .topTrailing) { MarkBadge(marks: marks).scaleEffect(0.8, anchor: .topTrailing) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.accentColor, lineWidth: current ? 3 : 0))      // white is lost on a pale photo
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Photo \(at + 1)\(marks.rejected ? ", rejected" : "")")
            .accessibilityAddTraits(current ? .isSelected : [])
        }
    }
}

/// A hardware keyboard's keys for this screen, the same ones a card's photos have (`KeyboardKeys`).
private struct PhotosKeys: View {
    var viewer = false
    let mark: (Mark) -> Void
    let move: (Int) -> Void
    /// Up and down: a row in the grid, one photo when it is large.
    let row: (Int) -> Void
    /// Between the grid and the one photo.
    let toggle: () -> Void
    let showKeys: () -> Void
    /// The viewer has a button for this, with the same key.
    var undo: (() -> Void)?
    var zoom: (() -> Void)?
    /// Set while photos are being selected: only Esc works then, and Shift is still noticed.
    var stopSelecting: (() -> Void)?

    var body: some View {
        ZStack {
            if let stopSelecting { key(.escape, stopSelecting) } else { keys }
            KeyCatcher(caught)
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private var caught: [String: () -> Void] {
        if let stopSelecting { return [UIKeyCommand.inputEscape: stopSelecting] }
        return [UIKeyCommand.inputRightArrow: { move(1) }, UIKeyCommand.inputLeftArrow: { move(-1) },
                UIKeyCommand.inputDownArrow: { row(1) }, UIKeyCommand.inputUpArrow: { row(-1) },
                " ": toggle, viewer ? UIKeyCommand.inputEscape : "\r": toggle]
    }

    private var keys: some View {
        Group {
            ForEach(ColorLabel.allCases) { label in key(KeyEquivalent(Character("\(label.rawValue)"))) { mark(.label(label)) } }
            ForEach(RejectKeys.all, id: \.self) { k in key(KeyEquivalent(k)) { mark(.reject) } }
            key(.rightArrow) { move(1) }
            key(.leftArrow) { move(-1) }
            key(.downArrow) { row(1) }
            key(.upArrow) { row(-1) }
            key(.space, toggle)
            key(viewer ? .escape : .return, toggle)
            KeysListKey(show: showKeys)
            if let zoom { key("z", zoom) }
            if let undo { Button("", action: undo).keyboardShortcut("z", modifiers: .command) }
        }
    }

    private func key(_ key: KeyEquivalent, _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(key, modifiers: [])
    }
}
