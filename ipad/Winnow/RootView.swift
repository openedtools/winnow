import SwiftUI
import UniformTypeIdentifiers

/// Welcome screen until a folder is open, then the grid; the viewer covers the grid while culling.
struct RootView: View {
    @Bindable var lib = Library.shared
    @State private var access = FolderAccess()
    @State private var outbox = Outbox()
    @State private var deleter = DeleteFlow()
    @State private var signals = GridSignals()
    @State private var picking = false
    @State private var viewing = false
    /// Several photos are being picked: the taller bar along the bottom is up.
    @State private var selecting = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if lib.hasFolder {
                LibraryView(lib: lib, signals: signals, access: access, outbox: outbox, deleter: deleter, viewing: $viewing, selecting: $selecting)
                    .accessibilityHidden(viewing)      // VoiceOver stays on the photo, not the grid underneath
                // A layer over the grid rather than a full-screen cover: nothing to wait for when it closes,
                // so the next tap on the grid always counts.
                if viewing {
                    Viewer(lib: lib, signals: signals, access: access, outbox: outbox, deleter: deleter) { viewing = false }
                        .transition(.opacity)
                        .zIndex(1)
                }
            } else {
                PadWelcome(access: access, lib: lib, picking: $picking)
            }
        }
        .animation(.easeOut(duration: 0.15), value: viewing)
        .modifier(DeleteQuestions(flow: deleter, lib: lib) { noneLeft in if noneLeft { viewing = false } })
        .overlay(alignment: .bottom) { ToastBubble(text: lib.toast ?? (viewing ? outbox.status : nil)).padding(.bottom, viewing ? 170 : selecting ? 190 : 76) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { access.open(url, in: lib) }
        }
        .sheet(isPresented: $lib.showShortcuts) { KeysSheet(place: .card) }
        .sheet(item: $outbox.sharing) { ShareSheet(files: $0.files).presentationDetents([.medium, .large]) }
        .alert("Winnow can't add to Photos", isPresented: $outbox.needsPermission) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("In Settings, tap Photos and allow Winnow to add photos.")
        }
        .onAppear { lib.grid = signals; Outbox.clear() }
        // The card was pulled while Winnow was in the background: close its photos and say so.
        .onChange(of: scenePhase) { _, phase in
            Foreground.shared.set(phase != .background)
            if phase == .active { lib.checkOpenFolderStillExists() }
            if phase == .background { SaveMarks.beforeSleeping() }
        }
        .onChange(of: lib.folderURL) { _, url in
            if url == nil { access.close(); viewing = false; selecting = false }
        }
        .onChange(of: lib.copyJob == nil) { _, done in
            if done { access.releaseHeld() }
            StayAwake.set(!done, for: "copy")
        }
        .onChange(of: deleter.busy) { _, busy in StayAwake.set(busy, for: "delete") }
        .onChange(of: outbox.busy) { _, busy in StayAwake.set(busy, for: "outbox") }
    }
}

struct ToastBubble: View {
    let text: String?
    var body: some View {
        ZStack {
            if let text {
                Text(text)
                    .font(.callout.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 24)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: text)
        .allowsHitTesting(false)
    }
}

struct PadWelcome: View {
    let access: FolderAccess
    let lib: Library
    @Binding var picking: Bool
    @State private var problem: String?
    @State private var fromCamera = false
    @State private var fromPhotos = false
    @State private var deleting: URL?
    @State private var downloads: [URL] = []

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 60)
                Image("Mark").resizable().scaledToFit().frame(width: 120, height: 120)
                Text("Winnow").font(.largeTitle.weight(.bold))
                Text("Plug in your card reader, then choose the card. Winnow finds the photos inside it. Or take them from your camera over Wi-Fi, or clean up the photos already on this \(ThisDevice.name).")
                    .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
                Button { picking = true } label: {
                    Label("Open a Card or Folder", systemImage: "sdcard").font(.title3.weight(.semibold))
                        .padding(.horizontal, 22).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                Button { fromCamera = true } label: {
                    Label("From Camera over Wi-Fi", systemImage: "camera").font(.title3.weight(.semibold))
                        .padding(.horizontal, 22).padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                Button { fromPhotos = true } label: {
                    Label("Photos on This \(ThisDevice.name)", systemImage: "photo.on.rectangle").font(.title3.weight(.semibold))
                        .padding(.horizontal, 22).padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                if !downloads.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Downloaded from Camera").font(.headline).foregroundStyle(.secondary).padding(.bottom, 8)
                        ForEach(downloads, id: \.self) { folder in
                            Button { access.openDownloaded(folder, in: lib) } label: {
                                HStack {
                                    Image(systemName: "camera.fill").foregroundStyle(.tint)
                                    Text(folder.lastPathComponent).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .contextMenu {
                                Button("Delete from This \(ThisDevice.name)…", systemImage: "trash", role: .destructive) { deleting = folder }
                            }
                            Divider()
                        }
                    }
                    .frame(maxWidth: 460)
                    .padding(.top, 20)
                }

                if !access.recents.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Recent").font(.headline).foregroundStyle(.secondary).padding(.bottom, 8)
                        ForEach(access.recents) { recent in
                            Button { problem = access.open(recent, in: lib) } label: {
                                HStack {
                                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                                    Text(recent.name).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .contextMenu { Button("Remove from Recent", role: .destructive) { access.forget(recent) } }
                            Divider()
                        }
                    }
                    .frame(maxWidth: 460)
                    .padding(.top, 20)
                }
                Text("Winnow never changes your photos, and deletes one only when you ask it to and confirm. Labels go in small sidecar files next to each photo, which the Mac version, Lightroom and Bridge read too.")
                    .font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center).frame(maxWidth: 460)
                    .padding(.top, 20)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .onAppear { downloads = CameraDownloads.folders() }
        .onChange(of: fromCamera) { _, open in if !open { downloads = CameraDownloads.folders() } }
        .fullScreenCover(isPresented: $fromPhotos) { PhotosView() }
        .fullScreenCover(isPresented: $fromCamera) {
            CameraView { folder in access.openDownloaded(folder, in: lib) }
        }
        .confirmationDialog("Delete the photos downloaded to “\(deleting?.lastPathComponent ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete from This \(ThisDevice.name)", role: .destructive) {
                if let folder = deleting { problem = CameraDownloads.delete(folder) }
                downloads = CameraDownloads.folders()
            }
        } message: {
            Text("These are the copies Winnow downloaded from the camera, with their labels. The photos on the camera stay. Copies you made to Files stay too. This can't be undone.")
        }
        .alert("Can't open it", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }
}
