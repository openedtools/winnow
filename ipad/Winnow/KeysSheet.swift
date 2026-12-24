import SwiftUI
import GameController

/// Whether a hardware keyboard is attached. What the keys do shows only then.
@MainActor @Observable
final class KeyboardWatch {
    static let shared = KeyboardWatch()
    private(set) var attached = GCKeyboard.coalesced != nil

    private init() {
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { KeyboardWatch.shared.attached = GCKeyboard.coalesced != nil }
            }
        }
    }
}

/// A button's key, inside the button. Only with a keyboard, and only where there is room.
struct KeyHint: View {
    let key: String
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if KeyboardWatch.shared.attached, width == .regular {
            Text(key).font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

/// Opens the list of keys. Not there without a keyboard.
struct KeysButton: View {
    let show: () -> Void

    var body: some View {
        if KeyboardWatch.shared.attached {
            Button(action: show) { Image(systemName: "keyboard").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
                .accessibilityLabel("Keyboard shortcuts")
        }
    }
}

/// ? opens the list of keys, on layouts with and without a key of its own for it.
struct KeysListKey: View {
    let show: () -> Void

    var body: some View {
        Group {
            Button("", action: show).keyboardShortcut("/", modifiers: [])
            Button("", action: show).keyboardShortcut("/", modifiers: .shift)
            Button("", action: show).keyboardShortcut("?", modifiers: [])
            Button("", action: show).keyboardShortcut("?", modifiers: .shift)
        }
    }
}

/// Every key and what it does. The photo library lacks a few that a card has.
struct KeysSheet: View {
    enum Place { case card, photos }
    let place: Place
    @Environment(\.dismiss) private var dismiss

    private struct Group { let name: String; var keys: [(String, String)] }

    private var groups: [Group] {
        let card = place == .card
        var mark = Group(name: "Mark", keys: [("1 – 8", "Give a color, or take it back"), ("`  or  X", "Reject, or take it back")])
        if card { mark.keys.append(("0", "Clear the color")) }
        mark.keys.append(("⌘Z", "Undo"))
        let moment = Group(name: card ? "Bursts, on the large photo" : "Taken Together, on the large photo",
                           keys: [("K", "Keep this photo, reject the others"), ("⇧`  or  ⇧X", "Reject them all")])
        let move = Group(name: "Move around", keys: [
            ("←  →", "The photo before or after"),
            ("↑  ↓", "A row up or down, among the thumbnails"),
            ("Space", "Open the photo, or go back"),
            ("Esc", "Go back, or stop selecting"),
            ("Z", "Zoom in or out on the large photo"),
        ])
        var many = Group(name: "Many at once", keys: [("⇧ click", "Select everything up to this photo")])
        if card { many.keys.append(("⌘⌫", "Delete (Winnow asks first)")) }
        let filters = Group(name: "Show only", keys: [("F", "Labeled photos"), ("U", "Unlabeled photos")])
        return [mark, moment, move, many] + (card ? [filters] : [])
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups, id: \.name) { group in
                    Section(group.name) {
                        ForEach(group.keys, id: \.0) { key, what in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(key).font(.body.weight(.semibold).monospaced()).frame(width: 130, alignment: .leading)
                                Text(what).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                Section { } footer: { Text("Press ? to see this list. ` is the key left of 1; on some keyboards it is §.") }
            }
            .navigationTitle("Keyboard Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .presentationDetents([.large])
    }
}
