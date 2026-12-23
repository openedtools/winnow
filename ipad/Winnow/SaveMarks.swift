import UIKit

/// Marks are written a moment after they are made, several at a time. iOS can pause the app as soon as it leaves the
/// screen, and end it later without a word, so whatever is waiting is written on the way out.
@MainActor
enum SaveMarks {
    static func beforeSleeping() {
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        // Off the main thread: a slow card must not freeze the app on its way out.
        DispatchQueue.global(qos: .userInitiated).async {
            MarkStore.shared.flush()
            SidecarWriter.shared.flush()
            DispatchQueue.main.async(execute: end)
        }
    }
}
