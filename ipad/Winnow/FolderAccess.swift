import Foundation
import Observation

/// iPadOS lets an app into a folder only after the person picks it, and only while the app holds that folder's
/// "security scope". This holds the scope of the open folder (and of a copy destination while a copy runs), and keeps
/// picked folders as bookmarks so they reopen from the welcome screen without picking again.
@Observable
final class FolderAccess {
    struct Recent: Identifiable, Hashable, Codable {
        let id: String          // the folder's path when it was picked
        let name: String
        let bookmark: Data
    }

    private(set) var recents: [Recent] = []
    @ObservationIgnored private var openScope: URL?
    @ObservationIgnored private var held: [URL] = []
    @ObservationIgnored private let key = "padRecentFolders"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Recent].self, from: data) { recents = saved }
    }

    /// Opens a folder from the folder picker.
    func open(_ url: URL, in lib: Library) {
        close()
        if url.startAccessingSecurityScopedResource() { openScope = url }
        remember(url)
        lib.open(url)
    }

    /// Opens a remembered folder. Returns a reason it can't, such as the card not being plugged in.
    func open(_ recent: Recent, in lib: Library) -> String? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: recent.bookmark, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else {
            return "Can't find “\(recent.name)”. If it's on a card, plug the card in and try again."
        }
        close()
        if url.startAccessingSecurityScopedResource() { openScope = url }
        guard FileManager.default.fileExists(atPath: url.path) else {
            close()
            return "“\(recent.name)” isn't there right now. If it's on a card, plug the card in and try again."
        }
        if stale { remember(url) }
        lib.open(url)
        return nil
    }

    /// Opens a folder of photos downloaded from the camera. It is inside the app, so it needs no security scope, and it
    /// is not kept in Recent: the app's own folder moves when the app updates, so the welcome screen lists these
    /// from disk instead (`CameraDownloads.folders()`).
    func openDownloaded(_ url: URL, in lib: Library) {
        close()
        lib.open(url)
    }

    func forget(_ recent: Recent) {
        recents.removeAll { $0.id == recent.id }
        save()
    }

    /// Lets go of the open folder (after Library closed it).
    func close() {
        guard let url = openScope else { return }
        openScope = nil
        // The last marks may still be waiting to be written next to their photos, which needs the folder.
        DispatchQueue.global(qos: .userInitiated).async {
            SidecarWriter.shared.flush()
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Keeps a copy destination open until `releaseHeld()`.
    func hold(_ url: URL) {
        if url.startAccessingSecurityScopedResource() { held.append(url) }
    }

    func releaseHeld() {
        held.forEach { $0.stopAccessingSecurityScopedResource() }
        held = []
    }

    private func remember(_ url: URL) {
        guard !CameraDownloads.contains(url) else { return }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        recents.removeAll { $0.id == url.path }
        recents.insert(Recent(id: url.path, name: url.lastPathComponent, bookmark: data), at: 0)
        recents = Array(recents.prefix(8))
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(recents) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// Library tells its grid what changed through `GridEventSink`; on iPad that becomes counters SwiftUI can watch.
/// Thumbnail arrivals come in bursts, so item changes are gathered into one update per run of the main loop.
@Observable
final class GridSignals: GridEventSink {
    private(set) var reloads = 0
    private(set) var items = 0
    private(set) var selection = 0
    /// The photo the grid should bring into view, with a counter so the same photo can be asked twice.
    struct ScrollRequest: Equatable { let id: Int; let n: Int }
    private(set) var scrollTarget: ScrollRequest?
    @ObservationIgnored private var itemsPending = false

    /// Also every item: a delete hands the same numbers out to other photos, and a cell that kept its number would go
    /// on showing the photo that had it before. The next delete would then take one the person never saw.
    func libraryReloaded() { reloads += 1; items += 1 }

    func libraryItemsChanged(_ ids: [Int]) {
        guard !itemsPending else { return }
        itemsPending = true
        DispatchQueue.main.async { [weak self] in
            self?.itemsPending = false
            self?.items += 1
        }
    }

    func librarySelectionChanged(_ ids: Set<Int>, scrollToCursor: Bool) {
        selection += 1
        if scrollToCursor, let id = Library.shared.cursorID { scroll(to: id) }
    }

    func scrollToTop() {
        if let first = Library.shared.visible.first { scroll(to: first) }
    }

    func scroll(to id: Int) { scrollTarget = ScrollRequest(id: id, n: (scrollTarget?.n ?? 0) + 1) }
}
