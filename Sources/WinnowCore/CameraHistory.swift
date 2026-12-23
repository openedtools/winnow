import Foundation

/// Which of a camera's photos have been downloaded before, so the next visit can point out only the new ones.
/// Remembers photos by what the camera says about them (`CameraMarks.key`), never the photos themselves, and stays
/// true after the downloads are copied elsewhere and deleted.
///
/// One line per photo, only ever added to: a trip of thousands costs one short write each, and an app closed
/// mid-write loses at most the last line.
final class CameraHistory {
    private var keys: Set<String> = []
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? CameraMarks.folder.appendingPathComponent("camera-downloaded.txt")
        if let text = try? String(contentsOf: self.file, encoding: .utf8) {
            keys = Set(text.split(separator: "\n").map(String.init))
        }
    }

    func has(_ key: String) -> Bool { keys.contains(Self.line(key)) }

    func add(_ key: String) {
        let line = Self.line(key)
        guard keys.insert(line).inserted else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) {
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: file.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        // The line break goes first, so a line cut short can't swallow the next one.
        try? handle.write(contentsOf: Data(("\n" + line).utf8))
    }

    /// The photos to call new. None when nothing here was downloaded before: then "new" says nothing.
    func new(among found: [String]) -> Set<String> {
        let fresh = Set(found.filter { !has($0) })
        return fresh.count == Set(found).count ? [] : fresh
    }

    private static func line(_ key: String) -> String { key.split(whereSeparator: \.isNewline).joined(separator: " ") }
}
