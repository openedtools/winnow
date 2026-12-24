import SwiftUI

/// The other shots of the same moment, under the big photo: tap one to see it, then keep the best and reject the rest.
struct BurstStrip: View {
    static let height: CGFloat = 104
    let lib: Library
    let ids: [Int]
    let current: Int
    @State private var focus = BurstFocus()

    private var shots: [Photo] { ids.compactMap { lib.photos.indices.contains($0) ? lib.photos[$0] : nil } }

    private func isSharp(_ id: Int) -> Bool { lib.photos.indices.contains(id) && focus.sharp.contains(lib.photos[id].stamp) }

    private var place: String {
        // Short: on an iPhone it shares the line with the button.
        "\((ids.firstIndex(of: current) ?? 0) + 1) of \(ids.count)"
            + (focus.sharp.isEmpty ? " in burst" : !isSharp(current) ? " · Softer" : focus.sharp.count == 1 ? " · Sharpest" : " · Sharp")
    }

    var body: some View {
        let _ = lib.revision                 // the marks on these shots changed
        let others = lib.rejectable(keeping: current).count, all = lib.unmarkedInBurst(current).count
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Label(place, systemImage: "square.stack.3d.down.right")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                // Its place stays when there is nothing left to reject, so the strip never jumps.
                // With this shot marked to keep, it would do the same as the button beside it.
                if all != others {
                    Button { lib.rejectBurst(current) } label: {
                        HStack(spacing: 6) {
                            Text(TakenTogether.rejectAllTitle(all, of: ids.count))
                            #if os(iOS)
                            KeyHint(key: "⇧X")
                            #endif
                        }
                    }
                    .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .buttonStyle(.bordered).tint(.red)
                    #if os(iOS)
                    .background { RejectAllKeys { lib.rejectBurst(current) } }
                    #endif
                    .help("Reject every shot of this burst you haven't marked (⇧X)")
                }
                Button { lib.keepFromBurst(current) } label: {
                    HStack(spacing: 6) {
                        Text("Keep This, Reject \(others)")
                        #if os(iOS)
                        KeyHint(key: "K")
                        #endif
                    }
                }
                    .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .buttonStyle(.bordered).tint(.white)
                    #if os(iOS)
                    .keyboardShortcut("k", modifiers: [])        // on the Mac, KeyRouter has it
                    #endif
                    .help("Reject the shots of this burst you haven't marked (K)")
                    .opacity(others > 0 ? 1 : 0).disabled(others == 0).accessibilityHidden(others == 0)
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(ids, id: \.self) { id in
                            if lib.photos.indices.contains(id) {
                                Button { lib.setSelection([id], cursor: id) } label: { BurstThumb(lib: lib, id: id, current: id == current, sharp: isSharp(id)) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(height: 48)
                .onChange(of: current, initial: true) { _, id in scroll.scrollTo(id, anchor: .center) }
            }
        }
        .padding(.horizontal, 14).frame(height: Self.height)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial.opacity(0.9))
        .task(id: shots.map(\.stamp)) { await focus.measure(shots) }
    }
}

private struct BurstThumb: View {
    let lib: Library
    let id: Int
    let current: Bool
    let sharp: Bool
    @State private var image: CGImage?

    var body: some View {
        // Read here, not in the strip: a lazy row doesn't redraw its items when only the strip changes.
        let _ = lib.revision
        if lib.photos.indices.contains(id) { thumb(lib.photos[id]) }
    }

    private func thumb(_ photo: Photo) -> some View {
        Color.white.opacity(0.07)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .opacity(photo.rejected ? 0.35 : 1)
            .overlay(alignment: .bottom) { if let label = photo.label { label.color.frame(height: 5) } }
            .overlay(alignment: .topTrailing) {
                if photo.rejected {
                    Image(systemName: "xmark.circle.fill").font(.caption).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red).padding(2)
                } else if photo.rating > 0 {
                    Text("\(photo.rating)★").font(.caption2.weight(.bold)).foregroundStyle(.yellow).shadow(radius: 2).padding(2)
                }
            }
            .overlay(alignment: .topLeading) {
                if sharp, !photo.rejected {
                    Image(systemName: "viewfinder.circle.fill").font(.caption).symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .mint).padding(2)
                }
            }
            .frame(width: 66, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white, lineWidth: current ? 2 : 0))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([photo.name, photo.label?.name, photo.rejected ? "Rejected" : nil, sharp ? "Sharp" : nil].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
            .task(id: photo.url) {
                ImagePipeline.shared.loadThumbnail(photo, priority: Priority.visible) { img in
                    DispatchQueue.main.async { image = img }
                }
            }
    }
}
