import SwiftUI

/// One photo at a time, as big as the screen allows. Swipe left or right for the next photo, tap a color to label
/// it (Winnow then moves on by itself), pinch or double-tap to check focus, swipe down to go back to the grid.
/// With a keyboard: 1–8 label, X rejects, arrows move, F shows only labeled, Space or Esc goes back.
struct Viewer: View {
    @Bindable var lib: Library
    let signals: GridSignals
    let close: () -> Void

    @State private var image: CGImage?
    @State private var full: CGImage?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var swipe: CGSize = .zero

    var body: some View {
        let _ = lib.revision
        let photo = lib.currentPhoto
        ZStack {
            Color.black.ignoresSafeArea()
            picture
            VStack(spacing: 0) {
                topBar(photo)
                Spacer()
                MarkBar(lib: lib, photo: photo)
            }
        }
        .background { KeyboardKeys(lib: lib, close: close, zoom: toggleZoom) }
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
                } else {
                    ProgressView()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(drag(geo.size))
            .simultaneousGesture(magnify)
            .onTapGesture(count: 2) { toggleZoom() }
        }
        .ignoresSafeArea()
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if scale > 1.01 {
                    offset = CGSize(width: baseOffset.width + value.translation.width,
                                    height: baseOffset.height + value.translation.height)
                } else {
                    swipe = value.translation
                }
            }
            .onEnded { value in
                if scale > 1.01 { baseOffset = offset; return }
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
                scale = min(max(baseScale * value.magnification, 1), 8)
                if scale > 1.3 { loadFull() }
            }
            .onEnded { _ in
                baseScale = scale
                if scale <= 1.01 { resetZoom() }
            }
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            if scale > 1.01 { resetZoom() } else { scale = 3; baseScale = 3; loadFull() }
        }
    }

    private func resetZoom() {
        scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero
    }

    private func load(_ photo: Photo?) {
        resetZoom()
        full = nil
        guard let photo else { image = nil; return }
        // Keep the old picture until the new one arrives, so swiping never flashes black.
        ImagePipeline.shared.loadPreview(photo, priority: Priority.current) { img in
            DispatchQueue.main.async { if lib.currentPhoto?.url == photo.url { image = img } }
        }
        for id in lib.neighborIDs(radius: 2) where lib.photos.indices.contains(id) {
            ImagePipeline.shared.loadPreview(lib.photos[id], priority: Priority.neighbor) { _ in }
        }
    }

    private func loadFull() {
        guard full == nil, let photo = lib.currentPhoto else { return }
        ImagePipeline.shared.loadFull(photo) { img in
            DispatchQueue.main.async { if lib.currentPhoto?.url == photo.url { full = img } }
        }
    }

    // MARK: Bars

    private func topBar(_ photo: Photo?) -> some View {
        HStack(spacing: 14) {
            Button { close() } label: {
                Image(systemName: "square.grid.2x2").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(photo?.name ?? "").font(.headline)
                Text(position).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button { lib.undo() } label: {
                Image(systemName: "arrow.uturn.backward").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            .disabled(!lib.canUndo)
            .keyboardShortcut("z", modifiers: .command)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(.ultraThinMaterial.opacity(0.9))
        .opacity(scale > 1.01 ? 0 : 1)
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
    let lib: Library
    let photo: Photo?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ForEach(ColorLabel.allCases) { label in
                    let on = photo?.label == label
                    Button { lib.setLabel(label) } label: {
                        ZStack {
                            Circle().fill(label.color)
                            Text("\(label.rawValue)").font(.callout.weight(.bold))
                                .foregroundStyle(label.textSwiftUIColor.opacity(on ? 1 : 0.7))
                        }
                        .frame(width: 48, height: 48)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: on ? 3 : 0).padding(-5))
                        .scaleEffect(on ? 1.08 : 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label.name)
                }
            }
            HStack(spacing: 22) {
                Button { lib.toggleReject() } label: {
                    Label(photo?.rejected == true ? "Rejected" : "Reject", systemImage: "xmark.circle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(photo?.rejected == true ? Color.red : Color.secondary)
                }
                HStack(spacing: 4) {
                    ForEach(1...5, id: \.self) { n in
                        Button { lib.setRating(n) } label: {
                            Image(systemName: (photo?.rating ?? 0) >= n ? "star.fill" : "star")
                                .font(.title3)
                                .foregroundStyle((photo?.rating ?? 0) >= n ? Color.yellow : Color.secondary)
                                .frame(width: 36, height: 36)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 14).padding(.bottom, 18).padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial.opacity(0.9))
    }
}
