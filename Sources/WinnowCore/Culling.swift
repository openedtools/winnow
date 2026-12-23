import Foundation
import Observation

/// The decisions about photos: labels, ratings and rejects, undo, and getting each one onto disk.
///
/// The photos stay in `Library`'s list and are handed in for each command. Every change, undo and redo included, goes
/// to Winnow's own record (`MarkStore`) and, unless turned off, to the photo's XMP sidecar. Originals are never written.
@Observable
final class Culling {
    /// What a command did: which photos changed (none, if they already had the mark) and what to tell the user.
    struct Result {
        let changed: [Int]
        let message: String
    }

    private(set) var canUndo = false
    private(set) var canRedo = false

    private struct Change { let id: Int; let before: MarkState; let after: MarkState }
    @ObservationIgnored private var undoStack: [[Change]] = []
    @ObservationIgnored private var redoStack: [[Change]] = []
    private let marks: MarkStore
    private let sidecars: SidecarWriter

    init(marks: MarkStore, sidecars: SidecarWriter) {
        self.marks = marks
        self.sidecars = sidecars
    }

    // MARK: - Marking

    /// `toggle`: a label that every one of these photos already has is taken off instead.
    func setLabel(_ label: ColorLabel?, toggle: Bool, on ids: [Int], in photos: inout [Photo]) -> Result {
        let allHave = label != nil && ids.allSatisfy { photos[$0].label == label }
        let new = (toggle && allHave) ? nil : label
        return apply(new.map { $0.name } ?? "Label cleared", to: ids, in: &photos) { $0.label = new }
    }

    /// Rating a rejected photo takes the reject back. `toggle` works as for labels.
    func setRating(_ rating: Int, toggle: Bool, on ids: [Int], in photos: inout [Photo]) -> Result {
        let allHave = rating > 0 && ids.allSatisfy { photos[$0].rating == rating && !photos[$0].rejected }
        let new = (toggle && allHave) ? 0 : rating
        return apply(new == 0 ? "Rating cleared" : String(repeating: "★", count: new), to: ids, in: &photos) {
            $0.rating = new
            if new > 0 { $0.rejected = false }
        }
    }

    func toggleReject(on ids: [Int], in photos: inout [Photo]) -> Result {
        let allRejected = ids.allSatisfy { photos[$0].rejected }
        return apply(allRejected ? "Un-rejected" : "Rejected", to: ids, in: &photos) { $0.rejected = !allRejected }
    }

    /// Marks made somewhere else, by file, as one step to undo.
    func add(_ new: [URL: MarkState], to ids: [Int], in photos: inout [Photo]) -> Result {
        let changed = apply("", to: ids, in: &photos) { photo in if let marks = new[photo.url] { photo.markState = marks } }.changed
        return Result(changed: changed, message: "Marks added to \(ids.count) photo\(ids.count == 1 ? "" : "s")")
    }

    private func apply(_ text: String, to ids: [Int], in photos: inout [Photo], _ mutate: (inout Photo) -> Void) -> Result {
        var changes: [Change] = []
        for id in ids {
            let before = photos[id].markState
            mutate(&photos[id])
            let after = photos[id].markState
            if before != after { changes.append(Change(id: id, before: before, after: after)) }
        }
        if !changes.isEmpty {
            undoStack.append(changes)
            if undoStack.count > 500 { undoStack.removeFirst() }
            redoStack.removeAll()
            updateFlags()
            save(changes, of: photos)
        }
        return Result(changed: changes.map(\.id), message: ids.count > 1 ? "\(text) · \(ids.count) photos" : text)
    }

    // MARK: - Undo

    /// Takes back the last change, or returns nil when there is none.
    func undo(in photos: inout [Photo]) -> Result? {
        guard let changes = undoStack.popLast() else { return nil }
        redoStack.append(changes)
        for c in changes { photos[c.id].markState = c.before }
        return replayed(changes, "Undo", photos)
    }

    func redo(in photos: inout [Photo]) -> Result? {
        guard let changes = redoStack.popLast() else { return nil }
        undoStack.append(changes)
        for c in changes { photos[c.id].markState = c.after }
        return replayed(changes, "Redo", photos)
    }

    private func replayed(_ changes: [Change], _ verb: String, _ photos: [Photo]) -> Result {
        updateFlags()
        save(changes, of: photos)
        return Result(changed: changes.map(\.id), message: "\(verb) · \(changes.count) photo\(changes.count == 1 ? "" : "s")")
    }

    /// Call when the list is replaced or renumbered: undo steps name photos by their place in it.
    func forgetUndo() {
        undoStack = []; redoStack = []
        updateFlags()
    }

    private func updateFlags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }

    // MARK: - Saving

    private func save(_ changes: [Change], of photos: [Photo]) {
        for c in changes {
            let p = photos[c.id]
            marks.set(p.markState, for: p.fingerprint)
            if Pref.writeSidecars {
                sidecars.enqueue(sidecar: p.sidecar ?? XMPSidecar.url(for: p.url), photo: p.stamp,
                                 label: p.label, rating: p.rating, rejected: p.rejected)
            }
        }
    }
}
