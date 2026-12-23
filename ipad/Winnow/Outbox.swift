import SwiftUI
import Photos

/// Sends photos to the Photos app or the share sheet. Both need finished files first, so an ordinary copy job makes
/// them in a temporary folder of Winnow's own; the originals are only ever read.
@MainActor @Observable
final class Outbox {
    enum Destination { case photosApp, share }
    struct Shared: Identifiable { let id = UUID(); let files: [URL] }

    /// Making the files.
    private(set) var job: ExportJob?
    /// Handing finished files to Photos.
    private(set) var saved = 0
    private(set) var saving = 0
    /// Files ready for the share sheet.
    var sharing: Shared?
    /// Winnow may not add to Photos: say where to change that.
    var needsPermission = false
    @ObservationIgnored private var stopped = false
    /// From the tap to the end, including while iOS asks for permission.
    private(set) var busy = false

    var progress: Double { saving > 0 ? Double(saved) / Double(saving) : job?.progress ?? 0 }
    var status: String? {
        if saving > 0 { return "Saving to Photos, \(min(saved + 1, saving)) of \(saving)…" }
        guard let job else { return nil }
        return "\(job.madeJPEGs ? "Making JPG" : "Getting ready"), \(min(job.done + 1, job.total)) of \(job.total)…"
    }

    func stop() { stopped = true; job?.cancel() }

    func send(_ photos: [Photo], as format: ExportJob.Format, to destination: Destination, in lib: Library) {
        guard !busy, !photos.isEmpty else { return }
        busy = true
        stopped = false
        Task {
            defer { busy = false; job = nil; saving = 0; saved = 0 }
            if destination == .photosApp {
                // Adding only: Winnow never gets to see what is in the library.
                let answer = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard answer == .authorized || answer == .limited else { needsPermission = true; return }
            }
            Self.clear()
            // Named for the device, because "“iPhone” is full." is what a full one then says.
            let folder = Self.root.appendingPathComponent(UUID().uuidString).appendingPathComponent(ThisDevice.name, isDirectory: true)
            let made = await make(photos, as: format, in: folder)
            let files = Self.files(in: folder)
            if stopped { Self.clear(); lib.flash(destination == .photosApp ? "Stopped. Nothing was saved to Photos." : "Stopped. Nothing was shared."); return }

            var notes: [String] = []
            if let reason = made.stopReason { notes.append(reason) }
            if !made.failures.isEmpty { notes.append("\(made.failures.count) couldn't be read.") }
            if made.smaller > 0 { notes.append("\(made.smaller) came out smaller than you picked: this device can't develop that camera's RAW files.") }

            switch destination {
            case .share:
                if !files.isEmpty { sharing = Shared(files: files) }
                if !notes.isEmpty { lib.flash((["\(files.count) of \(photos.count) ready to share."] + notes).joined(separator: " "), duration: 8) }
                else if files.isEmpty { lib.flash("Those photos couldn't be shared.", duration: 5) }
            case .photosApp:
                let added = await addToPhotos(files)
                if added > 0 { TipGuide.shared.handle(.copied) }
                Self.clear()
                if stopped { notes.insert("Stopped.", at: 0) }
                else if added < files.count { notes.append("Photos didn't accept \(files.count - added).") }
                let what = added == photos.count ? "Saved \(added) to Photos." : "Saved \(added) of \(photos.count) to Photos."
                lib.flash(([what] + notes).joined(separator: " "), duration: notes.isEmpty ? 2.5 : 8)
            }
        }
    }

    private func make(_ photos: [Photo], as format: ExportJob.Format, in folder: URL) async -> ExportJob {
        let job = ExportJob()
        self.job = job
        // Labels files mean nothing to Photos or a message, and a camera's paired JPEG would show up as a second photo.
        let options = ExportJob.Options(includeSidecars: false, includeCompanions: false, embedMarks: false, format: format)
        await withCheckedContinuation { done in
            job.onFinish = { done.resume() }
            job.start(photos: photos, to: folder, options: options)
        }
        return job
    }

    /// One at a time, so one file Photos refuses doesn't take the others with it. Returns how many went in.
    private func addToPhotos(_ files: [URL]) async -> Int {
        saving = files.count
        var added = 0
        for file in files {
            if stopped { break }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true          // no second copy, so a big batch needs its space only once
                    options.originalFilename = file.lastPathComponent
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
                }
                added += 1
            } catch {}
            saved += 1
        }
        return added
    }

    // MARK: Temporary files

    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("Outbox", isDirectory: true)

    /// Shared files stay until the next time: an app may still be reading them after the share sheet closes.
    static func clear() { try? FileManager.default.removeItem(at: root) }

    private static func files(in folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return all.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

/// The system's share sheet: Messages, Mail, AirDrop and the rest.
struct ShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: files, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, sent, _, _ in if sent { TipGuide.shared.handle(.copied) } }
        return sheet
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
