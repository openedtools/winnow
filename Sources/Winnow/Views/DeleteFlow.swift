import AppKit

/// The one place photos get deleted from disk. Always asks first, says exactly what will go,
/// defaults to the Trash, and warns when labeled or rated photos are in the set.
enum DeleteFlow {
    /// Delete every rejected photo in the folder (including any the filter hides) through the usual dialog.
    @MainActor
    static func confirmAndDeleteRejected(lib: Library) {
        confirmAndDelete(lib.rejectedPhotos, lib: lib,
                         reason: "These are the photos you marked as rejected (X or ⌫), including any the filter hides.")
    }

    @MainActor
    static func confirmAndDelete(_ photos: [Photo], lib: Library, reason: String? = nil) {
        guard !photos.isEmpty else { return }
        let plan = CardCleaner.plan(photos)
        let volume = CardCleaner.volumeInfo(for: photos[0].url)
        let size = ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
        let count = photos.count
        let kept = max(0, lib.totalCount - count)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(count) photo\(count == 1 ? "" : "s")" + (volume.external ? " from “\(volume.name)”?" : "?")

        var lines: [String] = []
        if let reason { lines.append(reason) }
        lines.append("That frees \(size) (RAW files, paired JPEGs and XMP sidecars)." + (kept > 0 ? " The other \(kept) photo\(kept == 1 ? "" : "s") stay\(kept == 1 ? "s" : "") untouched." : ""))
        if plan.marked > 0 {
            lines.append("⚠︎ \(plan.marked) of these \(plan.marked == 1 ? "has" : "have") a color label or star rating.")
        }
        lines.append(volume.external
                     ? "On a memory card the Trash doesn’t free space until you empty it. Choose Delete Permanently to free the space right now — that can’t be undone."
                     : "Photos moved to the Trash can be put back from there.")
        alert.informativeText = lines.joined(separator: "\n\n")

        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Delete Permanently")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[1].hasDestructiveAction = true

        switch alert.runModal() {
        case .alertFirstButtonReturn: lib.delete(photos, mode: .trash)
        case .alertSecondButtonReturn: lib.delete(photos, mode: .permanent)
        default: break
        }
    }
}
