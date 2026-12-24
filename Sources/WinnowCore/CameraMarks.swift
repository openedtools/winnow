import Foundation

/// One press of a mark button.
enum Mark: Equatable {
    case label(ColorLabel), stars(Int), reject
}

extension MarkState {
    static let none = MarkState(label: nil, rating: 0, rejected: false)

    /// The same rules as `Library` for one photo: the same color or stars again clears them, and either ends a reject.
    func applying(_ mark: Mark) -> MarkState {
        var new = self
        switch mark {
        case .label(let color):
            new.label = label == color.rawValue && !rejected ? nil : color.rawValue
            if new.label != nil { new.rejected = false }
        case .stars(let n):
            new.rating = rating == n && !rejected ? 0 : n
            if new.rating > 0 { new.rejected = false }
        case .reject: new.rejected.toggle()
        }
        return new
    }

    /// Marked as worth having: a color or stars, and not rejected.
    var isKeeper: Bool { !rejected && (label != nil || rating > 0) }

    /// Records these marks for a file as if they had been made on it: Winnow's own record, and the sidecar when
    /// those are on. For a file no open `Library` is showing.
    func save(for file: URL) throws {
        guard let stamp = PhotoStamp.current(file.path) else { throw CocoaError(.fileNoSuchFile) }
        MarkStore.shared.set(self, for: "\(file.lastPathComponent)|\(stamp.size)|\(stamp.modifiedSecond)")
        if Pref.writeSidecars {
            try XMPSidecar.write(to: XMPSidecar.url(for: file), label: label.flatMap(ColorLabel.init(rawValue:)),
                                 rating: rating, rejected: rejected)
        }
    }
}

/// Marks made on photos still in the camera, before there is a file to mark. The camera is only ever read, so they
/// live here, saved at every change: camera Wi-Fi drops often, and that must not cost anyone their culling.
final class CameraMarks {
    struct Entry: Codable, Equatable {
        var marks: MarkState
        /// Changed since a download last carried them to a file.
        var pending: Bool
    }

    private var entries: [String: Entry] = [:]
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? (MarkStore.directoryOverride ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Winnow", isDirectory: true))
            .appendingPathComponent("camera-marks.json")
        if let data = try? Data(contentsOf: self.file),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = saved }
    }

    /// Which photo, from what the camera says about it. The date stays the camera's own text: read as a time it
    /// would change with the phone's time zone, and lose the marks on a trip.
    static func key(model: String, title: String, date: String?, size: Int64?) -> String {
        [model, title, date ?? "", size.map(String.init) ?? ""].joined(separator: "|")
    }

    var all: [String: Entry] { entries }
    subscript(key: String) -> Entry? { entries[key] }
    func marks(_ key: String) -> MarkState { entries[key]?.marks ?? .none }

    /// Returns false when it couldn't be saved to disk.
    @discardableResult
    func set(_ entry: Entry?, for key: String) -> Bool { set([key: entry]) }

    /// Several at once, written to disk once. A nil entry forgets that photo's marks.
    @discardableResult
    func set(_ changes: [String: Entry?]) -> Bool {
        for (key, entry) in changes { entries[key] = entry }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    /// Gives a downloaded file its marks. A copy that was already there keeps its own (it may have been marked since)
    /// unless the ones made on the camera's photo are newer.
    func carry(_ key: String, to photo: URL, isNew: Bool) throws {
        guard var entry = entries[key], isNew || entry.pending else { return }
        try entry.marks.save(for: photo)
        entry.pending = false
        set(entry, for: key)
    }
}
