import SwiftUI
import Photos

/// The photos already on this iPhone or iPad, seen through Apple's Photos library. Marks live in Winnow (Photos has no
/// place for colors), and photos leave only through iOS's own question, into Recently Deleted for 30 days.
@MainActor @Observable
final class PhotosSession: NSObject {
    enum Kind: String, CaseIterable, Identifiable {
        case raw, all, screenshots, rejected
        var id: String { rawValue }
        var name: String {
            switch self {
            case .raw: "RAW"
            case .all: "All Photos"
            case .screenshots: "Screenshots"
            case .rejected: "Rejected"
            }
        }
    }
    enum Access { case unknown, allowed, some, denied }

    private(set) var access = Access.unknown
    private(set) var kind = Kind.all
    /// Newest first. Photos hands these out as they are asked for, so a library of any size opens at once.
    private(set) var assets = PHFetchResult<PHAsset>()
    private(set) var counts: [Kind: Int] = [:]
    private(set) var marks: [String: MarkState] = [:]
    /// The place in `assets` of the photo shown large.
    var viewing: Int? { didSet { if let viewing { place(viewing) } } }
    /// The place with the white frame in the grid: the last photo looked at, or where the arrow keys went.
    private(set) var cursor: Int?
    /// The person put the frame there, and the same photo is still in it. Only then may a Shift-click start from it.
    @ObservationIgnored private var placed = false
    /// Photos picked to delete together, by Photos' own ids: places shift when the library changes. nil when not selecting.
    private(set) var picked: Set<String>?
    /// The last photo picked, where "to here" starts.
    @ObservationIgnored private var lastPicked: String?
    var problem: String?
    /// Which delete iOS is being asked about; nil when none is waiting.
    private(set) var waiting: Int?
    var deleting: Bool { waiting != nil }
    /// iOS's question is, or was, on screen for the waiting delete.
    @ObservationIgnored private var asked = false
    @ObservationIgnored private var attempts = 0

