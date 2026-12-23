import AppKit
import SwiftUI

// The Mac-only parts of the shared models (Sources/WinnowCore has no AppKit, so the iPad app can use it too).

/// The main window, for checks like "is a sheet open?". Set by ContentView.
enum MainWindow {
    static weak var window: NSWindow?
}

extension ColorLabel {
    var nsColor: NSColor { NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1) }

    /// Readable text color when drawn on top of this label color.
    var textColor: NSColor { usesDarkText ? NSColor.black.withAlphaComponent(0.85) : .white }
}

extension Library {
    func revealInFinder() {
        let urls = targetIDs.map { photos[$0].url }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func openInDefaultApp() {
        for id in targetIDs.prefix(10) { NSWorkspace.shared.open(photos[id].url) }
    }
}
