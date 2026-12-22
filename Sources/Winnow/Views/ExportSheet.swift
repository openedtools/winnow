import SwiftUI
import AppKit

struct ExportSheet: View {
    @Bindable var lib: Library
    @State private var job = ExportJob()
    @State private var scope: Scope = .shown
    @State private var destination: URL?
    @State private var subfolder = ""
    @State private var options = ExportJob.Options()
    @State private var exported: [Photo] = []
    @AppStorage("copyAsJPEG") private var asJPEG = false
    @AppStorage("copyJPEGEdge") private var edge = ExportJob.JPEGSize.usual
    @Environment(\.dismiss) private var dismiss

    enum Scope: String, CaseIterable, Identifiable {
        case selected = "Selected"
        case shown = "All shown"
        var id: String { rawValue }
    }

    private var photos: [Photo] { lib.photosForExport(selectedOnly: scope == .selected) }

    private var finalFolder: URL? {
        guard let destination else { return nil }
        let name = subfolder.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? destination : destination.appendingPathComponent(name, isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Copy to Folder").font(.title3.weight(.semibold))

            switch job.state {
            case .idle: setup
            case .running: progress
            case .finished, .cancelled: summary
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            scope = lib.selectionCount > 1 ? .selected : .shown
            if destination == nil, let folder = lib.folderURL { subfolder = Self.suggestedName(for: folder) }
        }
    }

    // MARK: Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Photos", selection: $scope) {
                    Text("Selected (\(lib.selectionCount))").tag(Scope.selected)
                    Text("All shown (\(lib.visibleCount))").tag(Scope.shown)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("\(photos.count) photo\(photos.count == 1 ? "" : "s")" + (asJPEG ? "" : " · \(Self.sizeText(photos))"))
                    .font(.callout).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Picker("Copy as", selection: $asJPEG) {
                    Text(photos.contains(where: \.isRAW) ? "RAW files" : "Original files").tag(false)
                    Text("JPG").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if asJPEG {
                    Picker("Size", selection: $edge) {
                        ForEach(ExportJob.JPEGSize.edges, id: \.self) { Text(ExportJob.JPEGSize.title($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Text(asJPEG ? ExportJob.JPEGSize.detail(edge) : "Exactly as shot, for editing later.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Destination").font(.callout.weight(.medium))
                HStack {
                    Text(destination?.path ?? "Choose a folder…")
                        .lineLimit(1).truncationMode(.head)
                        .foregroundStyle(destination == nil ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose…") { chooseFolder() }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
                HStack {
                    Text("New subfolder").foregroundStyle(.secondary)
                    TextField("optional", text: $subfolder).textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Include XMP sidecars (labels & ratings travel with the files)", isOn: $options.includeSidecars)
                if !asJPEG { Toggle("Include paired JPEGs", isOn: $options.includeCompanions) }
            }
            .toggleStyle(.checkbox)

            Text("Originals are never moved or changed — this only makes copies.")
                .font(.footnote).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("\(asJPEG ? "Make" : "Copy") \(photos.count) \(asJPEG ? "JPG" : "Photo")\(photos.count == 1 ? "" : "s")") {
                    guard let folder = finalFolder else { return }
                    options.embedMarks = options.includeSidecars
                    options.format = asJPEG ? ExportJob.JPEGSize.format(edge) : .originals
                    exported = photos
                    job.onFinish = { [weak job] in guard let job else { return }; if job.copied + job.skipped > 0 { TipGuide.shared.handle(.copied) } }
                    job.start(photos: photos, to: folder, options: options)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(destination == nil || photos.isEmpty)
            }
        }
    }

    // MARK: Running

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: job.progress)
            Text("\(job.madeJPEGs ? "Making JPG" : "Copying") \(job.done + 1) of \(job.total)  ·  \(job.currentName)")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            HStack { Spacer(); Button("Stop") { job.cancel() } }
        }
    }

    // MARK: Done

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            let stopped = job.state == .cancelled || job.stopReason != nil
            Label(stopped ? "Stopped" : "Done",
                  systemImage: stopped ? "pause.circle.fill" : "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(stopped ? Color.orange : Color.green)
            if let reason = job.stopReason {
                Text(reason).fixedSize(horizontal: false, vertical: true)
            }
            Text("\(job.copied) \(job.madeJPEGs ? "made" : "copied")" + (job.skipped > 0 ? " · \(job.skipped) already there" : "") + (job.failures.isEmpty ? "" : " · \(job.failures.count) failed"))
            if job.smaller > 0 {
                Text("\(job.smaller) came out smaller than you picked: this Mac can't develop that camera's RAW files, so the picture inside the RAW was used.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if stopped, job.done < job.total {
                Text("\(job.total - job.done) not copied yet. Every photo in the destination is complete; nothing was left half-written. Run the copy again to finish: photos already there are skipped.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !job.failures.isEmpty {
                ScrollView { Text(job.failures.joined(separator: "\n")).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 90)
            }
            cleanup
            HStack {
                Spacer()
                if let dest = job.destination {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Offered only when every photo copied cleanly: the labeled keepers are safe, so the photos
    /// you never labeled can be cleared off the card.
    @ViewBuilder private var cleanup: some View {
        let ok = job.allSafe && !exported.isEmpty
        let leftovers = ok ? CardCleaner.leftovers(in: lib.photos, excluding: exported) : []
        if !leftovers.isEmpty {
            let size = Self.sizeText(leftovers)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Label("Free up space on the card", systemImage: "externaldrive.badge.minus").font(.callout.weight(.semibold))
                Text("\(leftovers.count) other photo\(leftovers.count == 1 ? "" : "s") (\(size)) weren’t copied and have no label or rating. Your \(exported.count) copied photo\(exported.count == 1 ? " is" : "s are") safe in the destination.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Delete Them from the Card…") {
                    dismiss()
                    DeleteFlow.confirmAndDelete(leftovers, lib: lib,
                                                reason: "These weren’t copied and have no label or rating. The \(exported.count) you copied are safe in “\(job.destination?.lastPathComponent ?? "the destination")”.")
                }
                .foregroundStyle(Color(nsColor: .systemRed))
            }
        }
    }

    // MARK: Helpers

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where should the copies go?"
        if panel.runModal() == .OK { destination = panel.url }
    }

    private static func suggestedName(for folder: URL) -> String { "" }

    private static func sizeText(_ photos: [Photo]) -> String {
        let bytes = photos.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
