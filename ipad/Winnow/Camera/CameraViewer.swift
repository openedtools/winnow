import SwiftUI

/// The camera's photos one at a time, before anything is downloaded. Swipe sideways for the next, mark with the
/// same colors, stars and Reject as anywhere in Winnow, swipe down (or the grid button) to go back. A color or stars
/// also chooses the photo to download; Choose does only that. Shows the camera's own smaller picture.
struct CameraViewer<DownloadButton: View>: View {
    @Bindable var session: CameraSession
    @ViewBuilder let downloadButton: DownloadButton
    /// How far the finger has pulled the photo sideways. Slides back by itself, also when iOS cuts the swipe short.
    @GestureState(resetTransaction: Transaction(animation: Self.slide)) private var drag: CGFloat = 0
    @State private var taps = 0
    /// An iPhone on its side has no height to spare: Choose and Download go up beside the name.
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                pages
                MarkBar(marks: photo.map { session.marks[$0.id] ?? .none }) { mark($0) }
                if heightClass != .compact {
                    HStack(spacing: 12) { actions }
                        .frame(maxWidth: 560)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
        }
        .onChange(of: session.viewing, initial: true) { _, id in
            if let id { session.loadScreens(around: id) }
        }
        .background { keys }
        .alert("That mark couldn't be saved", isPresented: $session.markNotSaved) { } message: {
            Text("This \(ThisDevice.name) may be out of space. Marks made now are lost when Winnow closes.")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }

    private var index: Int? { session.photos.firstIndex { $0.id == session.viewing } }
    private var photo: CameraPhoto? { index.map { session.photos[$0] } }
    private var chosen: Bool { session.viewing.map(session.selected.contains) ?? false }

    /// The photo and its two neighbors, side by side. Not a paging ScrollView: that keeps its own idea of the page, and
    /// a mark made while a swipe was still settling lost its move to the next photo.
    private var pages: some View {
        GeometryReader { geo in
            let width = geo.size.width, here = index ?? 0
            ZStack {
                ForEach(Array(session.photos.enumerated()).filter { abs($0.offset - here) <= 1 }, id: \.element.id) { n, photo in
                    picture(photo)
                        .frame(width: width, height: geo.size.height)
                        .offset(x: CGFloat(n - here) * width + drag)
                        .accessibilityHidden(n != here)
                }
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 12)
                .updating($drag) { value, drag, _ in
                    if drag != 0 || abs(value.translation.width) > abs(value.translation.height) { drag = value.translation.width }
                }
                .onEnded { value in
                    let t = value.translation, flick = value.predictedEndTranslation
                    if t.height > 120 || flick.height > 400, t.height > abs(t.width) { session.closeViewer(); return }
                    let step = t.width < -width / 3 || flick.width < -width / 2 ? 1 : t.width > width / 3 || flick.width > width / 2 ? -1 : 0
                    move(step)
                })
        }
        .ignoresSafeArea(edges: .horizontal)
        .clipped()
    }

    private func picture(_ photo: CameraPhoto) -> some View {
        ZStack {
            if let image = session.screens[photo.id] {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                // The small picture at once, soft until the larger one arrives.
                if let thumb = session.thumbs[photo.id] { Image(uiImage: thumb).resizable().scaledToFit() }
                if session.screenFailed.contains(photo.id) {
                    Button { session.loadScreens(around: photo.id) } label: {
                        Label("Didn't come through. Try Again", systemImage: "arrow.clockwise")
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(.thickMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    ProgressView().controlSize(.large)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button { session.closeViewer() } label: {
                Image(systemName: "square.grid.2x2").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Back to all photos")
            VStack(alignment: .leading, spacing: 2) {
                Text(photo?.title ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\((index ?? 0) + 1) of \(session.photos.count)" + (photo?.isPreviewOnly == true ? "  ·  RAW" : ""))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            if heightClass == .compact { actions.frame(maxWidth: 170) }
            if session.offersSizes { CameraSizeMenu(session: session) }
            Button { undo() } label: {
                Image(systemName: "arrow.uturn.backward").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            .disabled(!session.canUndo)
            .keyboardShortcut("z", modifiers: .command)
            .accessibilityLabel("Undo")
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var actions: some View {
        Group {
            Button { choose() } label: {
                Label(chosen ? "Chosen" : "Choose", systemImage: chosen ? "checkmark.circle.fill" : "circle")
                    .fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large)
            .tint(chosen ? .accentColor : .white)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            downloadButton.frame(maxWidth: .infinity)
        }
    }

    private func choose() {
        guard let id = session.viewing else { return }
        session.toggle(id)
        taps += 1
    }

    /// Marks the photo on screen, then moves on by itself, as in the viewer.
    private func mark(_ mark: Mark) {
        guard let id = session.viewing else { return }
        session.mark(id, mark)
        if Pref.advanceAfterLabel { move(1) }
    }

    private func undo() {
        if let id = session.undo() { withAnimation(Self.slide) { session.viewing = id } }
    }

    private static var slide: Animation { .spring(response: 0.25, dampingFraction: 0.95) }

    /// Slides to the photo `step` away; at either end, or with 0, it stays.
    private func move(_ step: Int) {
        guard let next = index.map({ $0 + step }), session.photos.indices.contains(next) else { return }
        withAnimation(Self.slide) { session.viewing = session.photos[next].id }
    }

    private var keys: some View {
        ZStack {
            ForEach(ColorLabel.allCases) { label in
                Button("") { mark(.label(label)) }.keyboardShortcut(KeyEquivalent(Character("\(label.rawValue)")), modifiers: [])
            }
            ForEach(RejectKeys.all, id: \.self) { k in Button("") { mark(.reject) }.keyboardShortcut(KeyEquivalent(k), modifiers: []) }
            Button("") { move(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { move(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { choose() }.keyboardShortcut(.space, modifiers: [])
            KeyCatcher([UIKeyCommand.inputRightArrow: { move(1) }, UIKeyCommand.inputLeftArrow: { move(-1) },
                        UIKeyCommand.inputDownArrow: { move(1) }, UIKeyCommand.inputUpArrow: { move(-1) },
                        " ": choose, UIKeyCommand.inputEscape: session.closeViewer])
            Button("") { session.closeViewer() }.keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Full size, or the camera's own smaller copy.
struct CameraSizeMenu: View {
    @Bindable var session: CameraSession

    var body: some View {
        Menu {
            Picker("Download size", selection: $session.size) {
                Text(title("Full size", .full)).tag(CameraDownloadSize.full)
                Text(title("Smaller, faster", .smaller)).tag(CameraDownloadSize.smaller)
            }
        } label: {
            HStack(spacing: 4) {
                Text(session.size == .full ? "Full size" : "Smaller")
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .fixedSize()
            .frame(minHeight: 44)
        }
        .accessibilityLabel("Download size: \(session.size == .full ? "full size" : "smaller, faster")")
    }

    private func title(_ name: String, _ size: CameraDownloadSize) -> String {
        session.downloadSize(size).map { "\(name) (\($0))" } ?? name
    }
}
