import SwiftUI
import UniformTypeIdentifiers

/// What to copy (the RAW files, or a JPG of each at a chosen size) and where it goes: Photos, another app, or Files.
/// Copies only: the card is never changed.
struct CopySheet: View {
    let lib: Library
    let access: FolderAccess
    let outbox: Outbox
    /// The photos to copy: everything shown, or the one being viewed.
    let ids: [Int]
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @AppStorage("copyAsJPEG") private var asJPEG = false
    /// Pixels on the long edge; 0 is the photo's own size.
    @AppStorage("copyJPEGEdge") private var edge = 2048

    private static let edges = [1080, 2048, 3000, 4096, 0]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ids.count == 1 ? shown.first?.name ?? "Copy 1 photo" : "Copy \(ids.count) photos").lineLimit(1).truncationMode(.middle).font(.title2.weight(.bold))
                        Text(ids.count == 1 ? "Your card stays as it is."
                             : ids.count < lib.visibleCount ? "The photos you selected. Your card stays as it is."
                             : lib.filter.isActive
                             ? "The photos shown now. Your card stays as it is, and each label goes along."
                             : "That's every photo. For only your picks, tap Labeled or a color at the top first. Your card stays as it is.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Copy as", selection: $asJPEG) {
                            Text(hasRAW ? "RAW files" : "Original files").tag(false)
                            Text("JPG").tag(true)
                        }
                        .pickerStyle(.segmented)
                        if asJPEG {
                            Picker("Size", selection: $edge) {
                                ForEach(Self.edges, id: \.self) { Text($0 == 0 ? "Full" : "\($0, format: .number.grouping(.never))").tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 10) {
                        Button { send(to: .photosApp) } label: {
                            row("photo.on.rectangle.angled", "Save to Photos", "The Photos app on this \(ThisDevice.name)")
                        }
                        Button { send(to: .share) } label: {
                            row("square.and.arrow.up", "Share…", "Messages, Mail, AirDrop and other apps")
                        }
                        Button { copyHere() } label: {
                            row(ThisDevice.symbol, "Save to Files", "On My \(ThisDevice.name) ▸ Winnow ▸ \(folderName)")
                        }
                        Button { choosing = true } label: {
                            row("folder", "Choose a Folder…", "iCloud Drive, a drive, or anywhere in Files")
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                access.hold(url)
                start(to: url)
            }
        }
        .presentationDetents([.fraction(ThisDevice.isPhone ? 0.86 : 0.9), .large])
    }

    private var shown: [Photo] { ids.compactMap { lib.photos.indices.contains($0) ? lib.photos[$0] : nil } }
    private var hasRAW: Bool { shown.contains(where: \.isRAW) }

    private var detail: String {
        guard asJPEG else {
            let bytes = shown.reduce(Int64(0)) { $0 + $1.fileSize }
            return "Exactly as shot, for editing later. About \(bytes.formatted(.byteCount(style: .file)))."
        }
        switch edge {
        case 0: return "As large as each photo is. Every RAW is developed, so this is the slowest."
        case 1080: return "1080 pixels on the long side. Quick to make and small to send."
        case 2048: return "2048 pixels on the long side. Good for messages and posting."
        case 3000: return "3000 pixels on the long side. Good for small prints."
        default: return "\(edge) pixels on the long side. Sharp on a 4K screen."
        }
    }

    /// JPGs get their own folder, so they never sit beside the RAW files under the same names.
    private var folderName: String { lib.folderTitle + (asJPEG ? " JPG" : "") }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }

    private func copyHere() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        start(to: docs.appendingPathComponent(folderName, isDirectory: true))
    }

    private var format: ExportJob.Format { asJPEG ? .jpeg(longEdge: edge == 0 ? nil : edge) : .originals }

    private func send(to destination: Outbox.Destination) {
        outbox.send(shown, as: format, to: destination, in: lib)
        dismiss()
    }

    private func start(to folder: URL) {
        var options = ExportJob.Options()
        options.format = format
        lib.copyPhotos(ids: ids, to: folder, options: options)
        dismiss()
    }
}
