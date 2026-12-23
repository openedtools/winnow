import SwiftUI
import UIKit

/// Where photos taken from the camera are kept: one folder per camera and day, inside the app (not shown in Files).
/// Winnow opens that folder like a card, so the grid, labels and Copy work the same. Copy then puts picks in Files.
enum CameraDownloads {
    static var root: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Camera Downloads", isDirectory: true)
    }

    static func folder(model: String, day: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let safe = model.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return root.appendingPathComponent("\(safe) \(f.string(from: day))", isDirectory: true)
    }

    /// What iOS would make room for if asked, the way the Settings app counts it.
    static func freeSpace() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    static func contains(_ url: URL) -> Bool {
        url.standardizedFileURL.path.contains("/Application Support/Camera Downloads/")
    }

    /// The downloaded folders, newest first.
    static func folders() -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let all = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return all.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { date($0) > date($1) }
    }

    /// Deletes one downloaded folder (only ever one inside `root`). Returns a reason it couldn't.
    static func delete(_ folder: URL) -> String? {
        guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else {
            return "That folder isn't one Winnow downloaded."
        }
        do { try FileManager.default.removeItem(at: folder) } catch { return error.localizedDescription }
        return nil
    }
}

@MainActor @Observable
final class CameraSession {
    enum Phase: Equatable {
        case intro
        case looking
        case listing(Int)
        case ready
        case downloading(done: Int, total: Int)
        case failed(String)
    }

