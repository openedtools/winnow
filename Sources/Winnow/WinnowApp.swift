import SwiftUI
import AppKit

@main
struct WinnowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Bindable private var lib = Library.shared

    var body: some Scene {
        Window("Winnow", id: "main") {
            ContentView()
                .preferredColorScheme(Pref.darkAppearance ? .dark : nil)
        }
        .defaultSize(width: 1440, height: 920)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { WinnowCommands(lib: lib) }

        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Pref.register()
        if Pref.darkAppearance { NSApp.appearance = NSAppearance(named: .darkAqua) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        KeyRouter.install()
        // A card pulled or ejected while Winnow is in front: react at once, not on the next switch back to the app.
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { note in
            if let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { Library.shared.volumeDidUnmount(volume) }
        }
        center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { note in
            if let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { Library.shared.volumeDidMount(volume) }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Back from Finder or another app: the open folder may have been deleted or its card pulled meanwhile.
    func applicationDidBecomeActive(_ notification: Notification) {
        Library.shared.checkOpenFolderStillExists()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { AppActions.open(url) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SidecarWriter.shared.flush()
        MarkStore.shared.flush()
    }
}

struct WinnowCommands: Commands {
    @Bindable var lib: Library
    @AppStorage("sidebarVisible") private var sidebarVisible = true

    private static var isEditingText: Bool { NSApp.keyWindow?.firstResponder is NSText }

    private static func sendToResponder(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Folder…") { AppActions.openFolderPanel() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(Recents.all, id: \.self) { url in
                    Button(url.lastPathComponent) { lib.open(url) }
                }
                Divider()
                Button("Clear Menu") { Recents.clear() }
            }
            Divider()
            Button("Copy to Folder…") { lib.showExport = true }.keyboardShortcut("e")
                .disabled(lib.visibleCount == 0)
            Button("Reveal in Finder") { lib.revealInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(lib.currentPhoto == nil)
            Button("Reload Folder") { lib.reload() }.keyboardShortcut("r")
                .disabled(!lib.hasFolder)
            SubfoldersToggle(lib: lib)
        }

        CommandGroup(replacing: .undoRedo) {
            Button("Undo Label Change") { lib.undo() }.keyboardShortcut("z").disabled(!lib.canUndo)
            Button("Redo Label Change") { lib.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!lib.canRedo)
        }

        // One Select All, ours. (The standard AppKit pasteboard group also has a ⌘A item that nothing in
        // the grid ever answered; having both made ⌘A unreliable.) Cut / Copy / Paste are kept, routed
        // to whatever text field is being edited.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { Self.sendToResponder(#selector(NSText.cut(_:))) }.keyboardShortcut("x")
            Button("Copy") { Self.sendToResponder(#selector(NSText.copy(_:))) }.keyboardShortcut("c")
            Button("Paste") { Self.sendToResponder(#selector(NSText.paste(_:))) }.keyboardShortcut("v")
            Divider()
            Button("Select All") {
                if Self.isEditingText { Self.sendToResponder(#selector(NSText.selectAll(_:))) }
                else if MainWindow.window?.attachedSheet == nil { lib.selectAll() }
            }.keyboardShortcut("a")
            Button("Select None") { lib.deselectAll() }.keyboardShortcut("a", modifiers: [.command, .shift])
        }

        CommandMenu("Photo") {
            Menu("Label") {
                ForEach(ColorLabel.allCases) { label in
                    Button("\(label.name)    \(label.rawValue)") { lib.setLabel(label) }
                }
                Divider()
                Button("Clear Label    0") { lib.setLabel(nil, toggle: false) }
            }
            Menu("Rating") {
                ForEach(1...5, id: \.self) { n in
                    Button("\(String(repeating: "★", count: n))    ⌥\(n)") { lib.setRating(n) }
                }
                Button("Clear Rating    ⌥0") { lib.setRating(0, toggle: false) }
            }
            Button("Reject / Un-reject    X") { lib.toggleReject() }
            Button("Keep This Shot, Reject Rest of Burst    K") { if let id = lib.cursorID { lib.keepFromBurst(id) } }
                .disabled(lib.viewMode != .loupe || !lib.canKeepFromBurst)
            Button("Reject Whole Burst    ⇧X") { if let id = lib.cursorID { lib.rejectBurst(id) } }
                .disabled(lib.viewMode != .loupe || !lib.canRejectBurst)
            Divider()
            Button("Show Only Labeled    F") { lib.toggleLabeledOnly() }
            Button("Show Only Unlabeled    U") { lib.toggleUnlabeledOnly() }
            Button("Clear Filters    ⇧0") { lib.clearFilters() }
            Divider()
            AdvanceToggle()
            Divider()
            Button("Delete from Disk…") {
                // ⌘⌫ must still mean "delete to start of line" while typing in a field.
                if Self.isEditingText { Self.sendToResponder(#selector(NSResponder.deleteToBeginningOfLine(_:))); return }
                guard MainWindow.window?.attachedSheet == nil else { return }
                DeleteFlow.confirmAndDelete(lib.photosForDeletion, lib: lib)
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(lib.currentPhoto == nil)
            Button("Delete Rejected from Disk…") {
                if Self.isEditingText { return }
                guard MainWindow.window?.attachedSheet == nil else { return }
                DeleteFlow.confirmAndDeleteRejected(lib: lib)
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .disabled(lib.rejectedCount == 0)
        }

        CommandGroup(after: .toolbar) {
            Divider()
            Button(sidebarVisible ? "Hide Sidebar" : "Show Sidebar") { sidebarVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button("Grid    G") { lib.showGrid() }
            Button("Loupe    Space") { lib.toggleLoupe() }
            Button("100% Zoom    Z") { lib.toggleZoom() }
            Divider()
            Button("Keyboard Shortcuts    ?") { lib.showShortcuts = true }
        }

        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { lib.showShortcuts = true }
            Button("Show Tips Again") { TipGuide.shared.handle(.showAgain) }
            Divider()
            Button("Getting Started Guide") {
                NSWorkspace.shared.open(URL(string: "https://github.com/openedtools/winnow/blob/main/docs/GETTING-STARTED.md")!)
            }
        }
    }
}

private struct SubfoldersToggle: View {
    let lib: Library
    @AppStorage("includeSubfolders") private var on = false
    var body: some View {
        Toggle("Include Subfolders", isOn: Binding(get: { on }, set: { _ in lib.toggleSubfolders() }))
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!lib.hasFolder)
    }
}

private struct AdvanceToggle: View {
    @AppStorage("advanceAfterLabel") private var advance = true
    var body: some View { Toggle("Advance After Labeling    A", isOn: $advance) }
}