    @ObservationIgnored private let store = CameraMarks(file: MarkStore.defaultDirectory.appendingPathComponent("photos-marks.json"))
    @ObservationIgnored private var undos: [(id: String, marks: MarkState)] = []
    private(set) var canUndo = false
    @ObservationIgnored let images = PHCachingImageManager()
    @ObservationIgnored private var watching = false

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
    }

    func close() {
        if watching { PHPhotoLibrary.shared().unregisterChangeObserver(self); watching = false }
        images.stopCachingImagesForAllAssets()
    }

    func show(_ kind: Kind) {
        let framed = asset(cursor)?.localIdentifier
        if kind != self.kind { cursor = nil; if picked != nil { select() } }
        self.kind = kind
        assets = fetch(kind)
        if let at = cursor, at >= assets.count { cursor = assets.count == 0 ? nil : assets.count - 1 }
        if asset(cursor)?.localIdentifier != framed { placed = false }
        counts[kind] = assets.count
    }

    private func count() { for kind in Kind.allCases { counts[kind] = fetch(kind).count } }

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
        case .screenshots:
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                image, NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)])
            return PHAsset.fetchAssets(with: options)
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
        undos.append((id, old))
        canUndo = true
        set(old.applying(mark), for: id)
    }

    /// Takes back the last mark and says where that photo is, if it is in view.
    func undo() -> Int? {
        guard let last = undos.popLast() else { return nil }
        canUndo = !undos.isEmpty
        set(last.marks, for: last.id)
        return index(of: last.id)
    }

    private func set(_ new: MarkState, for id: String) {
        let wasRejected = marks[id]?.rejected ?? false
        marks[id] = new.isEmpty ? nil : new
        if new.rejected != wasRejected { counts[.rejected] = max(0, (counts[.rejected] ?? 0) + (new.rejected ? 1 : -1)) }
        if !store.set(new.isEmpty ? nil : .init(marks: new, pending: false), for: id) {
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
        if kind == .rejected { show(.rejected) }          // ones taken back leave only now, so nothing jumps mid-swipe
    }

    // MARK: Deleting

    func deletePicked() { delete(PHAsset.fetchAssets(withLocalIdentifiers: Array(picked ?? []), options: nil)) }
    func deleteRejected() { delete(fetch(.rejected)) }
    func delete(_ asset: PHAsset) { delete(PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil)) }

    /// iOS asks first, every time; there is no way around its question. Nothing is forgotten unless it was deleted.
    private func delete(_ going: PHFetchResult<PHAsset>) {
        guard !deleting else { return }
        var list: [PHAsset] = []
        going.enumerateObjects { asset, _, _ in if asset.canPerform(.delete) { list.append(asset) } }
        let locked = going.count - list.count
        guard !list.isEmpty else {
            problem = "Photos doesn't let other apps delete \(going.count == 1 ? "this one" : "these"). Synced and shared photos are like that."
            return
        }
        attempts += 1
        let attempt = attempts
        waiting = attempt
        asked = false
        let ids = list.map(\.localIdentifier)
        let wasPicked = picked.map { !$0.isEmpty && $0.isSuperset(of: ids) } ?? false     // asked now: the library's own news may empty it first
        // On a real iPhone iOS once never showed its question and never answered, which left the button dead. Its
        // question can still turn up later, and then its answer counts as usual.
        Task {
            try? await Task.sleep(for: .seconds(12))
            guard waiting == attempt, !asked else { return }
            waiting = nil
            problem = "iOS hasn't shown its question yet, so nothing is deleted. Your rejects are saved. Try again. If it keeps happening, close Winnow and open it again."
        }
        Task {
            defer { if waiting == attempt { waiting = nil } }
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(list as NSArray) }
                undos.removeAll { ids.contains($0.id) }
                canUndo = !undos.isEmpty
                for id in ids where marks[id] != nil { set(.none, for: id) }
                if wasPicked { stopSelecting() }
                refresh()
                if locked > 0 { problem = "\(locked) stayed: Photos doesn't let other apps delete synced or shared photos." }
            } catch {
                // Asked twice, answered twice: the second time the photos are already gone, and that is no problem.
                let left = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).count
                if left > 0, (error as? PHPhotosError)?.code != .userCancelled { problem = error.localizedDescription }
            }
        }
    }

    /// A system question covers the app: the one about deleting, when a delete is waiting.
    func covered() { if deleting { asked = true } }

    /// The library changed, here or in Photos. The photo being looked at stays; if it left, its neighbor takes over.
    private func refresh() {
        let here = viewing ?? cursor, looking = viewing != nil, id = asset(here)?.localIdentifier
        count()
        assets = fetch(kind)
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
    @AppStorage(ThumbSize.key) private var size = ThumbSize.medium
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(session.picked.map { $0.isEmpty ? "Tap photos to select" : "\($0.count) selected" } ?? "On This \(ThisDevice.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if session.picked != nil { Button("Done") { session.stopSelecting() }.fontWeight(.semibold) }
                        else { Button("Close") { session.close(); dismiss() } }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        if session.picked == nil { Button("Select") { session.select() }.disabled(session.assets.count == 0) }
                        Menu {
                            Picker("Thumbnails", selection: $size) { ForEach(ThumbSize.allCases) { Text($0.name).tag($0) } }
                        } label: { Label("Thumbnail size", systemImage: "square.grid.3x3") }
                    }
                }
        }
        .accessibilityHidden(session.viewing != nil)
        .overlay { if session.viewing != nil { PhotosViewer(session: session) } }
        .task { await session.open() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { session.covered() } }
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
                if session.assets.count == 0 { empty } else { PhotosGrid(session: session, size: $size) }
            }
            .safeAreaInset(edge: .bottom) {
                if let picked = session.picked {
                    deleteBar(picked.count == 1 ? "Delete Photo…" : "Delete \(picked.count) Photos…", session.deletePicked).disabled(picked.isEmpty)
                } else if let n = session.counts[.rejected], n > 0 { deleteBar(n == 1 ? "Delete 1 Rejected…" : "Delete All \(n) Rejected…", session.deleteRejected) }
            }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PhotosSession.Kind.allCases) { kind in
                    let on = session.kind == kind
                    Button { session.show(kind) } label: {
                        Text("\(kind.name) \((session.counts[kind] ?? 0).formatted())")
                            .font(.callout.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 14).frame(minHeight: 38)
                            .background(on ? Color.accentColor : Color.white.opacity(0.1), in: Capsule())
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(session.kind == .rejected ? "Nothing rejected" : session.kind == .raw ? "No RAW photos" : "No photos", systemImage: "photo.on.rectangle")
        } description: {
            if session.kind == .raw { Text("There are no RAW photos in this \(ThisDevice.name)'s library that Winnow may see.") }
        }
        .frame(maxHeight: .infinity)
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
        return Button {
            if ShiftClicks.take() { session.pick(to: n) } else if picked != nil { session.pick(asset) } else { session.viewing = n }
        } label: {
            AssetImage(asset: asset, pixels: side * 3, fill: true, manager: session.images)
                // After a delete a place holds another photo, so the picture belongs to the photo, not the place.
                .id(asset.localIdentifier)
                .frame(width: side, height: side).clipped()
                .opacity(marks.rejected ? 0.35 : 1)
                .overlay(alignment: .topLeading) { MarkBadge(marks: marks).padding(5) }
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
        .accessibilityLabel("Photo, \(asset.creationDate?.formatted(date: .long, time: .shortened) ?? "no date")\(marks.rejected ? ", rejected" : "")")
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

    private static var slide: Animation { .spring(response: 0.25, dampingFraction: 0.95) }
    private var here: Int { session.viewing ?? 0 }
    private var asset: PHAsset? { session.asset(session.viewing) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                pages
                MarkBar(marks: asset.map { session.marks[$0.localIdentifier] ?? .none }) { mark($0) }
            }
        }
        .onChange(of: asset?.localIdentifier) { _, _ in           // after a delete the place stays, the photo changes
            if comparing { settle(viewSize) } else { zoom = 1; shift = .zero }
            comparing = false
        }
        .background {
            PhotosKeys(viewer: true, mark: { mark($0, comparing: true) }, move: { move($0, comparing: true) }, row: { move($0, comparing: true) },
                       toggle: session.closeViewer, zoom: { toggleZoom(at: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)) })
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

/// A hardware keyboard's keys for this screen, the same ones a card's photos have (`KeyboardKeys`).
private struct PhotosKeys: View {
    var viewer = false
    let mark: (Mark) -> Void
    let move: (Int) -> Void
    /// Up and down: a row in the grid, one photo when it is large.
    let row: (Int) -> Void
    /// Between the grid and the one photo.
    let toggle: () -> Void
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
            if let zoom { key("z", zoom) }
            if let undo { Button("", action: undo).keyboardShortcut("z", modifiers: .command) }
        }
    }

    private func key(_ key: KeyEquivalent, _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(key, modifiers: [])
    }
}
