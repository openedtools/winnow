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

        override func didMoveToWindow() {
            super.didMoveToWindow()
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
