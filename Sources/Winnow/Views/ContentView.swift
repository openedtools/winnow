import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var lib = Library.shared
    @AppStorage("thumbSize") private var thumbSize = 200.0
    @AppStorage("inspectorVisible") private var inspectorVisible = false
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            if lib.hasFolder && sidebarVisible {
                SidebarView(lib: lib).frame(width: 220)
                Divider()
            }
            mainColumn
        }
        .background(Color(nsColor: Theme.window))
        .background(WindowAccessor { MainWindow.window = $0 })
        .inspector(isPresented: $inspectorVisible) {
            InspectorView(lib: lib).inspectorColumnWidth(min: 230, ideal: 260, max: 340)
        }
        .toolbar { WinnowToolbar(lib: lib, thumbSize: $thumbSize, inspectorVisible: $inspectorVisible, sidebarVisible: $sidebarVisible) }
        .navigationTitle(lib.folderTitle)
        .sheet(isPresented: $lib.showExport) { ExportSheet(lib: lib) }
        .sheet(isPresented: $lib.showShortcuts) { ShortcutsSheet() }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard lib.dragIDs.isEmpty, let provider = providers.first else { return false }   // not our own photos
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { AppActions.open(url) }
            }
            return true
        }
        .frame(minWidth: 860, minHeight: 560)
        // What the first-run tips watch for (TipRules decides what each means).
        .onChange(of: lib.labeledCount) { old, new in
            if new > old { TipGuide.shared.handle(.labeled(total: new)) }
        }
        .onChange(of: lib.filter.onlyLabeled) { _, on in
            if on { TipGuide.shared.handle(.showedLabeledOnly) }
        }
    }

    private var mainColumn: some View {
        VStack(spacing: 0) {
            if lib.hasFolder { FilterBar(lib: lib) }

            ZStack {
                if lib.hasFolder {
                    GridRep(thumbSize: thumbSize)
                    if lib.viewMode == .loupe {
                        LoupeStage(lib: lib)
                    }
                    if lib.isScanning { ProgressView().controlSize(.large) }
                    if !lib.isScanning && lib.photos.isEmpty { EmptyFolderView(lib: lib) }
                    if !lib.isScanning && !lib.photos.isEmpty && lib.visibleCount == 0 { NoMatchesView(lib: lib) }
                } else {
                    WelcomeView(lib: lib)
                }
                if dropTargeted && lib.dragIDs.isEmpty { DropOverlay() }
            }
            .overlay(alignment: .bottom) { BottomMessages(lib: lib) }
            .overlay(alignment: .bottomTrailing) {
                if lib.hasFolder && lib.viewMode == .grid && lib.gridScrolledDown {
                    BackToTopButton { lib.scrollGridToTop() }.padding(.trailing, 22).padding(.bottom, 16)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: lib.gridScrolledDown)

            if lib.hasFolder { StatusBar(lib: lib) }
        }
    }
}

/// Tips and short messages, above the burst strip when it is there.
private struct BottomMessages: View {
    let lib: Library

    var body: some View {
        let lift: CGFloat = lib.viewMode == .loupe && !lib.currentBurst.isEmpty ? BurstStrip.height : 0
        ZStack(alignment: .bottom) {
            TipOverlay(lib: lib).padding(.bottom, 58 + lift)
            ToastView(text: lib.toast).padding(.bottom, 14 + lift)
        }
    }
}

// MARK: - Loupe stage (image + overlays)

struct LoupeStage: View {
    @Bindable var lib: Library

    var body: some View {
        let burst = lib.currentBurst
        VStack(spacing: 0) {
            ZStack {
                LoupeRep(cursorID: lib.cursorID, zoomed: lib.zoomed, revision: lib.revision)
                if let photo = lib.currentPhoto {
                    LoupeHUD(lib: lib, photo: photo)
                }
            }
            if let id = lib.cursorID, !burst.isEmpty {
                BurstStrip(lib: lib, ids: burst, current: id).background(Color(nsColor: Theme.window))
            }
        }
    }
}

struct LoupeHUD: View {
    @Bindable var lib: Library
    let photo: Photo

