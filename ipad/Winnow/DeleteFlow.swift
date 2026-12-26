import SwiftUI

/// The one place photos get deleted on iPad and iPhone. Always asks first and says exactly what will go. There is no
/// Trash on a memory card here, so every delete is for good, and nothing else can be touched while one runs.
@Observable
final class DeleteFlow {
    struct Request {
        let photos: [Photo]
        let title: String
        let message: String
        var button: String { photos.count == 1 ? "Delete Photo" : "Delete \(photos.count) Photos" }
    }

    /// Waiting for the person to answer.
    var asking: Request?
    /// How many photos are being deleted right now; 0 when none.
    private(set) var deleting = 0
    var busy: Bool { deleting > 0 }
    /// While copied photos are checked and deleted one by one: how many are done, and a way to stop.
    private(set) var checked: Int?
    @ObservationIgnored private var stopping = StopFlag()

    func stop() { stopping.set() }

    /// Deletes copied photos that are exactly the same as their copies. The caller has asked.
    func clear(_ receipts: [CopyReceipt], in lib: Library, done: @escaping () -> Void) {
        guard !busy, !receipts.isEmpty else { return }
        let flag = StopFlag()
        stopping = flag
        deleting = receipts.count
        checked = 0
        lib.deleteCopied(receipts, goOn: { !flag.isSet }) { [weak self] n in
            self?.checked = n
        } done: { [weak self] _ in
            self?.deleting = 0
            self?.checked = nil
            done()
        }
    }

    /// Set from the screen, read by the thread that deletes.
    private final class StopFlag {
        private var value = false
        private let lock = NSLock()
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    func ask(_ photos: [Photo], in lib: Library, rejects: Bool = false) {
        guard !photos.isEmpty, !busy, let folder = lib.folderURL else { return }
        asking = Request(photos: photos, title: Self.title(photos, folder: lib.folderTitle),
                         message: Self.message(photos, rejects: rejects, downloaded: CameraDownloads.contains(folder)))
    }

    func askRejected(in lib: Library) { ask(lib.rejectedPhotos, in: lib, rejects: true) }

    /// `done` gets true when the deleted photos were the last ones the filter showed, so there is no next one to see.
    func confirm(_ request: Request, in lib: Library, done: @escaping (_ noneLeft: Bool) -> Void) {
        asking = nil
        deleting = request.photos.count
        let filtered = lib.filter.isActive
        lib.delete(request.photos, mode: .permanent) { [weak self] _ in
            self?.deleting = 0
            done(lib.visible.isEmpty || (filtered && !lib.filter.isActive))
        }
    }

    static func title(_ photos: [Photo], folder: String) -> String {
        "Delete \(photos.count == 1 ? photos[0].name : "\(photos.count) photos") from “\(folder)”?"
    }

    static func message(_ photos: [Photo], rejects: Bool, downloaded: Bool) -> String {
        let one = photos.count == 1
        let marked = photos.filter { $0.label != nil || $0.rating > 0 }.count
        let bytes = photos.reduce(Int64(0)) { $0 + $1.fileSize }
        var lines: [String] = []
        if rejects { lines.append(one ? "This is the only photo you rejected in this folder." : "These are all the photos you rejected in this folder, including any a filter hides.") }
        if marked > 0 {
            lines.append(one ? "⚠︎ This photo has a color or stars." : "⚠︎ \(marked) of these \(marked == 1 ? "has" : "have") a color or stars.")
        }
        let paired = photos.contains { !$0.companions.isEmpty }
        lines.append("Frees at least \(bytes.formatted(.byteCount(style: .file)))." + (paired ? " The JPG saved with \(one ? "this RAW" : "each RAW") goes too." : ""))
        lines.append(downloaded ? "The photos on the camera stay. This can't be undone." : "This can't be undone.")
        return lines.joined(separator: "\n\n")
    }
}

/// The question, and a cover over everything while photos are deleted: the list is renumbered when it finishes, so
/// nothing may be picked, marked or copied meanwhile.
struct DeleteQuestions: ViewModifier {
    @Bindable var flow: DeleteFlow
    let lib: Library
    let done: (_ noneLeft: Bool) -> Void

    func body(content: Content) -> some View {
        content
            .disabled(flow.busy)
            .overlay {
                if flow.busy {
                    ZStack {
                        Color.black.opacity(0.5).ignoresSafeArea()
                        VStack(spacing: 16) {
                            if let checked = flow.checked {
                                ProgressView(value: Double(checked), total: Double(flow.deleting)).frame(maxWidth: 280)
                                Text("Checking and deleting \(min(checked + 1, flow.deleting)) of \(flow.deleting)… Keep the card plugged in.")
                                Button("Stop") { flow.stop() }.buttonStyle(.bordered)
                            } else {
                                ProgressView("Deleting \(flow.deleting == 1 ? "the photo" : "\(flow.deleting) photos")… Keep the card plugged in.")
                            }
                        }
                            .multilineTextAlignment(.center)
                            .padding(24)
                            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .padding(24)
                    }
                }
            }
            .alert(flow.asking?.title ?? "", isPresented: Binding(get: { flow.asking != nil }, set: { if !$0 { flow.asking = nil } }),
                   presenting: flow.asking) { request in
                Button(request.button, role: .destructive) { flow.confirm(request, in: lib, done: done) }
                Button("Cancel", role: .cancel) {}
            } message: { Text($0.message) }
    }
}