    var phase: Phase = .intro {
        didSet {
            switch phase {
            case .looking, .listing, .downloading: StayAwake.set(true, for: "camera")
            case .intro, .ready, .failed: StayAwake.set(false, for: "camera")
            }
        }
    }
    var photos: [CameraPhoto] = []
    /// Part of the list didn't come through, so the camera holds more than is shown.
    private(set) var listIncomplete = false
    /// Why a download didn't happen, to show over the grid. The picks stay, so it can be tried again.
    var downloadProblem: String?
    var selected: Set<String> = []
    var cameraName = ""
    var logText = ""
    var thumbs: [String: UIImage] = [:]
    /// Colors, stars and rejects made on the camera's photos, by photo id. Kept on disk by `saved`.
    private(set) var marks: [String: MarkState] = [:]
    var canUndo: Bool { !undoSteps.isEmpty }
    /// The last mark couldn't be written down, so it would be lost with the app.
    var markNotSaved = false
    /// The photo open large, over the grid.
    var viewing: String?
    /// Screen-size pictures near the one being viewed, and the ones that didn't come through.
    var screens: [String: CGImage] = [:]
    var screenFailed: Set<String> = []
    var size = CameraDownloadSize(rawValue: UserDefaults.standard.string(forKey: "cameraDownloadSize") ?? "") ?? .full {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: "cameraDownloadSize") }
    }

    @ObservationIgnored private let link = CameraLink()
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var left = false
    @ObservationIgnored private var thumbRequests: Set<String> = []
    private struct UndoStep { let id: String; let before: CameraMarks.Entry?; let wasSelected: Bool }
    private var undoSteps: [UndoStep] = []
    @ObservationIgnored private let saved = CameraMarks()
    @ObservationIgnored private var picks = CameraPicks()
    @ObservationIgnored private let history = CameraHistory()
    /// Photos not downloaded before, when others here were; and the ones that were. By id.
    private(set) var new: Set<String> = []
    private(set) var downloaded: Set<String> = []
    @ObservationIgnored private var screenJobs: [String: Task<Void, Never>] = [:]

    init() {
        link.onLog = { [weak self] line in
            Task { @MainActor in self?.logText += line + "\n" }
        }
    }

    var previewOnlyCount: Int { photos.filter(\.isPreviewOnly).count }
    var selectedPhotos: [CameraPhoto] { photos.filter { selected.contains($0.id) } }
    /// Only worth asking when the camera offers both sizes of something.
    var offersSizes: Bool { photos.contains { $0.original != nil && $0.preview != nil } }

    /// "48 MB", or nil when the camera doesn't say how big every chosen photo is.
    func downloadSize(_ size: CameraDownloadSize) -> String? {
        let sizes = selectedPhotos.compactMap { $0.rendition(size) }.map(\.size)
        guard !sizes.isEmpty, !sizes.contains(nil) else { return nil }
        return sizes.compactMap { $0 }.reduce(0, +).formatted(.byteCount(style: .file))
    }

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func connect() {
        job?.cancel()
        phase = .looking
        job = Task {
            do {
                let info = try await link.connect()
                try Task.checkCancellation()
                cameraName = info.name
                phase = .listing(0)
                let found = try await link.listPhotos { n in Task { @MainActor in
                    if case .listing = self.phase { self.phase = .listing(n) }
                } }
                try Task.checkCancellation()
                take(found.photos, complete: found.complete)
                listIncomplete = !found.complete
                closeViewer()
                phase = .ready
            } catch {
                if Task.isCancelled { return }          // `stop` or a newer `connect` already set the screen
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func loadThumb(_ photo: CameraPhoto) {
        guard thumbs[photo.id] == nil, !thumbRequests.contains(photo.id),
              let url = photo.thumbnail ?? photo.preview?.url else { return }
        thumbRequests.insert(photo.id)
        Task {
            if let data = await link.thumbnailData(url), let image = UIImage(data: data) {
                thumbs[photo.id] = await image.byPreparingThumbnail(ofSize: CGSize(width: 320, height: 320)) ?? image
            } else {
                thumbRequests.remove(photo.id)
            }
        }
    }

    // MARK: Marking

    private func key(_ photo: CameraPhoto) -> String {
        CameraMarks.key(model: link.info?.model ?? "", title: photo.title, date: photo.dateText,
                        size: (photo.original ?? photo.preview)?.size)
    }

    /// Marks one photo. A color or stars also picks it to download; a reject, or clearing its marks, lets it go.
    func mark(_ id: String, _ mark: Mark) {
        guard let photo = photos.first(where: { $0.id == id }) else { return }
        let key = key(photo), new = saved.marks(key).applying(mark)
        undoSteps.append(UndoStep(id: id, before: saved[key], wasSelected: selected.contains(id)))
        markNotSaved = !saved.set(.init(marks: new, pending: true), for: key)
        marks[id] = new
        if new.isKeeper { selected.insert(id) } else { selected.remove(id) }
    }

    /// Takes back the last mark and says which photo it was on.
    func undo() -> String? {
        guard let step = undoSteps.popLast(), let photo = photos.first(where: { $0.id == step.id }) else { return nil }
        markNotSaved = !saved.set(step.before, for: key(photo))
        marks[step.id] = step.before?.marks
        if step.wasSelected { selected.insert(step.id) } else { selected.remove(step.id) }
        return step.id
    }

    /// The list just arrived, maybe after the Wi-Fi dropped: bring back marks made before, and pick again what was
    /// picked, plus keepers not downloaded since they were marked. Ids may be new on each connection; keys are not.
    private func take(_ found: [CameraPhoto], complete: Bool) {
        let picked = picks.carry(Set(selectedPhotos.map(key)), into: Set(found.map(key)), complete: complete)
        photos = found
        undoSteps = []
        marks = [:]
        selected = []
        let fresh = history.new(among: found.map(key))
        new = Set(found.filter { fresh.contains(key($0)) }.map(\.id))
        downloaded = Set(found.filter { history.has(key($0)) }.map(\.id))
        for photo in found {
            let key = key(photo), entry = saved[key]
            marks[photo.id] = entry?.marks
            if picked.contains(key) || entry.map({ $0.pending && $0.marks.isKeeper }) == true { selected.insert(photo.id) }
        }
    }

    /// Fetches the photo on screen first, then the next two and the one before. Pictures further away are let go, and
    /// their requests stopped, so swiping fast never waits behind photos already passed.
    func loadScreens(around id: String) {
        guard let here = photos.firstIndex(where: { $0.id == id }) else { return }
        let wanted = [here, here + 1, here - 1, here + 2].filter(photos.indices.contains).map { photos[$0] }
        let near = Set(wanted.map(\.id))
        for (id, job) in screenJobs where !near.contains(id) { job.cancel(); screenJobs[id] = nil }
        for id in screens.keys where !near.contains(id) { screens[id] = nil }
        screenFailed.formIntersection(near)
        for photo in wanted where screens[photo.id] == nil && screenJobs[photo.id] == nil {
            loadThumb(photo)
            guard let rendition = photo.rendition(.smaller) else { screenFailed.insert(photo.id); continue }
            screenFailed.remove(photo.id)
            screenJobs[photo.id] = Task {
                let image = await link.screenImage(rendition)
                if Task.isCancelled { return }
                screenJobs[photo.id] = nil
                if let image { screens[photo.id] = image } else { screenFailed.insert(photo.id) }
            }
        }
    }

    func closeViewer() {
        viewing = nil
        screenJobs.values.forEach { $0.cancel() }
        screenJobs = [:]
        screens = [:]
        screenFailed = []
    }

    /// Downloads the chosen photos into this camera's folder for today, then calls `done` with that folder.
    /// A photo already there with the same name and size is not fetched again; a different photo with the same name
    /// (cameras restart their numbering) gets a new name. Nothing is ever overwritten.
    func download(then done: @escaping (URL, Int) -> Void) {
        let size = self.size
        let chosen = selectedPhotos.filter { $0.best != nil }
        guard !chosen.isEmpty, let model = link.info?.model else { return }
        let folder = CameraDownloads.folder(model: model)
        let renditions = chosen.compactMap { photo in photo.rendition(size).map { (photo, $0) } }
        if let short = CameraFiles.spaceShort(for: renditions, in: folder, free: CameraDownloads.freeSpace()) {
            downloadProblem = "This \(ThisDevice.name) needs about \(short.formatted(.byteCount(style: .file))) more free space for these photos. Choose fewer"
                + (size == .full && offersSizes ? ", or pick the smaller size." : ", or make some room.")
            return
        }
        closeViewer()
        phase = .downloading(done: 0, total: chosen.count)
        job = Task {
            let fm = FileManager.default
            var failed = 0, got = 0, unanswered = 0
            do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
                phase = .failed("Winnow couldn't make a folder for the photos: \(error.localizedDescription)")
                return
            }
            for (n, photo) in chosen.enumerated() {
                if Task.isCancelled { break }
                guard let rendition = photo.rendition(size) else { continue }
                do {
                    var (target, isNew) = CameraFiles.target(for: photo, rendition, in: folder)
                    if isNew {
                        let temp = try await link.download(rendition)
                        // With no size from the camera (RAW previews), only the bytes can tell a repeat.
                        if rendition.size == nil, let same = CameraFiles.alreadyHave(temp, like: target, in: folder) {
                            try? fm.removeItem(at: temp)
                            (target, isNew) = (same, false)
                        } else {
                            try fm.moveItem(at: temp, to: target)     // fails rather than overwrite
                            if let date = photo.date {
                                try? fm.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: target.path)
                            }
                        }
                    }
                    got += 1
                    unanswered = 0
                    history.add(key(photo))
                    new.remove(photo.id); downloaded.insert(photo.id)
                    // The photo is here either way; without its label file, Winnow still has its own record.
                    do { try saved.carry(key(photo), to: target, isNew: isNew) } catch {
                        link.note("Marks of \(photo.title) not written: \(error.localizedDescription)")
                    }
                } catch {
                    if Task.isCancelled { break }
                    failed += 1
                    link.note("Download \(photo.title) failed: \(error.localizedDescription)")
                    // Twice in a row without an answer: the camera is off or its Wi-Fi is gone. Waiting out the time
                    // limit for every photo left could take an hour.
                    unanswered = error is URLError ? unanswered + 1 : 0
                    if unanswered == 2 {
                        failed += chosen.count - n - 1
                        link.note("The camera stopped answering; \(chosen.count - n - 1) photos not tried")
                        break
                    }
                }
                phase = .downloading(done: n + 1, total: chosen.count)
            }
            // Not waited for, and in its own task: after Stop this one can't send anything.
            Task { await link.finish() }
            phase = .ready
            // Closed, not stopped: don't pull the person into the folder they walked away from.
            if left { return }
            if got > 0 { done(folder, failed) } else if !Task.isCancelled {
                downloadProblem = "None of the photos came through. Check the camera is still in Send to Smartphone and on the same Wi-Fi, then try again."
            }
        }
    }

    /// Looking for the camera ends at once; a download first finishes tidying up, then opens what it got.
    func stop() {
        job?.cancel()
        switch phase {
        case .looking, .listing: phase = .intro
        default: break
        }
    }

    func leave() {
        left = true
        job?.cancel()
        closeViewer()
        let link = self.link
        Task { await link.finish() }
    }

    var report: String {
        "Winnow camera report\nCamera: \(cameraName)\nPhotos listed: \(photos.count), preview only: \(previewOnlyCount)\n\n" + logText
    }
}

