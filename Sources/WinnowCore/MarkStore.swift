import Foundation

/// Local backup of culling decisions, keyed by a file fingerprint (name + size + mtime).
/// Lives in Application Support so decisions survive even when XMP sidecars can't be
/// written (read-only card, sidecars turned off) — and never touches the user's folders.
final class MarkStore {
    static let shared = MarkStore()

    private var map: [String: MarkState] = [:]
    private let lock = NSLock()
    private let fileURL: URL
    private let queue = DispatchQueue(label: "winnow.markstore", qos: .utility)
    private var saveScheduled = false

    /// Tests give each library its own store. This is the net under them: a test that reaches a shared store anyway
    /// lands in a temp directory, never in the user's real data.
    static var directoryOverride: URL?

    /// Where Winnow keeps its own records (marks.json, unwritten-sidecars.json).
    static var defaultDirectory: URL {
        directoryOverride ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Winnow", isDirectory: true)
    }

    init(directory: URL? = nil) {
        let dir = directory ?? Self.defaultDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("marks.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: MarkState].self, from: data) {
            map = decoded
        }
    }

    func state(for fingerprint: String) -> MarkState? {
        lock.lock(); defer { lock.unlock() }
        return map[fingerprint]
    }

    func set(_ state: MarkState, for fingerprint: String) {
        lock.lock()
        if state.isEmpty { map.removeValue(forKey: fingerprint) } else { map[fingerprint] = state }
        lock.unlock()
        scheduleSave()
    }

    private func scheduleSave() {
        queue.async {
            guard !self.saveScheduled else { return }
            self.saveScheduled = true
            self.queue.asyncAfter(deadline: .now() + 1.0) { self.writeNow() }
        }
    }

    /// Synchronous flush (used at quit).
    func flush() { queue.sync { self.writeNow() } }

    private func writeNow() {
        saveScheduled = false
        lock.lock(); let snapshot = map; lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
