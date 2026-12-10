import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A small Finder-style folder tree. Click a folder to cull it; drag photos from the grid onto a
/// folder to copy them there.
struct SidebarView: View {
    @Bindable var lib: Library
    @Bindable var model = SidebarModel.shared

    var body: some View {
        List {
            Section("Favorites") {
                ForEach(model.favorites) { FolderRow(node: $0, lib: lib, model: model, isRoot: true) }
            }
            Section("Locations") {
                ForEach(model.volumes) { FolderRow(node: $0, lib: lib, model: model, isRoot: true, isVolume: true) }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(.bar)
        .onAppear { if let url = lib.folderURL { model.reveal(url) } }
        .onChange(of: lib.folderURL) { _, url in if let url { model.reveal(url) } }
    }
}

private struct FolderRow: View {
    @Bindable var node: FolderNode
    let lib: Library
    let model: SidebarModel
    var isRoot = false
    var isVolume = false
    @State private var targeted = false
    @State private var spring = SpringLoader()

    private var isCurrent: Bool { lib.folderURL?.standardizedFileURL == node.url.standardizedFileURL }

    var body: some View {
        Group {
            if node.children?.isEmpty == true {
                label                                           // expanded once and found empty: no chevron
            } else {
                DisclosureGroup(isExpanded: $node.isExpanded) {
                    ForEach(node.children ?? []) { FolderRow(node: $0, lib: lib, model: model) }
                } label: { label }
            }
        }
        // A folder is only read when you expand it (or when it's on the path to the open folder).
        // Reading speculatively would trigger macOS's folder-access prompts for Documents, Desktop and
        // Downloads, and wake sleeping drives.
        .onChange(of: node.isExpanded) { _, expanded in if expanded { node.loadChildren() } }
    }

    private var label: some View {
        HStack(spacing: 7) {
            Image(systemName: node.symbol)
                .font(.system(size: 12))
                .foregroundStyle(isCurrent || targeted ? Color.accentColor : .secondary)
                .frame(width: 16)
            Text(node.title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(targeted ? Color.accentColor.opacity(0.40) : isCurrent ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { lib.open(node.url, deepFallback: isVolume || FolderBrowser.isVolumeRoot(node.url)) }
        .onDrop(of: [UTType.fileURL], delegate: PhotoDropDelegate(node: node, lib: lib, spring: spring, targeted: $targeted))
        .contextMenu {
            Button("New Folder…") { newFolder() }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
        }
        .help(node.url.path)
    }

    private func newFolder() {
        let alert = NSAlert()
        alert.messageText = "New folder in “\(node.title)”"
        alert.informativeText = "Name the folder — for example the shoot or the selects."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Folder name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return }
        do {
            try FolderBrowser.createFolder(named: field.stringValue, in: node.url)
            node.loadChildrenNow()
            node.isExpanded = true
        } catch {
            lib.flash("Couldn't create the folder: \(error.localizedDescription)", duration: 4)
        }
    }
}

/// Accepts a drag that started in Winnow's own grid (and nothing else) as "copy these photos here".
private struct PhotoDropDelegate: DropDelegate {
    let node: FolderNode
    let lib: Library
    let spring: SpringLoader
    @Binding var targeted: Bool

    private var url: URL { node.url }

    func validateDrop(info: DropInfo) -> Bool { !lib.dragIDs.isEmpty }
    func dropEntered(info: DropInfo) {
        targeted = !lib.dragIDs.isEmpty
        if targeted { spring.arm(node) }                   // rest here for a moment and the folder opens
    }
    func dropExited(info: DropInfo) { targeted = false; spring.cancel() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: lib.dragIDs.isEmpty ? .forbidden : .copy) }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        spring.cancel()
        let ids = lib.dragIDs
        guard !ids.isEmpty else { return false }
        lib.copyPhotos(ids: ids, to: url)
        return true
    }
}