    var body: some View {
        VStack {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(photo.name).font(.system(size: 13, weight: .semibold))
                    Text("\((lib.position(of: photo.id) ?? 0) + 1) of \(lib.visibleCount)")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

                Spacer()

                HStack(spacing: 8) {
                    if lib.fullLoading { ProgressView().controlSize(.small) }
                    Text(lib.zoomed ? "100%" : "Fit").font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Spacer()

            HStack(alignment: .bottom) {
                if let exif = lib.currentExif, !exif.summary.isEmpty {
                    Text(exif.summary).font(.system(size: 12, weight: .medium, design: .rounded))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                Spacer()
                MarkBadge(photo: photo)
            }
        }
        .padding(14)
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }
}

/// Current label / stars / reject state, shown large enough to read at a glance.
struct MarkBadge: View {
    let photo: Photo
    var body: some View {
        HStack(spacing: 8) {
            if photo.rejected {
                Label("Rejected", systemImage: "xmark.circle.fill").foregroundStyle(Color(nsColor: ColorLabel.red.nsColor))
            }
            if photo.rating > 0 {
                Text(String(repeating: "★", count: photo.rating)).foregroundStyle(.yellow)
            }
            if let label = photo.label {
                HStack(spacing: 6) {
                    Circle().fill(label.color).frame(width: 12, height: 12)
                    Text(label.name)
                }
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, photo.label == nil && photo.rating == 0 && !photo.rejected ? 0 : 12)
        .padding(.vertical, photo.label == nil && photo.rating == 0 && !photo.rejected ? 0 : 7)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Filter bar

struct FilterBar: View {
    @Bindable var lib: Library
    @AppStorage("advanceAfterLabel") private var advance = true

    var body: some View {
        HStack(spacing: 8) {
            chip(title: "All", count: lib.totalCount, active: !lib.filter.isActive) { lib.clearFilters() }

            chip(title: "Labeled", count: lib.labeledCount, active: lib.filter.onlyLabeled && lib.filter.colors.isEmpty) {
                lib.toggleLabeledOnly()
            }

            chip(title: "Unlabeled", count: lib.unlabeledCount, active: lib.filter.onlyUnlabeled && lib.filter.colors.isEmpty) {
                lib.toggleUnlabeledOnly()
            }
            .help("Everything you haven't labeled — the photos to review or clear off the card (U)")

            if lib.openBurstCount > 0 || lib.filter.openBursts {
                chip(title: "Bursts", count: lib.openBurstCount, active: lib.filter.openBursts) { lib.toggleOpenBursts() }
                    .help("Bursts you haven't decided yet. Keep a shot (K) and the next burst comes up")
            }

            if lib.rejectedCount > 0 || lib.filter.onlyRejected {
                chip(title: "Rejected", count: lib.rejectedCount, active: lib.filter.onlyRejected) { lib.toggleRejectedOnly() }
                    .help("Only the photos you rejected, to look over before deleting them")
            }

            Divider().frame(height: 16).padding(.horizontal, 2)

            ForEach(ColorLabel.allCases) { label in
                colorChip(label)
            }

            Divider().frame(height: 16).padding(.horizontal, 2)

            Button {
                lib.toggleHideRejected()
            } label: {
                Label("Hide rejected", systemImage: lib.filter.hideRejected ? "eye.slash.fill" : "eye.slash")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .foregroundStyle(lib.filter.hideRejected ? Color.accentColor : .secondary)
            .help("Hide rejected photos")

            // Worth showing only when there is a choice to make (or one is already made).
            if lib.typeCounts.count > 1 || lib.filter.fileType != nil { typeMenu }
            if lib.filter.minRating > 0 || lib.photos.contains(where: { $0.rating > 0 }) { starsMenu }

            Spacer()

            if lib.filter.isActive {
                Text("Showing \(lib.visibleCount) of \(lib.totalCount)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }

            if lib.filter.offersDeleteShown && lib.visibleCount > 0 {
                deleteChip("Delete \(lib.visibleCount)…", help: "Delete every photo shown here from disk (asks first)") {
                    DeleteFlow.confirmAndDelete(lib.visible.map { lib.photos[$0] }, lib: lib,
                                                reason: "These are the photos you didn’t label.")
                }
            }

            // Reject as you go (X), then clear every reject off the card in one step — even ones the filter hides.
            if lib.rejectedCount > 0 {
                deleteChip("Delete \(lib.rejectedCount) Rejected…",
                           help: "Delete every rejected photo in this folder from disk (asks first) (⇧⌘⌫)") {
                    DeleteFlow.confirmAndDeleteRejected(lib: lib)
                }
            }

            Button { lib.toggleAdvance() } label: {
                HStack(spacing: 5) {
                    Image(systemName: advance ? "arrow.right.circle.fill" : "arrow.right.circle")
                    Text("Auto-advance").font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(advance ? Color.accentColor.opacity(0.22) : Color.clear))
                .foregroundStyle(advance ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help(advance ? "Moves to the next photo after each label — click to turn off (A)"
                          : "Stays on the photo after labeling — click to turn on (A)")
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func deleteChip(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "trash")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.red.opacity(0.22)))
                .foregroundStyle(Color(nsColor: .systemRed))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: file type

    /// Show only one kind of file: the types in this folder with their counts (ARW 120, JPG 14…), plus "All RAW".
    private var typeMenu: some View {
        let type = lib.filter.fileType
        return Menu {
            typeItem("All Types   (\(lib.totalCount))", type: nil)
            if lib.rawCount > 0 && lib.rawCount < lib.totalCount {
                typeItem("All RAW   (\(lib.rawCount))", type: PhotoFilter.anyRAW)
            }
            Divider()
            ForEach(lib.typeCounts, id: \.type) { typeItem("\($0.type)   (\($0.count))", type: $0.type) }
        } label: {
            Text(type == nil ? "All Types" : type == PhotoFilter.anyRAW ? "All RAW" : type ?? "")
                .font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(type != nil ? Color.accentColor.opacity(0.22) : Color.clear))
        .foregroundStyle(type != nil ? Color.accentColor : .secondary)
        .help("Show only one file type")
    }

    private var starsMenu: some View {
        let stars = lib.filter.minRating
        return Menu {
            starsItem(0)
            Divider()
            ForEach(Array((1...5).reversed()), id: \.self) { starsItem($0) }
        } label: {
            Text(PhotoFilter.starsTitle(stars)).font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(stars > 0 ? Color.accentColor.opacity(0.22) : Color.clear))
        .foregroundStyle(stars > 0 ? Color.accentColor : .secondary)
        .help("Show only photos with at least this many stars")
    }

    private func starsItem(_ stars: Int) -> some View {
        Button {
            var f = lib.filter; f.minRating = stars; lib.setFilter(f)
        } label: {
            if lib.filter.minRating == stars { Label(PhotoFilter.starsTitle(stars), systemImage: "checkmark") } else { Text(PhotoFilter.starsTitle(stars)) }
        }
    }

    private func typeItem(_ title: String, type: String?) -> some View {
        Button {
            var f = lib.filter; f.fileType = type; lib.setFilter(f)
        } label: {
            if lib.filter.fileType == type { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func colorChip(_ label: ColorLabel) -> some View {
        let count = lib.labelCounts[label] ?? 0
        let active = lib.filter.colors.contains(label)
        return Button { lib.toggleColorFilter(label) } label: {
            HStack(spacing: 5) {
                Circle().fill(label.color).frame(width: 11, height: 11)
                    .overlay(Circle().strokeBorder(.white.opacity(active ? 0.9 : 0), lineWidth: 1.5))
                Text("\(count)").font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(count == 0 ? .tertiary : .secondary)
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(active ? label.color.opacity(0.28) : Color.clear))
            .opacity(count == 0 && !active ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .help("\(label.name) — press \(label.rawValue) to label, ⇧\(label.rawValue) to filter")
    }

    private func chip(title: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(active ? Color.white.opacity(0.16) : Color.clear))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Status bar & toast

struct StatusBar: View {
    @Bindable var lib: Library

    var body: some View {
        HStack(spacing: 14) {
            if !lib.selectionSummary.isEmpty { Text(lib.selectionSummary).foregroundStyle(.primary) }
            Text("\(lib.visibleCount) shown")
            if lib.rejectedCount > 0 { Text("\(lib.rejectedCount) rejected") }

            Spacer()

            if let job = lib.copyJob, job.state == .running {
                HStack(spacing: 6) {
                    ProgressView(value: job.progress).frame(width: 70).controlSize(.mini)
                    Text("Copying \(min(job.done + 1, job.total))/\(job.total) to \(job.destination?.lastPathComponent ?? "folder")")
                }
            }
            if lib.thumbsDone < lib.totalCount && lib.totalCount > 0 {
                HStack(spacing: 6) {
                    ProgressView(value: Double(lib.thumbsDone), total: Double(max(1, lib.totalCount)))
                        .frame(width: 70).controlSize(.mini)
                    Text("Caching \(lib.thumbsDone)/\(lib.totalCount)")
                }
            }
            Text("1–8 label  ·  X reject  ·  F labeled  ·  U unlabeled  ·  Space loupe  ·  ? all keys")
                .foregroundStyle(.tertiary)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct ToastView: View {
    let text: String?
    var body: some View {
        Group {
            if let text {
                // A small panel in the app's own shape (8 pt corners like the inspector and sheet panels), not a capsule.
                Text(text)
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1))
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: text)
        .allowsHitTesting(false)
    }
}

/// A small up-arrow over the grid's bottom right corner: a rounded rectangle like the rest of the app, not a circle.
struct BackToTopButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.up")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .help("Back to the top")
        .accessibilityLabel("Back to the top")
    }
}

struct DropOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Color.accentColor.opacity(0.08))
            .padding(10)
            .overlay(Text("Drop a folder to open it").font(.title3.weight(.semibold)))
            .allowsHitTesting(false)
    }
}

struct EmptyFolderView: View {
    @Bindable var lib: Library
    @AppStorage("includeSubfolders") private var includeSubfolders = false
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("No photos in this folder").font(.title3.weight(.semibold))
            Text("Winnow reads RAW (ARW, CR2/CR3, NEF, RAF, DNG, ORF, RW2 …), JPEG, HEIC and TIFF.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            Button("Choose Another Folder…") { AppActions.openFolderPanel() }.controlSize(.large)
            if !includeSubfolders {
                Button("Include Subfolders") { lib.toggleSubfolders() }.controlSize(.large)
                    .help("Also look in this folder’s subfolders (⇧⌘S)")
            }
        }
        .padding(30)
        .background(Color(nsColor: Theme.window))
    }
}

struct NoMatchesView: View {
    @Bindable var lib: Library
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Nothing matches this filter").font(.title3.weight(.semibold))
            Text("Label photos with the number keys 1–8, then filter to see them.").foregroundStyle(.secondary)
            Button("Show All Photos") { lib.clearFilters() }.controlSize(.large)
        }
        .padding(30)
        .background(Color(nsColor: Theme.window))
    }
}

// MARK: - Window access

struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w); w.tabbingMode = .disallowed } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if let w = nsView.window { onWindow(w) } }
    }
}
