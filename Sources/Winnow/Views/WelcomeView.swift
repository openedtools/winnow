import SwiftUI
import AppKit

struct WelcomeView: View {
    @Bindable var lib: Library
    @State private var volumes: [Volume] = []
    private let recents = Recents.all

    struct Volume: Identifiable {
        let id: URL
        let name: String
        let hasDCIM: Bool
        let isRemovable: Bool
    }

    var body: some View {
        VStack(spacing: 26) {
            VStack(spacing: 10) {
                Image(systemName: "camera.filters")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(LinearGradient(colors: [ColorLabel.red.color, ColorLabel.yellow.color, ColorLabel.green.color, ColorLabel.blue.color], startPoint: .leading, endPoint: .trailing))
                Text("Winnow").font(.system(size: 30, weight: .semibold, design: .rounded))
                Text("Cull RAW photos at the speed of your eyes.")
                    .font(.title3).foregroundStyle(.secondary)
            }

            Button { AppActions.openFolderPanel() } label: {
                Label("Open Folder…", systemImage: "folder").frame(width: 170)
            }
            .controlSize(.large).buttonStyle(.borderedProminent)
            .keyboardShortcut("o")

            Text("…or drop a folder or memory card anywhere in this window")
                .font(.callout).foregroundStyle(.tertiary)

            HStack(alignment: .top, spacing: 40) {
                if !volumes.isEmpty {
                    list("Cards & Drives") {
                        ForEach(volumes) { v in
                            row(icon: v.hasDCIM ? "sdcard" : "externaldrive", title: v.name, subtitle: v.hasDCIM ? "Camera card" : nil) {
                                lib.open(v.hasDCIM ? v.id.appendingPathComponent("DCIM") : v.id)
                            }
                        }
                    }
                }
                if !recents.isEmpty {
                    list("Recent") {
                        ForEach(recents.prefix(6), id: \.self) { url in
                            row(icon: "clock", title: url.lastPathComponent, subtitle: url.deletingLastPathComponent().lastPathComponent) { lib.open(url) }
                        }
                    }
                }
            }
            .padding(.top, 6)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(ColorLabel.allCases) { l in
                        Text("\(l.rawValue)").font(.system(size: 11, weight: .bold, design: .rounded))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(l.color))
                            .foregroundStyle(Color(nsColor: l.textColor))
                    }
                }
                Text("Press 1–8 to color-label · F shows only labeled · drag them out to a folder")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Theme.window))
        .onAppear(perform: loadVolumes)
    }

    private func list<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary).tracking(0.8)
            content()
        }
        .frame(width: 230, alignment: .leading)
    }

    private func row(icon: String, title: String, subtitle: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
    }

    private func loadVolumes() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url in
            guard url.path.hasPrefix("/Volumes/") else { return nil }
            let v = try? url.resourceValues(forKeys: Set(keys))
            let hasDCIM = FileManager.default.fileExists(atPath: url.appendingPathComponent("DCIM").path)
            let removable = (v?.volumeIsRemovable ?? false) || !(v?.volumeIsInternal ?? true)
            guard hasDCIM || removable else { return nil }
            return Volume(id: url, name: v?.volumeName ?? url.lastPathComponent, hasDCIM: hasDCIM, isRemovable: removable)
        }
    }
}

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("Culling", [
            ("1 – 8", "Color label (press again to clear)"),
            ("0  or  –", "Clear label"),
            ("⌥1 – ⌥5", "Star rating"),
            ("`  or  X  or  ⌫", "Reject / un-reject"),
            ("K", "Keep this shot of a burst, reject the rest (in the loupe)"),
            ("⇧X", "Reject the whole burst (in the loupe)"),
            ("⌘Z  /  ⇧⌘Z", "Undo / redo"),
        ]),
        ("Find your keepers", [
            ("F", "Show only labeled photos"),
            ("U", "Show only unlabeled photos (to review or clear off the card)"),
            ("A", "Turn auto-advance after labeling on / off"),
            ("⇧1 – ⇧8", "Filter by one color"),
            ("⇧0", "Clear all filters"),
            ("⌘E", "Copy shown / selected photos to a folder"),
            ("Drag", "Drag a selection to Finder or onto a sidebar folder — always a copy"),
            ("⌘⌫", "Delete the selected photos from disk (asks first)"),
            ("⇧⌘⌫", "Delete every rejected photo in the folder from disk (asks first)"),
            ("⌃⌘S", "Show / hide the folder sidebar"),
            ("⇧⌘S", "Include photos in subfolders on / off"),
        ]),
        ("Moving around", [
            ("← → ↑ ↓", "Move  (⇧ extends the selection)"),
            ("Space  or  E", "Loupe ⇄ grid"),
            ("G", "Back to grid"),
            ("Z", "100% zoom (reads the real RAW pixels)"),
            ("⌘A", "Select all"),
            ("[  ]", "Smaller / larger thumbnails"),
            ("I", "Info panel"),
            ("R", "Reveal in Finder"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Keyboard Shortcuts").font(.title3.weight(.semibold))
            ForEach(groups, id: \.0) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.0.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary).tracking(0.8)
                    ForEach(group.1, id: \.0) { item in
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.0).font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 110, alignment: .leading)
                            Text(item.1).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24)
        .frame(width: 480)
    }
}

struct SettingsView: View {
    @AppStorage("writeSidecars") private var writeSidecars = true
    @AppStorage("advanceAfterLabel") private var advance = true
    @AppStorage("includeSubfolders") private var subfolders = false
    @AppStorage("darkAppearance") private var dark = true
    @State private var cacheSize = ""

    var body: some View {
        Form {
            Section("Culling") {
                Toggle("Move to the next photo after labeling, rating or rejecting", isOn: $advance)
                Toggle("Write labels and ratings to XMP sidecar files", isOn: $writeSidecars)
                Text("Sidecars sit next to the originals (DSC0001.xmp) so Lightroom, Bridge and Capture One see your labels. Your RAW files are never modified. Winnow also keeps its own backup, so nothing is lost on a read-only card.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Folders") {
                // Through the Library so the open folder is re-read at once, as the toolbar button does.
                Toggle("Include subfolders when opening a folder", isOn: Binding(get: { subfolders }, set: { _ in Library.shared.toggleSubfolders() }))
            }
            Section("Appearance") {
                Toggle("Dark interface (recommended for judging photos)", isOn: $dark)
                    .onChange(of: dark) { _, new in NSApp.appearance = new ? NSAppearance(named: .darkAqua) : nil }
            }
            Section("Thumbnail cache") {
                HStack {
                    Text(cacheSize.isEmpty ? "—" : cacheSize).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Cache") { ImagePipeline.shared.clearDiskCache(); refresh() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 430)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        cacheSize = ByteCountFormatter.string(fromByteCount: ImagePipeline.shared.diskCacheBytes, countStyle: .file)
    }
}
