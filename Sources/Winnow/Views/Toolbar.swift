import SwiftUI
import AppKit

struct WinnowToolbar: ToolbarContent {
    @Bindable var lib: Library
    @Binding var thumbSize: Double
    @Binding var inspectorVisible: Bool
    @Binding var sidebarVisible: Bool
    @AppStorage("includeSubfolders") private var includeSubfolders = false

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if lib.hasFolder {
                Button { sidebarVisible.toggle() } label: { Label("Sidebar", systemImage: "sidebar.left") }
                    .help("Show or hide the folder list (⌃⌘S)")
            }
            Button { AppActions.openFolderPanel() } label: { Label("Open Folder", systemImage: "folder") }
                .help("Open a folder or memory card (⌘O)")
            if lib.hasFolder {
                Button { lib.reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                    .help("Re-scan this folder (⌘R)")
                // Out in the toolbar rather than buried in Settings: a parent like Pictures often holds only a few photos itself.
                Toggle(isOn: Binding(get: { includeSubfolders }, set: { _ in lib.toggleSubfolders() })) {
                    Label("Subfolders", systemImage: "list.bullet.indent")
                }
                .toggleStyle(.button)
                .help("Also show photos in this folder’s subfolders (⇧⌘S)")
            }
        }

        if lib.hasFolder {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(lib.folderTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("\(lib.totalCount) photos" + (lib.labeledCount > 0 ? "  ·  \(lib.labeledCount) labeled" : ""))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(minWidth: 150)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Picker("View", selection: Binding(get: { lib.viewMode }, set: { lib.viewMode = $0; if $0 == .grid { lib.zoomed = false } })) {
                    Image(systemName: "square.grid.2x2").tag(ViewMode.grid).help("Grid (G)")
                    Image(systemName: "photo").tag(ViewMode.loupe).help("Loupe (Space)")
                }
                .pickerStyle(.segmented)

                if lib.viewMode == .grid {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.3x3").font(.system(size: 10)).foregroundStyle(.secondary)
                        Slider(value: $thumbSize, in: 110...420).frame(width: 96)
                        Image(systemName: "square.grid.2x2").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .help("Thumbnail size ([ and ])")
                }

                Menu {
                    Picker("Sort by", selection: Binding(get: { lib.sort }, set: { lib.setSort($0) })) {
                        ForEach(SortKey.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                    .help("Sort order")

                Button { inspectorVisible.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
                    .help("Show info panel (I)")

                Button { lib.showExport = true } label: { Label("Copy to Folder", systemImage: "square.and.arrow.up") }
                    .help("Copy the shown or selected photos to a folder (⌘E)")
                    .disabled(lib.visibleCount == 0)
            }
        }
    }
}

enum AppActions {
    static func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder or memory card to cull"
        if panel.runModal() == .OK, let url = panel.url { Library.shared.open(url) }
    }

    /// Open a folder — or, given a file, its folder with that file selected.
    static func open(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue { Library.shared.open(url) }
        else { Library.shared.open(url.deletingLastPathComponent(), selecting: url.lastPathComponent) }
    }
}