/// "From Camera": find the camera on its own Wi-Fi, show what it shares, download the chosen photos, open them.
struct CameraView: View {
    let open: (URL) -> Void
    @State private var session = CameraSession()
    @State private var showingDetails = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(session.cameraName.isEmpty ? "From Camera" : session.cameraName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { session.leave(); dismiss() }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        // A phone's bar has no room for these: there, Select All is in the menu and Download is
                        // a wide button along the bottom.
                        if canDownload && !compact {
                            if session.offersSizes { CameraSizeMenu(session: session) }
                            Button(allSelected ? "Select None" : "Select All") { toggleAll() }
                            downloadButton(wide: false)
                        }
                        Menu {
                            if canDownload && compact {
                                Button { toggleAll() } label: {
                                    Label(allSelected ? "Select None" : "Select All", systemImage: "checkmark.circle")
                                }
                            }
                            Button { showingDetails = true } label: { Label("Details", systemImage: "doc.text.magnifyingglass") }
                            if session.phase == .ready { Button { session.connect() } label: { Label("Refresh", systemImage: "arrow.clockwise") } }
                        } label: { Label("More", systemImage: "ellipsis.circle") }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if canDownload && compact {
                        HStack(spacing: 12) {
                            if session.offersSizes { CameraSizeMenu(session: session) }
                            downloadButton(wide: true).controlSize(.large).frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.bar)
                    }
                }
                .sheet(isPresented: $showingDetails) { CameraDetails(text: session.report) }
                .alert("Nothing downloaded", isPresented: Binding(get: { session.downloadProblem != nil }, set: { if !$0 { session.downloadProblem = nil } })) { } message: {
                    Text(session.downloadProblem ?? "")
                }
        }
        .accessibilityHidden(session.viewing != nil)
        // A layer over the grid, not a cover: taps are never lost while one closes.
        .overlay {
            if session.viewing != nil { CameraViewer(session: session) { downloadButton(wide: true).controlSize(.large) } }
        }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    private var canDownload: Bool { session.phase == .ready && !session.photos.isEmpty }
    private var allSelected: Bool { session.selected.count == session.photos.count }

    private func toggleAll() {
        session.selected = allSelected ? [] : Set(session.photos.map(\.id))
    }

    private func downloadButton(wide: Bool) -> some View {
        Button {
            session.download { folder, failed in
                open(folder)
                dismiss()
                if failed > 0 {
                    Library.shared.flash("\(failed) photo\(failed == 1 ? "" : "s") didn't come through. Open From Camera again to retry.")
                }
            }
        } label: {
            Text(session.selected.isEmpty ? "Download" : "Download \(session.selected.count)")
                .fontWeight(.semibold).frame(maxWidth: wide ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .disabled(session.selected.isEmpty)
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .intro:
            CameraIntro { session.connect() }
        case .looking:
            waiting("Looking for the camera…")
        case .listing(let n):
            waiting(n == 0 ? "Asking the camera what it has…" : "Found \(n) photos…")
        case .downloading(let done, let total):
            VStack(spacing: 18) {
                ProgressView(value: Double(done), total: Double(max(total, 1))).frame(maxWidth: 360)
                Text("Downloading \(min(done + 1, total)) of \(total)").font(.headline)
                Text("Keep Winnow open and the camera on.").foregroundStyle(.secondary)
                Button("Stop", role: .cancel) { session.stop() }
            }
            .padding(32)
        case .failed(let message):
            ContentUnavailableView {
                Label("No camera yet", systemImage: "camera.badge.ellipsis")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { session.connect() }.buttonStyle(.borderedProminent)
                Button("Details") { showingDetails = true }
            }
        case .ready:
            if session.photos.isEmpty {
                ContentUnavailableView {
                    Label("No photos shared", systemImage: "photo.on.rectangle")
                } description: {
                    Text("The camera is connected but shares no photos. On the camera, choose Send to Smartphone ▸ Select on Smartphone, then tap Refresh.")
                } actions: {
                    Button("Refresh") { session.connect() }
                }
            } else {
                CameraGrid(session: session)
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(text).foregroundStyle(.secondary)
            Button("Cancel") { session.stop() }.padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CameraIntro: View {
    let connect: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Take photos from your camera over Wi-Fi").font(.title2.weight(.bold))
                step(1, "On the camera, press MENU and choose Wireless ▸ Send to Smartphone ▸ Select on Smartphone. It shows a network name that starts with DIRECT- and a password.")
                step(2, "On this \(ThisDevice.name), open Settings ▸ Wi-Fi and join that network. The \(ThisDevice.name) says it has no internet; that's fine, the camera is the network.")
                step(3, "Come back to Winnow and tap Connect. If the \(ThisDevice.name) asks to find devices on your local network, tap Allow.")
                Button(action: connect) {
                    Label("Connect", systemImage: "wifi").font(.title3.weight(.semibold))
                        .padding(.horizontal, 22).padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 6)
                Text("Winnow talks only to your camera, on the camera's own Wi-Fi. Nothing goes to the internet. The camera sends JPEGs; for RAW files, use a card reader.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.headline).frame(width: 30, height: 30)
                .background(Circle().fill(Color.accentColor.opacity(0.25)))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CameraGrid: View {
    @Bindable var session: CameraSession

    private var days: [(String, [CameraPhoto])] {
        let f = DateFormatter()
        f.dateStyle = .full
        var order: [String] = []
        var groups: [String: [CameraPhoto]] = [:]
        for p in session.photos {
            let key = p.date.map { f.string(from: $0) } ?? "No date"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(p)
        }
        return order.map { ($0, groups[$0]!) }
    }

    @AppStorage("cameraViewerSeen") private var seenViewer = false

    var body: some View {
        ScrollViewReader { scroll in
            grid
                // Back from looking at photos large: show where the swiping ended.
                .onChange(of: session.viewing) { old, new in if let new, old != nil { scroll.scrollTo(new, anchor: .center) } }
        }
    }

    private var grid: some View {
        ScrollView {
            if !seenViewer {
                Label("Tap a photo to see it large and mark it. Tap a circle to choose without opening.", systemImage: "hand.tap")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 12)
            }
            if session.listIncomplete {
                HStack(alignment: .top, spacing: 12) {
                    Label("The camera stopped partway, so some of its photos are missing here.", systemImage: "exclamationmark.triangle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Try Again") { session.connect() }
                }
                .font(.callout).foregroundStyle(.orange)
                .padding(.horizontal, 16).padding(.top, 12)
            }
            if !session.new.isEmpty {
                HStack(spacing: 12) {
                    Label("\(session.new.count) new since your last download", systemImage: "sparkles").fontWeight(.semibold)
                    Spacer(minLength: 0)
                    let chosen = session.new.isSubset(of: session.selected)
                    Button(chosen ? "Deselect New" : "Select New") {
                        if chosen { session.selected.subtract(session.new) } else { session.selected.formUnion(session.new) }
                    }
                    .buttonStyle(.bordered)
                }
                .font(.callout)
                .padding(.horizontal, 16).padding(.top, 12)
            }
            if session.previewOnlyCount > 0 {
                Label("\(session.previewOnlyCount) of these are RAW photos. The camera sends them only as smaller JPEG previews; for the RAW files, use a card reader.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 12)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6,
                      pinnedViews: [.sectionHeaders]) {
                ForEach(days, id: \.0) { day, photos in
                    Section {
                        ForEach(photos) { photo in tile(photo) }
                    } header: {
                        HStack {
                            Text(day).font(.headline)
                            Spacer()
                            let ids = Set(photos.map(\.id))
                            Button(ids.isSubset(of: session.selected) ? "Deselect Day" : "Select Day") {
                                if ids.isSubset(of: session.selected) { session.selected.subtract(ids) }
                                else { session.selected.formUnion(ids) }
                            }
                            .font(.subheadline)
                        }
                        .padding(.vertical, 8).padding(.horizontal, 10)
                        .background(.bar)
                    }
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func tile(_ photo: CameraPhoto) -> some View {
        let on = session.selected.contains(photo.id)
        let marks = session.marks[photo.id] ?? .none
        let had = session.downloaded.contains(photo.id)
        return Button {
            seenViewer = true
            session.viewing = photo.id
        } label: {
            ZStack {
                Color.white.opacity(0.05)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let image = session.thumbs[photo.id] {
                            Image(uiImage: image).resizable().scaledToFit()
                        } else {
                            ProgressView()
                        }
                    }
                    .clipped()
                    .opacity(marks.rejected ? 0.35 : had ? 0.6 : 1)
            }
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Color.accentColor : .clear, lineWidth: 3))
            .overlay(alignment: .topLeading) { CameraMarkBadge(marks: marks).padding(6) }
            .overlay(alignment: .topTrailing) {
                if had {
                    Image(systemName: "arrow.down.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6)).padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(photo.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
                    .padding(6)
                    .padding(.trailing, 28)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(photo.title)\(on ? ", selected" : "")\(had ? ", downloaded before" : "")\(marks.spoken)")
        .overlay(alignment: .bottomTrailing) {
            Button { session.toggle(photo.id) } label: {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(on ? Color.accentColor : .white.opacity(0.8))
                    .shadow(radius: 2)
                    .padding(6)
                    .frame(width: 48, height: 48, alignment: .bottomTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose \(photo.title)")
            .accessibilityAddTraits(on ? .isSelected : [])
        }
        .onAppear { session.loadThumb(photo) }
    }
}

/// A photo's color, stars or reject, small, in the corner of its thumbnail.
private struct CameraMarkBadge: View {
    let marks: MarkState
    var body: some View {
        if !marks.isEmpty {
            HStack(spacing: 4) {
                if marks.rejected { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                if let color = marks.label.flatMap(ColorLabel.init(rawValue:)) {
                    Circle().fill(color.color).frame(width: 14, height: 14)
                }
                if marks.rating > 0 { Text("\(marks.rating)★").fontWeight(.semibold).foregroundStyle(.yellow) }
            }
            .font(.caption)
            .padding(4)
            .background(.black.opacity(0.6), in: Capsule())
        }
    }
}

private extension MarkState {
    var spoken: String {
        [label.flatMap(ColorLabel.init(rawValue:))?.name, rating > 0 ? "\(rating) stars" : nil, rejected ? "rejected" : nil]
            .compactMap { $0 }.map { ", " + $0 }.joined()
    }
}

/// What the camera said, word for word, so a problem can be read (and shared) without guessing.
private struct CameraDetails: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("Camera Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: text, subject: Text("Winnow camera report")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}
