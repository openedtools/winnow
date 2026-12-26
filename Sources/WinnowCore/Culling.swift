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
        /// The shot that was kept, when this rejected the rest of its burst.
        var kept: Int?
    }

    private(set) var canUndo = false
    private(set) var canRedo = false

    private struct Change { let id: Int; let before: MarkState; let after: MarkState }
    private struct Step { let changes: [Change]; let kept: Int? }
    @ObservationIgnored private var undoStack: [Step] = []
    @ObservationIgnored private var redoStack: [Step] = []
    private let marks: MarkStore
    private let sidecars: SidecarWriter

    init(marks: MarkStore, sidecars: SidecarWriter) {
        self.marks = marks
        self.sidecars = sidecars
    }

    // MARK: - Marking

    /// A color takes a reject back, as stars do. `toggle`: a label that every one of these photos already has is taken
    /// off instead, unless one of them is rejected.
    func setLabel(_ label: ColorLabel?, toggle: Bool, on ids: [Int], in photos: inout [Photo]) -> Result {
        let allHave = label != nil && ids.allSatisfy { photos[$0].label == label && !photos[$0].rejected }
        let new = (toggle && allHave) ? nil : label
        return apply(new.map { $0.name } ?? "Label cleared", to: ids, in: &photos) {
            $0.label = new
            if new != nil { $0.rejected = false }
        }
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

    /// Rejects the other shots of a burst, as one step to undo that leads back to the one kept.
    func keep(_ id: Int, rejecting others: [Int], in photos: inout [Photo]) -> Result {
        apply("Rejected", to: others, keeping: id, in: &photos) { $0.rejected = true }
    }

    /// Marks made somewhere else, by file, as one step to undo.
    func add(_ new: [URL: MarkState], to ids: [Int], in photos: inout [Photo]) -> Result {
        let changed = apply("", to: ids, in: &photos) { photo in if let marks = new[photo.url] { photo.markState = marks } }.changed
        return Result(changed: changed, message: "Marks added to \(ids.count) photo\(ids.count == 1 ? "" : "s")")
    }

    /// Takes marks off, as one step to undo.
    func clear(_ what: ClearMarks, on ids: [Int], in photos: inout [Photo]) -> Result {
        apply("Marks cleared", to: ids, in: &photos) { $0.markState = what.applied(to: $0.markState) }
    }

    private func apply(_ text: String, to ids: [Int], keeping kept: Int? = nil, in photos: inout [Photo], _ mutate: (inout Photo) -> Void) -> Result {
        var changes: [Change] = []
        for id in ids {
            let before = photos[id].markState
            mutate(&photos[id])
            let after = photos[id].markState
            if before != after { changes.append(Change(id: id, before: before, after: after)) }
        }
        if !changes.isEmpty {
            undoStack.append(Step(changes: changes, kept: kept))
            if undoStack.count > 500 { undoStack.removeFirst() }
            redoStack.removeAll()
            updateFlags()
            save(changes, of: photos)
        }
        return Result(changed: changes.map(\.id), message: ids.count > 1 ? "\(text) · \(ids.count) photos" : text, kept: kept)
    }

    // MARK: - Undo

    /// Takes back the last change, or returns nil when there is none.
    func undo(in photos: inout [Photo]) -> Result? {
        guard let step = undoStack.popLast() else { return nil }
        redoStack.append(step)
        for c in step.changes { photos[c.id].markState = c.before }
        return replayed(step, "Undo", photos)
    }

    func redo(in photos: inout [Photo]) -> Result? {
        guard let step = redoStack.popLast() else { return nil }
        undoStack.append(step)
        for c in step.changes { photos[c.id].markState = c.after }
        return replayed(step, "Redo", photos)
    }

    private func replayed(_ step: Step, _ verb: String, _ photos: [Photo]) -> Result {
        let changes = step.changes
        updateFlags()
        save(changes, of: photos)
        return Result(changed: changes.map(\.id), message: "\(verb) · \(changes.count) photo\(changes.count == 1 ? "" : "s")", kept: step.kept)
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
