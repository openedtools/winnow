import UIKit

/// Keeps the screen on while something slow runs: a locked iPhone pauses the app, which ends a camera download and
/// lets a pulled card end a copy. Several things can ask at once; the screen may sleep again when none does.
@MainActor
enum StayAwake {
    private static var reasons: Set<String> = []

    static func set(_ on: Bool, for reason: String) {
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}
