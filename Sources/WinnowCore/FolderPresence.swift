import Foundation
import Observation

/// Whether the open folder is still there, and which card to open again when it comes back.
///
/// `Library` does the closing and opening; this knows why a folder went, what to say about it, and how to tell the
/// same card from another one. Disk checks run off the main thread, and answers arrive on the main queue.
@Observable
final class FolderPresence {
    enum Departure {
        /// The card or drive holding the folder was ejected or pulled.
        case volumeRemoved(URL)
        /// The folder was moved, renamed or deleted outside Winnow, or its card went unnoticed.
        case missing
    }

    private struct Pulled {
        let folder: URL
        let cursorName: String?
        /// One photo from the folder, to recognise the card when something mounts at the same path: many cards are
        /// all named "Untitled" and hold the same file names.
        let stamp: PhotoStamp?
    }

    private var pulled: Pulled?
    private let marks: MarkStore
    private let sidecars: SidecarWriter

    init(marks: MarkStore, sidecars: SidecarWriter) {
        self.marks = marks
        self.sidecars = sidecars
    }

    /// The folder closed because its card was removed, and the photo the cursor was on.
    var pulledFolder: URL? { pulled?.folder }
    var pulledCursorName: String? { pulled?.cursorName }

    /// Another folder is opening: stop waiting for the pulled card.
    func stopWaiting() { pulled = nil }

    static func isInside(_ url: URL, _ volume: URL) -> Bool {
        let path = url.standardizedFileURL.path, root = volume.standardizedFileURL.path
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func isMissing(_ folder: URL) -> Bool { !FileManager.default.fileExists(atPath: folder.path) }

    /// Calls `ifMissing` when `folder` is gone. A dropped network share or a sleeping drive can take seconds to answer.
    func check(_ folder: URL, ifMissing: @escaping () -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard Self.isMissing(folder) else { return }
            DispatchQueue.main.async(execute: ifMissing)
        }
    }

    /// Call just before closing `folder` because it went away, while its photos are still listed. For a removed card
    /// this puts the marks on disk and remembers the card for `volumeReturned`. Returns the notice to show.
    func willClose(_ folder: URL, because reason: Departure, cursor: Photo?, first: Photo?) -> (text: String, duration: TimeInterval) {
        switch reason {
        case .volumeRemoved(let volume):
            marks.flush()
            sidecars.flush()                            // anything still queued fails now and is kept for the card's return
            pulled = Pulled(folder: folder, cursorName: cursor?.name, stamp: (cursor ?? first)?.stamp)
            return ("“\(volume.lastPathComponent)” was removed, so its photos were closed. Your labels are saved. Put it back in to carry on.", 8)
        case .missing:
            return ("“\(folder.lastPathComponent)” was moved or deleted outside Winnow, so it was closed.", 5)
        }
    }

    /// A card or drive appeared. Finishes label writes that a pull interrupted, then calls `then` with the pulled
    /// folder's place on it if this is that same card and it is still being waited for, or nil. The card is checked by
    /// one of its photos (same size and modified time), not just its name. `then` runs only after the label writes
    /// finished, so a scan started there reads the new sidecars.
    func volumeReturned(_ volume: URL, then: @escaping (URL?) -> Void) {
        let target = pulled
        DispatchQueue.global(qos: .userInitiated).async { [sidecars] in
            sidecars.retryFailed(under: volume)
            let place = target.flatMap { Self.place(of: $0, on: volume) }
            DispatchQueue.main.async { [weak self] in
                then(self?.pulledFolder == target?.folder ? place : nil)
            }
        }
    }

    /// The same folder on this volume: itself, or rebased when the card came back under a new name.
    private static func place(of pulled: Pulled, on volume: URL) -> URL? {
        guard let stamp = pulled.stamp else { return nil }
        var place: URL?
        if isInside(pulled.folder, volume), stamp.isPresent {
            place = pulled.folder
        } else if let moved = stamp.onVolume(volume), moved.isPresent,
                  let relative = PhotoStamp.pathOnVolume(pulled.folder.path + "/") {
            place = volume.appendingPathComponent(relative, isDirectory: true)
        }
        return place.flatMap { isMissing($0) ? nil : $0 }
    }
}
