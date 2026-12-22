import SwiftUI

/// The open folder: filter chips on top, the photo grid, and a copy bar while a copy runs.
struct LibraryView: View {
    @Bindable var lib: Library
    let signals: GridSignals
    let access: FolderAccess
    let outbox: Outbox
    @Binding var viewing: Bool
    @AppStorage(ThumbSize.key) private var size = ThumbSize.medium
    @Environment(\.horizontalSizeClass) private var widthClass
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
                    PhotoGrid(lib: lib, signals: signals, size: $size, covered: viewing) { id in
                        lib.setSelection([id], cursor: id, scroll: false)
                        viewing = true
                    }
                }
                if let job = lib.copyJob {
                    CopyBar(progress: job.progress, stop: job.state == .running ? { job.cancel() } : nil,
                            text: job.state == .running ? "\(job.madeJPEGs ? "Making JPG" : "Copying") \(job.done) of \(job.total)…" : "Finishing…")
                } else if let status = outbox.status { CopyBar(progress: outbox.progress, stop: { outbox.stop() }, text: status) }
                else if narrow, lib.visibleCount > 0 { PhoneBar(size: $size, count: lib.visibleCount, busy: outbox.busy) { copying = true } }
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
                        Picker("Thumbnail Size", selection: $size) {
                            ForEach(ThumbSize.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.menu)
                        Toggle("Next Photo After Labeling", isOn: Binding(get: { advance }, set: { _ in
                            lib.toggleAdvance(); advance = Pref.advanceAfterLabel
                        }))
                        Toggle("Include Subfolders", isOn: Binding(get: { Pref.includeSubfolders }, set: { _ in lib.toggleSubfolders() }))
                    } label: { Label("Options", systemImage: "ellipsis.circle") }
                    if !narrow {
                        Button { copying = true } label: {
                            Label("Copy \(lib.visibleCount)", systemImage: "square.and.arrow.down.on.square")
                                .labelStyle(.titleAndIcon)
                        }
                        .disabled(lib.visibleCount == 0 || lib.copyJob != nil || outbox.busy)
                    }
                }
            }
            .sheet(isPresented: $copying) { CopySheet(lib: lib, access: access, outbox: outbox, ids: lib.visible) }
        }
    }

    /// An iPhone held upright: the buttons used most go to the bottom, where a thumb reaches.
    private var narrow: Bool { widthClass == .compact }
}

/// Thumbnail size and Copy, along the bottom of an iPhone.
struct PhoneBar: View {
    @Binding var size: ThumbSize
    let count: Int
    let busy: Bool
    let copy: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            step("minus", "Smaller thumbnails", to: size.smaller)
            Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
            step("plus", "Larger thumbnails", to: size.larger)
            Spacer()
            Button(action: copy) {
                Label("Copy \(count)…", systemImage: "square.and.arrow.down.on.square")
                    .font(.body.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).frame(minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.bar)
    }

    private func step(_ icon: String, _ name: String, to next: ThumbSize?) -> some View {
        Button { if let next { withAnimation(.snappy) { size = next } } } label: {
            Image(systemName: icon).font(.title3.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(next == nil)
        .accessibilityLabel(name)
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
    @Binding var size: ThumbSize
    /// The viewer is on top: it owns the preview queue, so cells ask for big pictures again once it closes.
    let covered: Bool
    let open: (Int) -> Void
    /// How far the current pinch had gone when it last changed the size.
    @State private var pinched: CGFloat = 1

    private static let margin: CGFloat = 12

    var body: some View {
        let _ = signals.reloads
        let _ = signals.selection
        let ids = lib.visible
        GeometryReader { geo in
            let count = size.columns(in: geo.size.width)
            let cell = (geo.size.width - Self.margin * 2 - ThumbSize.gap * CGFloat(count - 1)) / CGFloat(count)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ThumbSize.gap), count: count), spacing: ThumbSize.gap) {
                        ForEach(ids, id: \.self) { id in
                            ThumbCell(lib: lib, signals: signals, id: id, current: id == lib.cursorID, width: cell, covered: covered)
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
                    .padding(Self.margin)
                }
                .simultaneousGesture(pinch)
                .onChange(of: signals.scrollTarget) { _, target in
                    if let target { withAnimation { proxy.scrollTo(target.id, anchor: .center) } }
                }
                .onAppear { if let c = lib.cursorID { proxy.scrollTo(c, anchor: .center) } }
            }
        }
    }

