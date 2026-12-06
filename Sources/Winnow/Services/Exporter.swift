import Foundation
import Observation

/// Copies the keepers somewhere else. Always a copy — originals are never moved or deleted.
/// On APFS, same-volume copies are instant clones; across volumes they stream normally.
@Observable
final class ExportJob {
    enum State: Equatable { case idle, running, finished, cancelled }

    var state: State = .idle
    var done = 0
    var total = 0
    var copied = 0
    var skipped = 0
    var failures: [String] = []
    var currentName = ""
    var destination: URL?
    /// Called on the main queue when the job ends (finished or cancelled).
    @ObservationIgnored var onFinish: (() -> Void)?

    @ObservationIgnored private var cancelFlag = false

    var progress: Double { total == 0 ? 0 : Double(done) / Double(total) }

    struct Options {
        var includeSidecars = true
        var includeCompanions = true
        /// Also stamp the label/rating into an XMP sidecar next to each copy.
        var embedMarks = true
    }

    func cancel() { cancelFlag = true }

    func start(photos: [Photo], to destination: URL, options: Options) {
        self.destination = destination
        state = .running
        done = 0; copied = 0; skipped = 0; failures = []
        total = photos.count
        cancelFlag = false

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let fm = FileManager.default
            do { try fm.createDirectory(at: destination, withIntermediateDirectories: true) } catch {
                DispatchQueue.main.async {
                    self.failures.append("Can't create \(destination.lastPathComponent): \(error.localizedDescription)")
                    self.state = .finished
                    self.onFinish?()
                }
                return
            }

            for photo in photos {
                if cancelFlag { break }
                DispatchQueue.main.async { self.currentName = photo.name }

                var sources = [photo.url]
                if options.includeCompanions { sources += photo.companions }
                var newPrimary: URL?
                var ok = true
                for (i, src) in sources.enumerated() {
                    switch Self.copy(src, into: destination) {
                    case .copied(let url): if i == 0 { newPrimary = url }
                    case .skipped(let url): if i == 0 { newPrimary = url }
                    case .failed(let message): ok = false; DispatchQueue.main.async { self.failures.append("\(src.lastPathComponent): \(message)") }
                    }
                }

                if options.includeSidecars, ok, let primary = newPrimary {
                    let sidecarDest = XMPSidecar.url(for: primary)
                    let existing = photo.sidecar ?? XMPSidecar.url(for: photo.url)
                    if fm.fileExists(atPath: existing.path), !fm.fileExists(atPath: sidecarDest.path) {
                        try? fm.copyItem(at: existing, to: sidecarDest)
                    }
                    if options.embedMarks, photo.label != nil || photo.rating > 0 || photo.rejected {
                        try? XMPSidecar.write(to: sidecarDest, label: photo.label, rating: photo.rating, rejected: photo.rejected)
                    }
                }

                DispatchQueue.main.async {
                    self.done += 1
                    if ok { self.copied += 1 }
                }
            }
            DispatchQueue.main.async {
                self.state = self.cancelFlag ? .cancelled : .finished
                self.currentName = ""
                self.onFinish?()
            }
        }
    }

    private enum CopyResult { case copied(URL), skipped(URL), failed(String) }

    private static func copy(_ source: URL, into folder: URL) -> CopyResult {
        let fm = FileManager.default
        var target = folder.appendingPathComponent(source.lastPathComponent)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1

        // Same name already there: identical size means we already copied it — skip; otherwise keep both.
        var counter = 1
        while fm.fileExists(atPath: target.path) {
            let existing = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
            if existing == size { return .skipped(target) }
            let stem = source.deletingPathExtension().lastPathComponent
            target = folder.appendingPathComponent("\(stem)-\(counter).\(source.pathExtension)")
            counter += 1
        }
        do {
            try fm.copyItem(at: source, to: target)
            let written = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -3
            guard written == size else {
                try? fm.removeItem(at: target)
                return .failed("copy was incomplete (\(written) of \(size) bytes)")
            }
            return .copied(target)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
