import SwiftUI
import UIKit

/// Arrow keys, Space, Return and Esc from a hardware keyboard. iPadOS uses these to move its own focus, and a SwiftUI
/// `keyboardShortcut` can lose to that; only a `UIKeyCommand` can ask to go first. The SwiftUI shortcuts stay as a
/// second way in: one key press runs one command, the first one found, so nothing runs twice.
struct KeyCatcher: UIViewRepresentable {
    let actions: [String: () -> Void]

    init(_ actions: [String: () -> Void]) { self.actions = actions }

    func makeUIView(context: Context) -> Catcher { Catcher() }

    func updateUIView(_ view: Catcher, context: Context) {
        view.actions = actions
        view.listen()
    }

    final class Catcher: UIView {
        var actions: [String: () -> Void] = [:]
        /// Shift is down right now, as far as the keys sent here tell.
        fileprivate static var shift = false

        override var canBecomeFirstResponder: Bool { true }

        override var keyCommands: [UIKeyCommand]? {
            actions.keys.map { input in
                let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(run))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func run(_ command: UIKeyCommand) {
            if let input = command.input { actions[input]?() }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            note(presses, down: true)
            super.pressesBegan(presses, with: event)
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            note(presses, down: false)
            super.pressesEnded(presses, with: event)
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            Self.shift = false
            super.pressesCancelled(presses, with: event)
        }

        private func note(_ presses: Set<UIPress>, down: Bool) {
            for key in presses.compactMap(\.key) {
                if key.keyCode == .keyboardLeftShift || key.keyCode == .keyboardRightShift { Self.shift = down }
                else { Self.shift = key.modifierFlags.contains(.shift) }      // sets it right if a release was missed
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { Self.shift = false }
            listen()
        }

        /// Keys go to one view at a time. This one takes them, but never from a sheet or question in front.
        func listen() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, !self.isFirstResponder else { return }
                var next: UIResponder? = self.next
                while let here = next, !(here is UIViewController) { next = here.next }
                if (next as? UIViewController)?.presentedViewController == nil { self.becomeFirstResponder() }
            }
        }
    }
}

/// X, and the key left of 1 so rejecting sits beside the colors: ` on US keyboards, § on many others.
enum RejectKeys { static let all: [Character] = ["x", "`", "§"] }

/// The same keys with Shift reject every photo taken together. On the button that does it, so they work only beside it.
struct RejectAllKeys: View {
    let reject: () -> Void

    var body: some View {
        Group {
            ForEach(RejectKeys.all + ["~"], id: \.self) { Button("", action: reject).keyboardShortcut(KeyEquivalent($0), modifiers: .shift) }
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Whether Shift was held when the last tap or click began. SwiftUI's own `modifiers(.shift)` does not exist on iOS,
/// so this asks the touch's event and the `KeyCatcher` in front; in the simulator only the second one knows.
/// Watches the whole window and never takes a touch. Put one behind each grid.
struct ShiftClicks: UIViewRepresentable {
    private static var held = false

    /// Ask once per tap: the answer is forgotten, so an action without a tap (VoiceOver) never counts as Shift.
    static func take() -> Bool {
        defer { held = false }
        return held
    }

    func makeUIView(context: Context) -> UIView { Installer() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Installer: UIView {
        private let watcher = Watcher()

        override func willMove(toWindow new: UIWindow?) {
            super.willMove(toWindow: new)
            window?.removeGestureRecognizer(watcher)
            new?.addGestureRecognizer(watcher)
        }
    }

    private final class Watcher: UIGestureRecognizer {
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            ShiftClicks.held = event.modifierFlags.contains(.shift) || KeyCatcher.Catcher.shift
            state = .failed
        }
    }
}
