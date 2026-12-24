import SwiftUI

/// One photo at a time, as big as the screen allows. Swipe left or right for the next photo, tap a color to label
/// it (Winnow then moves on by itself), pinch or double-tap to check focus, swipe down to go back to the grid.
/// With a keyboard: 1–8 label, X rejects, arrows move, F shows only labeled, Space or Esc goes back.
struct Viewer: View {
    @Bindable var lib: Library
    let signals: GridSignals
    let access: FolderAccess
    let outbox: Outbox
    let deleter: DeleteFlow
    let close: () -> Void

    @Environment(\.verticalSizeClass) private var heightClass
    @State private var copying = false
    /// The photo on screen and the two on each side of it, by path: a swipe always has the next one ready to show.
    @State private var pictures: [URL: CGImage] = [:]
    @State private var full: CGImage?
    /// The photo `load` last ran for.
    @State private var shown: URL?
    /// A key is moving on from this photo: the next one keeps the zoom and the spot, as on the Mac.
    @State private var comparing = false
    private enum Detail { case notAsked, loading, unavailable }
    /// The real pixels, needed once zoomed in on the quick picture.
    @State private var detail = Detail.notAsked
    @State private var unreadable: Set<URL> = []
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var swipe = Swipe()
    /// Goes back to false by itself, also when iOS cuts a swipe short and never says it ended.
    @GestureState private var touching = false
    @State private var viewSize: CGSize = .zero
    /// The color buttons stay up while zoomed and cover this much of the bottom.
    @State private var barHeight: CGFloat = 0
    @State private var pinching = false
    /// How far the finger had moved when a pinch let go: a drag carries on from there instead of jumping.
    @State private var dragSkip: CGSize?

    private var image: CGImage? { lib.currentPhoto.flatMap { pictures[$0.url] } }

