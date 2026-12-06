import SwiftUI

struct InspectorView: View {
    @Bindable var lib: Library

    var body: some View {
        ScrollView {
            if let photo = lib.currentPhoto {
                let _ = lib.revision          // refresh when marks / metadata change
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(photo.name).font(.headline).textSelection(.enabled)
                        Text(photo.url.deletingLastPathComponent().path)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
                    }

                    section("Culling") {
                        row("Label") {
                            if let l = photo.label {
                                HStack(spacing: 6) { Circle().fill(l.color).frame(width: 10, height: 10); Text(l.name) }
                            } else { Text("None").foregroundStyle(.secondary) }
                        }
                        row("Rating") {
                            if photo.rating > 0 { Text(String(repeating: "★", count: photo.rating)).foregroundStyle(.yellow) }
                            else { Text("None").foregroundStyle(.secondary) }
                        }
                        row("Status") { Text(photo.rejected ? "Rejected" : "—").foregroundStyle(photo.rejected ? Color.red : .secondary) }
                    }

                    section("Exposure") {
                        let e = lib.currentExif
                        row("Shutter") { value(e?.shutterText) }
                        row("Aperture") { value(e?.apertureText) }
                        row("ISO") { value(e?.iso.map(String.init)) }
                        row("Focal length") { value(e?.focalText) }
                        row("Exp. bias") { value(e?.biasText) }
                    }

                    section("Camera") {
                        let e = lib.currentExif
                        row("Camera") { value(e?.camera) }
                        row("Lens") { value(e?.lens) }
                        row("Captured") { value((e?.captured ?? photo.captured).map { $0.formatted(date: .abbreviated, time: .standard) }) }
                    }

                    section("File") {
                        row("Dimensions") {
                            value(photo.pixelSize == .zero ? nil : "\(Int(photo.pixelSize.width)) × \(Int(photo.pixelSize.height))")
                        }
                        row("Size") { Text(ByteCountFormatter.string(fromByteCount: photo.fileSize, countStyle: .file)) }
                        row("Modified") { Text(photo.modified.formatted(date: .abbreviated, time: .shortened)) }
                        if !photo.companions.isEmpty {
                            row("Paired") { Text(photo.companions.map(\.pathExtension).joined(separator: ", ").uppercased()) }
                        }
                    }
                }
                .padding(16)
            } else {
                Text("No photo selected").foregroundStyle(.secondary).padding(30)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary).tracking(0.8)
            VStack(spacing: 6) { content() }
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
    }

    @ViewBuilder private func value(_ text: String?) -> some View {
        if let text, !text.isEmpty { Text(text) } else { Text("—").foregroundStyle(.tertiary) }
    }
}
