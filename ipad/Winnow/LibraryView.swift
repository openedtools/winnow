import SwiftUI

/// The open folder: filter chips on top, the photo grid, and a copy bar while a copy runs.
struct LibraryView: View {
    @Bindable var lib: Library
    let signals: GridSignals
    let access: FolderAccess
    let outbox: Outbox
    let deleter: DeleteFlow
    @Binding var viewing: Bool
    @Binding var selecting: Bool
    @AppStorage(ThumbSize.key) private var size = ThumbSize.medium
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var copying = false
    @State private var clearing: ClearMarks?
    /// Photos picked to label or copy together; nil when not selecting.
    @State private var picks: Picks?
    /// The white frame is where the person put it, with the arrow keys or by opening a photo. It sits on the first photo
    /// by itself, and a Shift-click must not select from a place nobody chose.
    @State private var framePlaced = false
    /// Marks made over Wi-Fi for photos in this folder, until they are added or turned down.
    @State private var wifiMarks: [URL: MarkState] = [:]
    private let tips = TipGuide.shared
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
                    PhotoGrid(lib: lib, signals: signals, size: $size, picks: $picks, framePlaced: $framePlaced, covered: viewing, delete: canDelete ? { deleter.ask($0, in: lib) } : nil) { id in
                        lib.setSelection([id], cursor: id, scroll: false)
                        viewing = true
                        framePlaced = true
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {        // below the last row, never over it
                        if picks == nil, !wifiMarks.isEmpty {
                            WiFiMarksCard(marks: Array(wifiMarks.values)) {
                                lib.addMarks(wifiMarks); wifiMarks = [:]
                            } notNow: { wifiMarks = [:] }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else if picks == nil, let tip = TipRules.visible(tips.step, hasPhotos: lib.hasPhotos, labeledCount: lib.labeledCount) {
                            TouchTipCard(tip: tip).transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: tips.step)
                    .animation(.easeOut(duration: 0.2), value: wifiMarks.isEmpty)
                }
                if let job = lib.copyJob {
                    CopyBar(progress: job.progress, stop: job.state == .running ? { job.cancel() } : nil,
                            text: job.state == .running ? "\(job.madeJPEGs ? "Making JPG" : "Copying") \(job.done) of \(job.total)…" : "Finishing…")
                } else if let status = outbox.status { CopyBar(progress: outbox.progress, stop: { outbox.stop() }, text: status) }
                else if picks != nil { pickBar }
                else if lib.filter.onlyRejected, lib.rejectedCount > 0 { rejectBar }
                else if narrow, lib.visibleCount > 0 {
                    PhoneBar(size: $size, count: lib.visibleCount, busy: outbox.busy, select: { picks = Picks() }) { copying = true }
                }
            }
            .navigationTitle(lib.folderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if picks != nil { Button("Done") { picks = nil }.fontWeight(.semibold) }
                    else { Button { lib.closeFolder() } label: { Label("Close", systemImage: "chevron.backward") } }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(picks.map { $0.ids.isEmpty ? "Tap photos to select" : "\($0.ids.count) selected" } ?? lib.folderTitle).font(.headline)
                        Text("\(lib.totalCount) photos" + (lib.labeledCount > 0 ? " · \(lib.labeledCount) labeled" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { lib.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!lib.canUndo)
                        .keyboardShortcut("z", modifiers: .command)
                    if let picked = picks {
                        let all = picked.ids.count == lib.visibleCount
                        Button(all ? "None" : "All") { picks?.set(all ? [] : lib.visible) }
                            .accessibilityLabel(all ? "Select none" : "Select all")
                    } else {
                    if !narrow {
                        Button("Select") { picks = Picks() }.disabled(lib.visibleCount == 0)
                    }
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
                        Button("Show Tips Again") { tips.handle(.showAgain) }
                        Button("Keyboard Shortcuts") { lib.showShortcuts = true }
                        Menu("Clear Marks") { ForEach(ClearMarks.allCases) { what in Button(what.title) { clearing = what } } }
                            .disabled(!lib.hasPhotos)
                        if lib.rejectedCount > 0 {
                            Divider()
                            Button("Delete \(lib.rejectedCount) Rejected…", systemImage: "trash", role: .destructive) { deleter.askRejected(in: lib) }
                                .disabled(!canDelete)
                        }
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
            }
            .sheet(isPresented: $copying) { CopySheet(lib: lib, access: access, outbox: outbox, ids: pickedIDs ?? lib.visible) }
            .clearMarksAlert($clearing, count: { $0.count(in: lib.markTally) }) { lib.clearMarks($0) }
            .task(id: lib.isScanning) { await findWiFiMarks() }
            // A filter can hide picked photos, and re-reading the folder renumbers them all.
            .onChange(of: signals.reloads) { picks?.keep(lib.visible) }
            .onChange(of: lib.isScanning) { picks = nil; framePlaced = false }
            .onChange(of: deleter.busy) {
                picks = nil                                       // deleting renumbers the photos
                if !viewing { framePlaced = false }
            }
            .onChange(of: lib.sort) { framePlaced = false }
            .onChange(of: picks == nil) { _, none in selecting = !none }
            .onChange(of: lib.labeledCount) { old, new in if new > old { tips.handle(.labeled(total: new)) } }
            .onChange(of: lib.filter) { _, f in
                framePlaced = false
                if f.onlyLabeled || !f.colors.isEmpty { tips.handle(.showedLabeledOnly) } }
        }
    }

    /// Downloaded photos already carry their marks, so this is for the card itself (or a copy of it).
    private func findWiFiMarks() async {
        wifiMarks = [:]
        guard !lib.isScanning, lib.hasPhotos, let folder = lib.folderURL, !CameraDownloads.contains(folder) else { return }
        let photos = lib.photos
        let found = await Task.detached(priority: .utility) { CameraMarks().found(on: photos) }.value
        if !Task.isCancelled, lib.folderURL == folder { wifiMarks = found }
    }

    /// The picked photos in the order on screen.
    private var pickedIDs: [Int]? { picks.map { p in lib.visible.filter(p.ids.contains) } }

    /// Colors, reject and stars for every picked photo at once, and Copy.
    private var pickBar: some View {
        let _ = lib.revision
        let ids = pickedIDs ?? []
        return VStack(spacing: 0) {
            MarkBar(lib: lib, marks: .shared(by: ids.map { lib.photos[$0].markState })) {
                lib.setSelection(Set(ids), cursor: ids.first, scroll: false)
                framePlaced = false
            }
            .disabled(ids.isEmpty)
            .opacity(ids.isEmpty ? 0.4 : 1)
            HStack(spacing: 10) {
                Button(role: .destructive) { deleter.ask(ids.map { lib.photos[$0] }, in: lib) } label: {
                    Label("Delete…", systemImage: "trash").font(.body.weight(.semibold)).frame(minHeight: 32)
                }
                .buttonStyle(.bordered)
                .disabled(ids.isEmpty || !canDelete)
                Button { copying = true } label: {
                    Label(ids.isEmpty ? "Copy or Share…" : "Copy or Share \(ids.count)…", systemImage: "square.and.arrow.down.on.square")
                        .font(.body.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: 420, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .disabled(ids.isEmpty || outbox.busy)
            }
            .padding(.horizontal, 14).padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial.opacity(0.9))
        }
    }

    /// With only the rejects showing, deleting them is the next step.
    private var rejectBar: some View {
        VStack(spacing: 6) {
            Button(role: .destructive) { deleter.askRejected(in: lib) } label: {
                Label(lib.rejectedCount == 1 ? "Delete 1 Rejected…" : "Delete All \(lib.rejectedCount) Rejected…", systemImage: "trash").fontWeight(.semibold).monospacedDigit()
                    .frame(maxWidth: 560)
            }
            .buttonStyle(.bordered).controlSize(.large).disabled(!canDelete)
            Text("Winnow asks first. A color or stars takes a photo out of here.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    /// Never while photos are being copied: a copy must not lose its originals halfway.
    private var canDelete: Bool { lib.copyJob == nil && !outbox.busy && !deleter.busy }

    /// An iPhone held upright: the buttons used most go to the bottom, where a thumb reaches.
    private var narrow: Bool { widthClass == .compact }
}

/// Thumbnail size and Copy, along the bottom of an iPhone.
struct PhoneBar: View {
    @Binding var size: ThumbSize
    let count: Int
    let busy: Bool
    let select: () -> Void
    let copy: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            step("minus", "Smaller thumbnails", to: size.smaller)
            Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
            step("plus", "Larger thumbnails", to: size.larger)
            Spacer()
            Button("Select", action: select).frame(minWidth: 44, minHeight: 44).padding(.trailing, 6)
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

/// All · Labeled · Unlabeled · Bursts to decide, then one chip per color that is in use.
struct FilterChips: View {
    @Bindable var lib: Library

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All \(lib.totalCount)", on: !lib.filter.isActive) { lib.clearFilters() }
                chip("Labeled \(lib.labeledCount)", on: lib.filter.onlyLabeled) { lib.toggleLabeledOnly() }
                chip("Unlabeled \(lib.unlabeledCount)", on: lib.filter.onlyUnlabeled) { lib.toggleUnlabeledOnly() }
                if lib.openBurstCount > 0 || lib.filter.openBursts {
                    chip("Bursts \(lib.openBurstCount)", on: lib.filter.openBursts) { lib.toggleOpenBursts() }
                }
                if lib.rejectedCount > 0 || lib.filter.onlyRejected {
                    chip("Rejected \(lib.rejectedCount)", on: lib.filter.onlyRejected) { lib.toggleRejectedOnly() }
                }
                Menu {
                    Picker("Stars", selection: Binding(get: { lib.filter.minRating }, set: { stars($0) })) {
                        Text("Any").tag(0)
                        ForEach(Array((1...5).reversed()), id: \.self) { n in
                            Text(String(repeating: "★", count: n) + (n < 5 ? " and up" : "")).tag(n)
                        }
                    }
                } label: {
                    chipFace(lib.filter.minRating == 0 ? "Stars" : lib.filter.minRating == 5 ? "5★" : "\(lib.filter.minRating)★ and up", on: lib.filter.minRating > 0)
                }
                .accessibilityLabel("Filter by stars")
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
                if lib.rejectedCount > 0, !lib.filter.onlyRejected {
                    chip("Hide Rejected", on: lib.filter.hideRejected) { lib.toggleHideRejected() }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipFace(title, on: on) }.buttonStyle(.plain)
    }

    private func chipFace(_ title: String, on: Bool) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(on ? Color.accentColor : Color.white.opacity(0.06), in: Capsule())
            .foregroundStyle(on ? Color.white : Color.primary)
    }

    private func stars(_ n: Int) {
        var f = lib.filter
        f.minRating = n
        lib.setFilter(f)
    }
}

struct PhotoGrid: View {
    let lib: Library
    let signals: GridSignals
    @Binding var size: ThumbSize
    @Binding var picks: Picks?
    @Binding var framePlaced: Bool
    /// The viewer is on top: it owns the preview queue, so cells ask for big pictures again once it closes.
    let covered: Bool
    /// Asks, then deletes; nil while photos are being copied.
    let delete: (([Photo]) -> Void)?
    let open: (Int) -> Void
    /// How far the current pinch had gone when it last changed the size.
    @State private var pinched: CGFloat = 1

    private static let margin: CGFloat = 12

    var body: some View {
        let _ = signals.reloads
        // Under the open photo the grid stays still: redrawing and scrolling it on every swipe made the swipe stutter.
        let _ = covered ? 0 : signals.selection
        let ids = lib.visible
        GeometryReader { geo in
            let count = size.columns(in: geo.size.width)
            let cell = (geo.size.width - Self.margin * 2 - ThumbSize.gap * CGFloat(count - 1)) / CGFloat(count)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ThumbSize.gap), count: count), spacing: ThumbSize.gap) {
                        ForEach(ids, id: \.self) { id in
                            ThumbCell(lib: lib, signals: signals, id: id, current: !covered && picks == nil && id == lib.cursorID, picked: picks.map { $0.ids.contains(id) },
                                      width: cell, covered: covered)
                                .id(id)
                                .onTapGesture { tapped(id) }
                                .accessibilityAddTraits(.isButton)
                                .contextMenu {
                                    if picks != nil {
                                        Button("Select to Here", systemImage: "arrow.left.and.right") { picks?.extend(to: id, in: lib.visible) }
                                    } else {
                                        Button("Select", systemImage: "checkmark.circle") { picks = Picks(id) }
                                        ForEach(ColorLabel.allCases) { label in
                                            Button { lib.setSelection([id], cursor: id, scroll: false); lib.setLabel(label) } label: {
                                                Label(label.name, systemImage: "circle.fill")
                                            }
                                        }
                                        Button("Reject", systemImage: "xmark") { lib.setSelection([id], cursor: id, scroll: false); lib.toggleReject() }
                                        Divider()
                                        Button("Delete…", systemImage: "trash", role: .destructive) { if lib.photos.indices.contains(id) { delete?([lib.photos[id]]) } }
                                            .disabled(delete == nil)
                                    }
                                }
                        }
                    }
                    .padding(Self.margin)
                }
                .simultaneousGesture(pinch)
                .onChange(of: signals.scrollTarget) { _, target in
                    if let target, !covered { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target.id) } }
                }
                .onChange(of: covered) { _, covered in
                    if !covered, let c = lib.cursorID { proxy.scrollTo(c) }      // back where the culling got to
                }
                .onAppear { if let c = lib.cursorID { proxy.scrollTo(c, anchor: .center) } }
                .onChange(of: count, initial: true) { lib.columns = count }        // what up and down arrows move by
                .background { if !covered { ShiftClicks() } }
                .background {
                    if !covered {
                        KeyboardKeys(lib: lib, inGrid: true, delete: delete, toggle: { if let c = lib.cursorID { open(c) } },
                                     stopSelecting: picks == nil ? nil : { picks = nil }, arrowed: { framePlaced = true })
                    }
                }
            }
        }
    }

    private func tapped(_ id: Int) {
        let shift = ShiftClicks.take()
        if picks == nil { if shift { picks = Picks(from: framePlaced ? lib.cursorID : nil, to: id, in: lib.visible) } else { open(id) } }
        else if shift { picks?.extend(to: id, in: lib.visible) } else { picks?.toggle(id) }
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
    /// nil when not selecting.
    let picked: Bool?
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
            .overlay(alignment: .topLeading) {
                if let picked {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle").font(width > 100 ? .title2 : .body)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, picked ? Color.accentColor : .clear)
                        .shadow(radius: 2).padding(width > 100 ? 6 : 3)
                }
            }
            caption(photo)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(picked == true ? Color.accentColor : current ? Color.white : .clear, lineWidth: picked == true ? 3 : 2))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([photo?.name, photo?.label?.name, photo?.rejected == true ? "Rejected" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(picked == true ? .isSelected : [])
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
                if let r = photo?.rating, r > 0 {
                    // Five stars don't fit beside the name on a small picture: "5★" there.
                    Text(width < 170 ? "\(r)★" : String(repeating: "★", count: r)).font(.caption2).lineLimit(1).fixedSize()
                }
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
