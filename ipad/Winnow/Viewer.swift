import SwiftUI

/// One photo at a time, as big as the screen allows. Swipe left or right for the next photo, tap a color to label
/// it (Winnow then moves on by itself), pinch or double-tap to check focus, swipe down to go back to the grid.
/// With a keyboard: 1–8 label, X rejects, arrows move, F shows only labeled, Space or Esc goes back.
struct Viewer: View {
    @Bindable var lib: Library
    let signals: GridSignals
    let access: FolderAccess
    let outbox: Outbox
    let close: () -> Void

    @Environment(\.verticalSizeClass) private var heightClass
    @State private var copying = false
    @State private var image: CGImage?
    @State private var full: CGImage?
    private enum Detail { case notAsked, loading, unavailable }
    /// The real pixels, needed once zoomed in on the quick picture.
    @State private var detail = Detail.notAsked
    @State private var unreadable = false
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var swipe: CGSize = .zero
    @State private var viewSize: CGSize = .zero
    /// The color buttons stay up while zoomed and cover this much of the bottom.
    @State private var barHeight: CGFloat = 0
    @State private var pinching = false
    /// How far the finger had moved when a pinch let go: a drag carries on from there instead of jumping.
    @State private var dragSkip: CGSize?

    var body: some View {
        let _ = lib.revision
        let photo = lib.currentPhoto
        ZStack {
            Color.black.ignoresSafeArea()
            picture
            VStack(spacing: 0) {
                topBar(photo)
                Spacer()
                MarkBar(lib: lib, marks: photo?.markState)
                    .background { GeometryReader { bar in Color.clear.onChange(of: bar.size.height + bar.safeAreaInsets.bottom, initial: true) { _, h in barHeight = h } } }
            }
        }
        .overlay(alignment: .top) {
            if detail != .notAsked, scale > 1.01 {
                HStack(spacing: 8) {
                    if detail == .loading { ProgressView().controlSize(.small) }
                    Text(detail == .loading ? "Loading full detail…" : "Full detail isn't available for this photo").font(.callout.weight(.medium))
                }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.thickMaterial, in: Capsule())
                    .padding(.top, 12)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.15), value: detail)
        .background { KeyboardKeys(lib: lib, close: close, zoom: { toggleZoom() }) }
        .sheet(isPresented: $copying) {
            if let id = lib.cursorID { CopySheet(lib: lib, access: access, outbox: outbox, ids: [id]) }
        }
        .task(id: photo?.url) { load(photo) }
        .statusBarHidden()
    }

    // MARK: The picture

    private var picture: some View {
        GeometryReader { geo in
            ZStack {
                if let shown = full ?? image {
                    Image(decorative: shown, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(x: offset.width + swipe.width, y: offset.height + max(0, swipe.height))
                } else if unreadable {
                    ContentUnavailableView("This photo can't be opened", systemImage: "exclamationmark.triangle",
                                           description: Text("The file may be damaged, or the card was removed."))
                } else {
                    ProgressView()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(drag)
            .simultaneousGesture(magnify)
            .onTapGesture(count: 2) { spot in toggleZoom(at: spot) }
            .onChange(of: geo.size, initial: true) { _, size in
                viewSize = size
                offset = clamped(offset); baseOffset = offset
            }
        }
        .ignoresSafeArea()
    }

    /// Never past the photo's own edges.
    private func clamped(_ wanted: CGSize) -> CGSize {
        guard let shown = full ?? image else { return .zero }
        let fitted = ZoomMath.fitted(CGSize(width: shown.width, height: shown.height), in: viewSize)
        return ZoomMath.clamped(wanted, scale: scale, fitted: fitted, view: viewSize, covered: barHeight)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if pinching { dragSkip = value.translation; return }
                if scale > 1.01 {
                    let skip = dragSkip ?? .zero
                    offset = clamped(CGSize(width: baseOffset.width + value.translation.width - skip.width,
                                            height: baseOffset.height + value.translation.height - skip.height))
                } else if dragSkip == nil {
                    swipe = value.translation
                }
            }
            .onEnded { value in
                let pinched = pinching || dragSkip != nil          // two fingers never turn the page
                dragSkip = nil
                if scale > 1.01 || pinched { baseOffset = offset; return }
                let t = value.translation, flick = value.predictedEndTranslation
                withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) { swipe = .zero }
                if t.height > 140 || flick.height > 400, abs(t.height) > abs(t.width) { close(); return }
                if t.width < -70 || flick.width < -300 { lib.moveCursor(by: 1) }
                else if t.width > 70 || flick.width > 300 { lib.moveCursor(by: -1) }
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if !pinching { pinching = true; swipe = .zero; baseOffset = offset }
                scale = min(max(baseScale * value.magnification, 1), 8)
                offset = clamped(ZoomMath.offset(zoomingAt: value.startLocation, from: baseScale, baseOffset, to: scale, view: viewSize))
                if scale > 1.3 { loadFull() }
            }
            .onEnded { _ in
                pinching = false
                baseScale = scale; baseOffset = offset
                if scale <= 1.01 { resetZoom() }
            }
    }

    /// Zooms in on `spot` (the middle when a key asked), so an eye that was double-tapped stays under the finger.
    private func toggleZoom(at spot: CGPoint? = nil) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            if scale > 1.01 { resetZoom(); return }
            let middle = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
            scale = 3; baseScale = 3
            offset = clamped(ZoomMath.offset(zoomingAt: spot ?? middle, from: 1, .zero, to: 3, view: viewSize))
            baseOffset = offset
            loadFull()
        }
    }

    private func resetZoom() {
        scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero
    }

    private func load(_ photo: Photo?) {
        resetZoom()
        full = nil
        detail = .notAsked
        unreadable = false
        guard let photo else { image = nil; return }
        // The right photo at once, soft for a moment if only its small picture is ready. With neither, the old picture
        // stays until the new one arrives, so swiping never flashes black.
        let ready = ImagePipeline.shared.cachedPreview(photo) ?? ImagePipeline.shared.cachedThumbnail(photo)
        if let ready { image = ready }
        ImagePipeline.shared.loadPreview(photo, priority: Priority.current) { img in
            DispatchQueue.main.async {
                guard lib.currentPhoto?.url == photo.url else { return }
                if let img { image = img }
                // Never leave the last photo up under this one's name: it would get this one's label.
                else if ready == nil { image = nil; unreadable = true }
            }
        }
        let near = lib.neighborIDs(radius: 2).filter(lib.photos.indices.contains)
        // Swiping fast leaves photos behind: their decodes must not hold up the one on screen.
        ImagePipeline.shared.cancelPreviews(except: Set(near.map { lib.photos[$0].url.path } + [photo.url.path]))
        for id in near {
            ImagePipeline.shared.loadPreview(lib.photos[id], priority: Priority.neighbor) { _ in }
        }
    }

    private func loadFull() {
        guard full == nil, detail == .notAsked, let photo = lib.currentPhoto else { return }
        detail = .loading
        ImagePipeline.shared.loadFull(photo) { img in
            DispatchQueue.main.async { if lib.currentPhoto?.url == photo.url { full = img; detail = img == nil ? .unavailable : .notAsked } }
        }
    }

    // MARK: Bars

    /// Undoing marks made on several photos selects them all. Here the next color is for the one on screen only.
    private func undo() {
        let here = lib.cursorID
        lib.undo()
        // Stay on this photo when it is one of those just undone; otherwise go to the one that was.
        let stay = here.map { lib.selection.contains($0) } ?? false
        if let c = stay ? here : lib.cursorID { lib.setSelection([c], cursor: c) }
    }

    private func topBar(_ photo: Photo?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            buttons(photo)
            // Its line stays when a photo has no details, so the bar never jumps while swiping.
            if heightClass != .compact {
                Text(exposure.isEmpty ? " " : exposure).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8).padding(.leading, 58)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(.ultraThinMaterial.opacity(0.9))
        .opacity(scale > 1.01 ? 0 : 1)
    }

    /// "1/250 s · ƒ/2.8 · ISO 400 · 50 mm"
    private var exposure: String { lib.currentExif?.summary ?? "" }

    private func buttons(_ photo: Photo?) -> some View {
        HStack(spacing: 14) {
            Button { close() } label: {
                Image(systemName: "square.grid.2x2").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(photo?.name ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                Text(heightClass == .compact && !exposure.isEmpty ? "\(position)  ·  \(exposure)" : position)
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer()
            Button { copying = true } label: {
                Image(systemName: "square.and.arrow.up").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            .disabled(photo == nil || lib.copyJob != nil || outbox.busy)
            .accessibilityLabel("Copy or share this photo")
            Button { undo() } label: {
                Image(systemName: "arrow.uturn.backward").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            .disabled(!lib.canUndo)
            .keyboardShortcut("z", modifiers: .command)
        }
    }

    private var position: String {
        guard let c = lib.cursorID, let p = lib.position(of: c) else { return "" }
        return "\(p + 1) of \(lib.visibleCount)" + (lib.filter.isActive ? " shown" : "")
    }
}

/// A hardware keyboard's keys, as hidden buttons with shortcuts: these work without the viewer holding keyboard
/// focus, which on iPad would also swallow the first touch. 1–8 label, 0 clears, X rejects, arrows move,
/// F and U filter, Z zooms, Space or Esc goes back to the grid.
struct KeyboardKeys: View {
    let lib: Library
    let close: () -> Void
    let zoom: () -> Void

    var body: some View {
        ZStack {
            ForEach(ColorLabel.allCases) { label in
                key(KeyEquivalent(Character("\(label.rawValue)"))) { lib.setLabel(label) }
            }
            key(KeyEquivalent("0")) { lib.setLabel(nil, toggle: false) }
            key(KeyEquivalent("x")) { lib.toggleReject() }
            key(KeyEquivalent("f")) { lib.toggleLabeledOnly() }
            key(KeyEquivalent("u")) { lib.toggleUnlabeledOnly() }
            key(KeyEquivalent("z")) { zoom() }
            key(.rightArrow) { lib.moveCursor(by: 1) }
            key(.downArrow) { lib.moveCursor(by: 1) }
            key(.leftArrow) { lib.moveCursor(by: -1) }
            key(.upArrow) { lib.moveCursor(by: -1) }
            key(.space) { close() }
            key(.escape) { close() }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func key(_ k: KeyEquivalent, _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(k, modifiers: [])
    }
}

/// The eight colors as big buttons with their number key, then reject and stars. Tapping the photo's own color
/// again clears it, like pressing the same number twice on the Mac.
struct MarkBar: View {
    let apply: (Mark) -> Void
    /// The marks to show as on: the photo's, or what several photos have in common.
    let marks: MarkState?
    /// Runs before each mark, to say which photos it is for.
    var prepare: () -> Void = {}

    init(marks: MarkState?, apply: @escaping (Mark) -> Void) {
        self.marks = marks
        self.apply = apply
    }

    init(lib: Library, marks: MarkState?, prepare: @escaping () -> Void = {}) {
        self.init(marks: marks) { mark in
            switch mark {
            case .label(let color): lib.setLabel(color)
            case .stars(let n): lib.setRating(n)
            case .reject: lib.toggleReject()
            }
        }
        self.prepare = prepare
    }

    /// A light tap under the finger for each mark, so eyes can stay on the photo.
    @State private var taps = 0
    /// An iPhone on its side has no height to spare, so everything goes in one row.
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        Group {
            if heightClass == .compact {
                HStack(spacing: 18) { colors(38); reject.labelStyle(.iconOnly); stars(30) }
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 12) {
                    colors(48)
                    HStack(spacing: 22) { reject; stars(36) }
                }
                .padding(.top, 14).padding(.bottom, 18)
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial.opacity(0.9))
    }

    private func mark(_ mark: Mark) { prepare(); apply(mark); taps += 1 }

    /// Up to `size` points each, shrinking together so all eight always fit across the screen.
    private func colors(_ size: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(ColorLabel.allCases) { label in
                let on = marks?.label == label.rawValue
                Button { mark(.label(label)) } label: {
                    ZStack {
                        Circle().fill(label.color)
                        Text("\(label.rawValue)").font(.callout.weight(.bold))
                            .foregroundStyle(label.textSwiftUIColor.opacity(on ? 1 : 0.7))
                    }
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: on ? 3 : 0).padding(-4))
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: size)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(label.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var reject: some View {
        Button { mark(.reject) } label: {
            Label(marks?.rejected == true ? "Rejected" : "Reject", systemImage: "xmark.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(marks?.rejected == true ? Color.red : Color.secondary)
                .frame(minHeight: 36).contentShape(Rectangle())
        }
    }

    private func stars(_ size: CGFloat) -> some View {
        HStack(spacing: 4) {
            ForEach(1...5, id: \.self) { n in
                Button { mark(.stars(n)) } label: {
                    Image(systemName: (marks?.rating ?? 0) >= n ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle((marks?.rating ?? 0) >= n ? Color.yellow : Color.secondary)
                        .frame(width: size, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("\(n) star\(n == 1 ? "" : "s")")
            }
        }
    }
}