    /// Spread two fingers for bigger pictures, close them for more at once. One long pinch can go several steps.
    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let change = value.magnification / pinched
                guard let next = change > 1.3 ? size.larger : change < 1 / 1.3 ? size.smaller : nil else { return }
                pinched = value.magnification
                withAnimation(.snappy) { size = next }
            }
            .onEnded { _ in pinched = 1 }
    }
}

struct ThumbCell: View {
    let lib: Library
    let signals: GridSignals
    let id: Int
    let current: Bool
    let width: CGFloat
    let covered: Bool
    @State private var image: CGImage?
    @State private var source: URL?
    @State private var onScreen = false
    @Environment(\.displayScale) private var displayScale

    /// Wider than the small cached picture has pixels for, by enough to look soft.
    private var needsMore: Bool { !covered && width * displayScale > CGFloat(ImagePipeline.thumbPixels) * 1.4 }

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
                    Image(systemName: "xmark.circle.fill").font(width > 100 ? .title2 : .body).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red).padding(width > 100 ? 6 : 3)
                }
            }
            .opacity(photo?.rejected == true ? 0.45 : 1)
            caption(photo)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(current ? Color.white : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([photo?.name, photo?.label?.name, photo?.rejected == true ? "Rejected" : nil].compactMap { $0 }.joined(separator: ", "))
        .onAppear { onScreen = true }
        // Let go of pictures that have scrolled away: a card holds thousands, a phone's memory does not.
        .onDisappear { onScreen = false; image = nil }
        .task(id: Wanted(url: photo?.url, more: needsMore)) { await load(photo) }
    }

    /// The name and stars, or only the label's color once the picture is too small to read a name under.
    @ViewBuilder private func caption(_ photo: Photo?) -> some View {
        let color = photo?.label?.color ?? Color.white.opacity(0.07)
        if width > 100 {
            HStack(spacing: 4) {
                Text(photo?.name ?? "").font(.caption2.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let r = photo?.rating, r > 0 { Text(String(repeating: "★", count: r)).font(.caption2) }
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .foregroundStyle(photo?.label?.textSwiftUIColor ?? Color.secondary)
            .background(color)
        } else {
            color.frame(height: 9)
        }
    }

    private struct Wanted: Equatable { let url: URL?; let more: Bool }

    private func load(_ photo: Photo?) async {
        guard let photo else { return }
        if source != photo.url { image = nil; source = photo.url }
        let small = ImagePipeline.thumbPixels
        if image == nil {
            ImagePipeline.shared.loadThumbnail(photo, priority: Priority.visible) { img in
                DispatchQueue.main.async { if onScreen, source == photo.url, image == nil { image = img } }
            }
        }
        // Bigger pictures wait until scrolling settles on them, so a flick never queues decodes nobody will see:
        // leaving the screen cancels this task during the wait.
        guard needsMore, (image?.width ?? 0) <= small, (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
        ImagePipeline.shared.loadPreview(photo, priority: Priority.visible) { img in
            DispatchQueue.main.async { if onScreen, source == photo.url, let img { image = img } }
        }
    }
}

struct CopyBar: View {
    let progress: Double
    let stop: (() -> Void)?
    let text: String
    var body: some View {
        HStack(spacing: 14) {
            ProgressView(value: progress).frame(maxWidth: 260)
            Text(text)
                .font(.callout).monospacedDigit().lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            if let stop { Button("Stop", role: .destructive, action: stop) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(.bar)
    }
}
