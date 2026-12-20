import SwiftUI
import UniformTypeIdentifiers

/// The open folder: filter chips on top, the photo grid, and a copy bar while a copy runs.
struct LibraryView: View {
    @Bindable var lib: Library
    let signals: GridSignals
    let access: FolderAccess
    @Binding var viewing: Bool
    @AppStorage("padThumbSize") private var thumbSize = 170.0
    @State private var copying = false
    @State private var advance = Pref.advanceAfterLabel

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                FilterChips(lib: lib)
                Divider()
                if lib.isScanning {
                    Spacer(); ProgressView("Reading the photos…"); Spacer()
                } else if !lib.hasPhotos {
                    ContentUnavailableView("No photos here", systemImage: "photo.on.rectangle",
                                           description: Text("This folder has no photos Winnow can open. Try the card's DCIM folder."))
                } else if lib.visibleCount == 0 {
                    ContentUnavailableView {
                        Label("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
                    } actions: { Button("Show All") { lib.clearFilters() } }
                } else {
                    PhotoGrid(lib: lib, signals: signals, size: thumbSize) { id in
                        lib.setSelection([id], cursor: id, scroll: false)
                        viewing = true
                    }
                }
                if let job = lib.copyJob { CopyBar(job: job) }
            }
            .navigationTitle(lib.folderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { lib.closeFolder() } label: { Label("Close", systemImage: "chevron.backward") }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(lib.folderTitle).font(.headline)
                        Text("\(lib.totalCount) photos" + (lib.labeledCount > 0 ? " · \(lib.labeledCount) labeled" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { lib.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!lib.canUndo)
                        .keyboardShortcut("z", modifiers: .command)
                    Menu {
                        Picker("Sort", selection: Binding(get: { lib.sort }, set: { lib.setSort($0) })) {
                            ForEach(SortKey.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Picker("Size", selection: $thumbSize) {
                            Text("Small").tag(120.0); Text("Medium").tag(170.0); Text("Large").tag(260.0)
                        }
                        Toggle("Next Photo After Labeling", isOn: Binding(get: { advance }, set: { _ in
                            lib.toggleAdvance(); advance = Pref.advanceAfterLabel
                        }))
                        Toggle("Include Subfolders", isOn: Binding(get: { Pref.includeSubfolders }, set: { _ in lib.toggleSubfolders() }))
                    } label: { Label("Options", systemImage: "ellipsis.circle") }
                    Button { copying = true } label: {
                        Label("Copy \(lib.visibleCount)", systemImage: "square.and.arrow.down.on.square")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(lib.visibleCount == 0 || lib.copyJob != nil)
                }
            }
            .sheet(isPresented: $copying) { CopySheet(lib: lib, access: access) }
        }
    }
}

/// All · Labeled · Unlabeled, then one chip per color that is in use.
struct FilterChips: View {
    @Bindable var lib: Library

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All \(lib.totalCount)", on: !lib.filter.isActive) { lib.clearFilters() }
                chip("Labeled \(lib.labeledCount)", on: lib.filter.onlyLabeled) { lib.toggleLabeledOnly() }
                chip("Unlabeled \(lib.unlabeledCount)", on: lib.filter.onlyUnlabeled) { lib.toggleUnlabeledOnly() }
                Divider().frame(height: 22)
                ForEach(ColorLabel.allCases) { label in
                    let n = lib.labelCounts[label] ?? 0
                    if n > 0 || lib.filter.colors.contains(label) {
                        Button { lib.toggleColorFilter(label) } label: {
                            HStack(spacing: 6) {
                                Circle().fill(label.color).frame(width: 14, height: 14)
                                Text("\(n)").monospacedDigit()
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(lib.filter.colors.contains(label) ? Color.white.opacity(0.2) : Color.white.opacity(0.06),
                                        in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if lib.rejectedCount > 0 {
                    chip("Hide Rejected", on: lib.filter.hideRejected) {
                        var f = lib.filter; f.hideRejected.toggle(); lib.setFilter(f)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(on ? Color.accentColor : Color.white.opacity(0.06), in: Capsule())
                .foregroundStyle(on ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

struct PhotoGrid: View {
    let lib: Library
    let signals: GridSignals
    let size: Double
    let open: (Int) -> Void

    var body: some View {
        let _ = signals.reloads
        let _ = signals.selection
        let ids = lib.visible
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 10)], spacing: 10) {
                    ForEach(ids, id: \.self) { id in
                        ThumbCell(lib: lib, signals: signals, id: id, current: id == lib.cursorID)
                            .id(id)
                            .onTapGesture { open(id) }
                            .accessibilityAddTraits(.isButton)
                            .contextMenu {
                                ForEach(ColorLabel.allCases) { label in
                                    Button { lib.setSelection([id], cursor: id, scroll: false); lib.setLabel(label) } label: {
                                        Label(label.name, systemImage: "circle.fill")
                                    }
                                }
                                Button("Reject", systemImage: "xmark") { lib.setSelection([id], cursor: id, scroll: false); lib.toggleReject() }
                            }
                    }
                }
                .padding(14)
            }
            .onChange(of: signals.scrollTarget) { _, target in
                if let target { withAnimation { proxy.scrollTo(target.id, anchor: .center) } }
            }
            .onAppear { if let c = lib.cursorID { proxy.scrollTo(c, anchor: .center) } }
        }
    }
}

struct ThumbCell: View {
    let lib: Library
    let signals: GridSignals
    let id: Int
    let current: Bool
    @State private var image: CGImage?

    var body: some View {
        let _ = signals.items
        let photo = lib.photos.indices.contains(id) ? lib.photos[id] : nil
        VStack(spacing: 0) {
            ZStack {
                Color.white.opacity(0.05)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay(alignment: .topTrailing) {
                if photo?.rejected == true {
                    Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red).padding(6)
                }
            }
            .opacity(photo?.rejected == true ? 0.45 : 1)
            HStack(spacing: 4) {
                Text(photo?.name ?? "").font(.caption2.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let r = photo?.rating, r > 0 { Text(String(repeating: "★", count: r)).font(.caption2) }
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .foregroundStyle(photo?.label?.textSwiftUIColor ?? Color.secondary)
            .background(photo?.label?.color ?? Color.white.opacity(0.07))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(current ? Color.white : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .task(id: photo?.url) {
            guard let photo else { return }
            image = nil
            ImagePipeline.shared.loadThumbnail(photo, priority: Priority.visible) { img in
                DispatchQueue.main.async { image = img }
            }
        }
    }
}

struct CopyBar: View {
    let job: ExportJob
    var body: some View {
        HStack(spacing: 14) {
            ProgressView(value: job.progress).frame(maxWidth: 260)
            Text(job.state == .running ? "Copying \(job.done) of \(job.total)…" : "Finishing…")
                .font(.callout).monospacedDigit()
            Spacer()
            if job.state == .running { Button("Stop", role: .destructive) { job.cancel() } }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(.bar)
    }
}

/// Where the shown photos go. Copies only: the card is never changed.
struct CopySheet: View {
    let lib: Library
    let access: FolderAccess
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Copy the \(lib.visibleCount) photos shown").font(.title2.weight(.bold))
                Text(lib.filter.isActive
                     ? "These are copies: the photos on your card stay as they are. Each photo's sidecar, with its label, goes along."
                     : "That's every photo. To copy only your picks, tap Labeled or a color at the top first. These are copies: your card stays as it is.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button { copyToIPad() } label: {
                    row(Device.name == "iPhone" ? "iphone" : "ipad", "To this \(Device.name)", "Files ▸ On My \(Device.name) ▸ Winnow ▸ \(lib.folderTitle)")
                }
                Button { choosing = true } label: {
                    row("folder", "Choose a Folder…", "iCloud Drive, a drive, or anywhere in Files")
                }
                Spacer()
            }
            .padding(24)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                access.hold(url)
                start(to: url)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func copyToIPad() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = docs.appendingPathComponent(lib.folderTitle, isDirectory: true)
        start(to: folder)
    }

    private func start(to folder: URL) {
        lib.copyPhotos(ids: lib.visible, to: folder)
        dismiss()
    }
}
