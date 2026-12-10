import Foundation
import AppKit
import Observation

/// Filesystem helpers behind the folder sidebar. No UI, so they can be tested against temp dirs.
enum FolderBrowser {
    /// Visible subfolders of `url` (no hidden folders, no app/library bundles), sorted like Finder.
    static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return items
            .filter {
                let v = try? $0.resourceValues(forKeys: Set(keys))
                return v?.isDirectory == true && v?.isPackage != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Home and the usual places photographers keep things.
    static func favorites() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            home,
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Pictures"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Downloads"),
        ]
        return candidates.filter { fm.fileExists(atPath: $0.path) }
    }

    struct Volume: Equatable { let url: URL; let name: String; let removable: Bool }

    /// Mounted volumes (the startup disk, cards, drives, network shares).
    static func volumes() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isRoot = v?.volumeIsRootFileSystem ?? false
            let name = v?.volumeName ?? url.lastPathComponent
            return Volume(url: url, name: name, removable: !(isRoot || (v?.volumeIsInternal ?? true)))
        }
        .sorted { a, b in
            if a.url.path == "/" { return true }
            if b.url.path == "/" { return false }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Create `name` inside `parent`; returns the new folder (the existing one if it's already there).
    @discardableResult
    static func createFolder(named name: String, in parent: URL) throws -> URL {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty, clean != ".", clean != ".." else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let url = parent.appendingPathComponent(clean, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// True for `/Volumes/<name>` and `/` — places where the fallback "look inside subfolders" makes sense.
    static func isVolumeRoot(_ url: URL) -> Bool {
        let comps = url.standardizedFileURL.pathComponents
        return comps == ["/"] || (comps.count == 3 && comps[1] == "Volumes")
    }
}

/// One folder in the sidebar tree. Children are read lazily, the first time the row appears.
@Observable
final class FolderNode: Identifiable {
    let url: URL
    let title: String
    let symbol: String
    var children: [FolderNode]?
    var isExpanded = false

    var id: String { url.path }
    var hasChildren: Bool { !(children ?? []).isEmpty }

    init(url: URL, title: String? = nil, symbol: String = "folder") {
        self.url = url
        self.title = title ?? FileManager.default.displayName(atPath: url.path)
        self.symbol = symbol
    }

    /// Read subfolders once, off the main thread.
    func loadChildren(force: Bool = false) {
        guard force || children == nil else { return }
        let url = url
        DispatchQueue.global(qos: .utility).async {
            let kids = FolderBrowser.subfolders(of: url).map { FolderNode(url: $0) }
            DispatchQueue.main.async { self.children = kids }
        }
    }

    /// Load synchronously (used when expanding down to a known path).
    func loadChildrenNow() {
        children = FolderBrowser.subfolders(of: url).map { FolderNode(url: $0) }
    }
}

/// Spring-loaded folders, like Finder's: a drag that rests on a closed sidebar folder opens it, so you can keep
/// going down to the right subfolder. Arm it when a drag enters a folder; cancel when the drag leaves or drops.
@MainActor
final class SpringLoader {
    /// How long a drag has to rest on a closed folder before it opens.
    static let defaultDelay: TimeInterval = 0.7

    private let delay: TimeInterval
    private var work: DispatchWorkItem?

    init(delay: TimeInterval = SpringLoader.defaultDelay) { self.delay = delay }

    func arm(_ node: FolderNode) {
        cancel()
        // Already open, or read once and found empty: nothing to open.
        guard !node.isExpanded, node.children?.isEmpty != true else { return }
        let item = DispatchWorkItem { [weak node] in node?.isExpanded = true }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() {
        work?.cancel()
        work = nil
    }
}

/// Everything the sidebar shows, plus "expand down to this folder".
@Observable
final class SidebarModel {
    static let shared = SidebarModel()

    var favorites: [FolderNode] = []
    var volumes: [FolderNode] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshVolumes() })
        }
    }

    func refresh() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        favorites = FolderBrowser.favorites().map { url in
            let symbol: String
            if url == home { symbol = "house" } else {
                switch url.lastPathComponent {
                case "Desktop": symbol = "menubar.dock.rectangle"
                case "Pictures": symbol = "photo.on.rectangle"
                case "Documents": symbol = "doc"
                case "Downloads": symbol = "arrow.down.circle"
                default: symbol = "folder"
                }
            }
            return FolderNode(url: url, title: url == home ? "Home" : nil, symbol: symbol)
        }
        refreshVolumes()
    }

    func refreshVolumes() {
        let old = Dictionary(uniqueKeysWithValues: volumes.map { ($0.url.path, $0) })
        volumes = FolderBrowser.volumes().map { vol in
            if let existing = old[vol.url.path] { return existing }
            return FolderNode(url: vol.url, title: vol.name, symbol: vol.removable ? "sdcard" : "internaldrive")
        }
    }

    /// Expand the tree down to `url` so the open folder is visible in the sidebar.
    func reveal(_ url: URL) {
        let target = url.standardizedFileURL.pathComponents
        let roots = favorites + volumes
        // The deepest root that contains the folder (Pictures beats Home).
        guard let root = roots
            .filter({ isPrefix($0.url.standardizedFileURL.pathComponents, of: target) })
            .max(by: { $0.url.pathComponents.count < $1.url.pathComponents.count }) else { return }
        var node = root
        var depth = root.url.standardizedFileURL.pathComponents.count
        while depth < target.count {
            if node.children == nil { node.loadChildrenNow() }
            node.isExpanded = true
            guard let next = node.children?.first(where: { $0.url.lastPathComponent == target[depth] }) else { return }
            node = next
            depth += 1
        }
    }

    private func isPrefix(_ prefix: [String], of full: [String]) -> Bool {
        prefix.count <= full.count && Array(full.prefix(prefix.count)) == prefix
    }
}