    var body: some View {
        let _ = lib.revision
        let photo = lib.currentPhoto
        ZStack {
            Color.black.ignoresSafeArea()
            pages
            VStack(spacing: 0) {
                topBar(photo)
                Spacer()
                VStack(spacing: 0) {
                    // An iPhone on its side has no height to spare for it.
                    if heightClass != .compact, let id = lib.cursorID, !burst.isEmpty { BurstStrip(lib: lib, ids: burst, current: id) }
                    MarkBar(lib: lib, marks: photo?.markState, prepare: { comparing = false })
                }
                    .background { GeometryReader { bar in Color.clear.onChange(of: bar.size.height + bar.safeAreaInsets.bottom, initial: true) { _, h in barHeight = h } } }
            }
            .animation(nil, value: photo?.url)       // only the photos slide; the name and marks just change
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
        .background { KeyboardKeys(lib: lib, delete: canDelete ? { deleter.ask($0, in: lib) } : nil, toggle: close, zoom: { toggleZoom() }, moving: { comparing = true }) }
        .sheet(isPresented: $copying) {
            if let id = lib.cursorID { CopySheet(lib: lib, access: access, outbox: outbox, ids: [id]) }
        }
        .onChange(of: photo?.url, initial: true) { load(photo) }
        .statusBarHidden()
    }

    /// The shots taken with this one. Capture times arrive while the folder loads, so this follows `metaDone`.
    private var burst: [Int] { lib.currentBurst }

    // MARK: The picture

    private var pages: some View {
        GeometryReader { geo in
            PhotoPages(pages: nearby, swipe: swipe, width: geo.size.width, scale: scale, offset: offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(drag)
                .simultaneousGesture(magnify)
                .onTapGesture(count: 2) { spot in toggleZoom(at: spot) }
                .onChange(of: geo.size, initial: true) { _, size in
                    viewSize = size
                    offset = clamped(offset); baseOffset = offset
                }
                .onChange(of: touching) { _, on in
                    if !on, swipe.offset != .zero { withAnimation(Self.slide) { swipe.offset = .zero } }
                }
        }
        .ignoresSafeArea()
    }

    private static let slide = Animation.interactiveSpring(response: 0.3, dampingFraction: 0.95)

    /// Two on each side, so a second quick swipe never catches the photo that is still sliding away.
    private var nearby: [PhotoPages.Page] {
        guard let here = lib.cursorID.flatMap({ lib.position(of: $0) }) else { return [] }
        return (max(0, here - 2)...min(lib.visible.count - 1, here + 2)).compactMap { n in
            let id = lib.visible[n]
            guard lib.photos.indices.contains(id) else { return nil }
            let url = lib.photos[id].url
            return .init(url: url, step: n - here, image: (n == here ? full : nil) ?? pictures[url], unreadable: unreadable.contains(url))
        }
    }

    /// Never past the photo's own edges.
    private func clamped(_ wanted: CGSize) -> CGSize {
        guard let shown = full ?? image else { return .zero }
        let fitted = ZoomMath.fitted(CGSize(width: shown.width, height: shown.height), in: viewSize)
        return ZoomMath.clamped(wanted, scale: scale, fitted: fitted, view: viewSize, covered: barHeight)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($touching) { _, on, _ in on = true }
            .onChanged { value in
                if pinching { dragSkip = value.translation; return }
                if scale > 1.01 {
                    let skip = dragSkip ?? .zero
                    offset = clamped(CGSize(width: baseOffset.width + value.translation.width - skip.width,
                                            height: baseOffset.height + value.translation.height - skip.height))
                } else if dragSkip == nil {
                    var t = Transaction()
                    t.tracksVelocity = true                  // so the slide carries on at the finger's speed
                    withTransaction(t) { swipe.follow(value.translation, canMove: canMove) }
                }
            }
            .onEnded { value in
                let pinched = pinching || dragSkip != nil          // two fingers never turn the page
                dragSkip = nil
                let sideways = swipe.sideways
                swipe.sideways = nil
                if scale > 1.01 || pinched { baseOffset = offset; return }
                let t = value.translation, flick = value.predictedEndTranslation
                let step = sideways == true ? SwipeMath.step(moved: t.width, flick: flick.width, width: viewSize.width) : 0
                withAnimation(Self.slide) {
                    swipe.offset = .zero
                    if step != 0 { lib.moveCursor(by: step) }
                }
                if sideways == false, t.height > 140 || flick.height > 400 { close() }
            }
    }

    private func canMove(_ step: Int) -> Bool {
        guard let here = lib.cursorID.flatMap({ lib.position(of: $0) }) else { return false }
        return lib.visible.indices.contains(here + step)
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if !pinching { pinching = true; swipe.offset = .zero; swipe.sideways = nil; baseOffset = offset }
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
        // Going through a burst zoomed in, or from photo to photo with keys, stays on the same spot, to compare the
        // same eyes shot by shot.
        let compares = scale > 1.01 && (comparing || burst.contains { lib.photos[$0].url == shown })
        comparing = false
        if !compares { resetZoom() }
        shown = photo?.url
        full = nil
        detail = .notAsked
        guard let photo else { pictures = [:]; return }
        let near = [photo] + lib.neighborIDs(radius: 2).filter(lib.photos.indices.contains).map { lib.photos[$0] }
        let urls = Set(near.map(\.url))
        unreadable.formIntersection(urls)
        // The right photos at once, soft for a moment where only the small picture is ready.
        var ready = pictures.filter { urls.contains($0.key) }
        for p in near {
            if let sharp = ImagePipeline.shared.cachedPreview(p) { ready[p.url] = sharp }
            else if ready[p.url] == nil { ready[p.url] = ImagePipeline.shared.cachedThumbnail(p) }
        }
        pictures = ready
        if compares, image != nil { offset = clamped(offset); baseOffset = offset }        // it may have another shape
        // Swiping fast leaves photos behind: their decodes must not hold up the one on screen.
        ImagePipeline.shared.cancelPreviews(except: Set(near.map(\.url.path)))
        for p in near {
            ImagePipeline.shared.loadPreview(p, priority: p.url == photo.url ? Priority.current : Priority.neighbor) { img in
                DispatchQueue.main.async {
                    guard isNear(p.url) else { return }
                    if let img { pictures[p.url] = img; unreadable.remove(p.url) }
                    else if pictures[p.url] == nil { unreadable.insert(p.url) }
                }
            }
        }
        if scale > 1.3 { loadFull() }
    }

    /// Still on screen or one of its neighbors, now that its picture has arrived.
    private func isNear(_ url: URL) -> Bool {
        lib.currentPhoto?.url == url || lib.neighborIDs(radius: 2).contains { lib.photos.indices.contains($0) && lib.photos[$0].url == url }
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
            HStack(spacing: 2) {
                KeysButton { lib.showShortcuts = true }
                Button { if let photo { deleter.ask([photo], in: lib) } } label: {
                    Image(systemName: "trash").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                }
                .disabled(photo == nil || !canDelete)
                .accessibilityLabel("Delete this photo")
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
    }

    private var canDelete: Bool { lib.copyJob == nil && !outbox.busy && !deleter.busy }

    private var position: String {
        guard let c = lib.cursorID, let p = lib.position(of: c) else { return "" }
        return "\(p + 1) of \(lib.visibleCount)" + (lib.filter.isActive ? " shown" : "")
    }
}

/// How far a finger has pulled the photo. Its own object, so following the finger redraws only the photos.
@Observable
final class Swipe {
    var offset: CGSize = .zero
    /// Which way this drag goes, settled by its first movement; nil between drags.
    @ObservationIgnored var sideways: Bool?

    func follow(_ moved: CGSize, canMove: (Int) -> Bool) {
        let across = sideways ?? (abs(moved.width) >= abs(moved.height))
        sideways = across
        // Past the first or last photo it gives only a little, so the end can be felt.
        let free = canMove(moved.width < 0 ? 1 : -1)
        offset = across ? CGSize(width: free ? moved.width : moved.width * 0.25, height: 0)
                        : CGSize(width: 0, height: max(0, moved.height))
    }
}

/// The photo with its neighbors beside it, like a strip that slides. Each keeps its own picture as it moves.
private struct PhotoPages: View {
    struct Page: Identifiable {
        let url: URL
        /// 0 for the photo on screen, 1 for the next.
        let step: Int
        let image: CGImage?
        let unreadable: Bool
        var id: URL { url }
    }

    let pages: [Page]
    let swipe: Swipe
    let width: CGFloat
    let scale: CGFloat
    let offset: CGSize

    var body: some View {
        ZStack {
            ForEach(pages) { page in
                let here = page.step == 0
                picture(page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(here ? scale : 1)
                    .offset(x: CGFloat(page.step) * (width + 24) + swipe.offset.width + (here ? offset.width : 0),
                            y: here ? offset.height + swipe.offset.height : 0)
                    .accessibilityHidden(!here)
                    .transition(.identity)
            }
        }
    }

    @ViewBuilder private func picture(_ page: Page) -> some View {
        if let image = page.image {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else if page.unreadable {
            ContentUnavailableView("This photo can't be opened", systemImage: "exclamationmark.triangle",
                                   description: Text("The file may be damaged, or the card was removed."))
        } else {
            ProgressView()
        }
    }
}

/// A hardware keyboard's keys, as hidden buttons with shortcuts: these work without the photos holding keyboard
/// focus, which on iPad would also swallow the first touch. 1–8 label, 0 clears, X rejects, F and U filter.
/// On one photo, arrows go to the next or the one before, Z zooms, Space or Esc goes back to the grid.
/// K keeps this shot of a burst and rejects the rest (on the strip's button). Command-Delete asks to delete the photo, as on the Mac.
/// In the grid, arrows move the white frame in all four directions, and Space or Return opens that photo.
struct KeyboardKeys: View {
    let lib: Library
    var inGrid = false
    /// Asks, then deletes; nil while photos are being copied.
    var delete: (([Photo]) -> Void)?
    /// Between the grid and the one photo: opens it from the grid, goes back from the photo.
    let toggle: () -> Void
    var zoom: () -> Void = {}
    /// Runs before a key that may go to another photo.
    var moving: () -> Void = {}
    /// Set while photos are being selected: only Esc works then, and Shift is still noticed.
    var stopSelecting: (() -> Void)?
    /// Runs after an arrow key.
    var arrowed: () -> Void = {}

    var body: some View {
        ZStack {
            if let stopSelecting { key(.escape, stopSelecting) } else { keys }
            KeyCatcher(caught)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var caught: [String: () -> Void] {
        if let stopSelecting { return [UIKeyCommand.inputEscape: stopSelecting] }
        return [UIKeyCommand.inputRightArrow: { move(1) }, UIKeyCommand.inputLeftArrow: { move(-1) },
                UIKeyCommand.inputDownArrow: { row(1) }, UIKeyCommand.inputUpArrow: { row(-1) },
                " ": toggle, inGrid ? "\r" : UIKeyCommand.inputEscape: toggle]
    }

    private var keys: some View {
        Group {
            ForEach(ColorLabel.allCases) { label in
                key(KeyEquivalent(Character("\(label.rawValue)"))) { moving(); lib.setLabel(label) }
            }
            key(KeyEquivalent("0")) { lib.setLabel(nil, toggle: false) }
            ForEach(RejectKeys.all, id: \.self) { k in key(KeyEquivalent(k)) { moving(); lib.toggleReject() } }
            key(KeyEquivalent("f")) { lib.toggleLabeledOnly() }
            key(KeyEquivalent("u")) { lib.toggleUnlabeledOnly() }
            KeysListKey { lib.showShortcuts = true }
            key(.rightArrow) { move(1) }
            key(.leftArrow) { move(-1) }
            key(.downArrow) { row(1) }
            key(.upArrow) { row(-1) }
            key(.space, toggle)
            key(.delete, modifiers: .command) { delete?(lib.photosForDeletion) }
            if inGrid {
                key(.return, toggle)
            } else {
                key(.escape, toggle)
                key(KeyEquivalent("z"), zoom)
            }
        }
    }

    private func move(_ step: Int) {
        moving()
        lib.moveCursor(by: step)
        arrowed()
    }

    /// Up and down: a row in the grid, one photo when it is large.
    private func row(_ step: Int) {
        guard inGrid else { move(step); return }
        lib.moveRow(step)
        arrowed()
    }

    private func key(_ k: KeyEquivalent, modifiers: EventModifiers = [], _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(k, modifiers: modifiers)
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
