import SwiftUI

/// The camera's photos one at a time, before anything is downloaded. Swipe sideways for the next, tap Choose for the
/// ones to bring over, swipe down (or the grid button) to go back. Shows the camera's own smaller picture.
struct CameraViewer<DownloadButton: View>: View {
    @Bindable var session: CameraSession
    @ViewBuilder let downloadButton: DownloadButton
    /// The page under the finger. `session.viewing` follows it.
    @State private var page: String?
    @State private var taps = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                pages
                bottomBar
            }
        }
        .onAppear { page = session.viewing }
        .onChange(of: page, initial: true) { _, id in
            guard let id else { return }
            session.viewing = id
            session.loadScreens(around: id)
        }
        .background { keys }
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }

    private var index: Int? { session.photos.firstIndex { $0.id == session.viewing } }
    private var photo: CameraPhoto? { index.map { session.photos[$0] } }
    private var chosen: Bool { session.viewing.map(session.selected.contains) ?? false }

    private var pages: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(session.photos) { photo in
                    picture(photo).containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { value in
            let t = value.translation
            if t.height > 120, t.height > abs(t.width) * 2 { session.closeViewer() }
        })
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
                Text("\((index ?? 0) + 1) of \(session.photos.count)" + (photo?.isPreviewOnly == true ? "  ·  RAW, small JPG only" : ""))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            if session.offersSizes { CameraSizeMenu(session: session) }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button { choose() } label: {
                Label(chosen ? "Chosen" : "Choose", systemImage: chosen ? "checkmark.circle.fill" : "circle")
                    .fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large)
            .tint(chosen ? .accentColor : .white)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            downloadButton.frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func choose() {
        guard let id = session.viewing else { return }
        session.toggle(id)
        taps += 1
    }

    private func move(_ step: Int) {
        guard let next = index.map({ $0 + step }), session.photos.indices.contains(next) else { return }
        page = session.photos[next].id
    }

    private var keys: some View {
        ZStack {
            Button("") { move(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { move(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { choose() }.keyboardShortcut(.space, modifiers: [])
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
