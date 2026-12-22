import SwiftUI

/// The same three first-run tips as on the Mac and Windows (`TipGuide`), in words for fingers instead of keys.
extension Tip {
    var touchBody: String {
        switch self {
        case .label: "Tap a photo, then tap a color under it. Any color you like works. Winnow moves on to the next photo for you."
        case .filter: "Tap Labeled at the top to see just the photos you colored. Tap All to see every photo again."
        case .copy: "Tap Copy to save them to Photos, send them to someone, or put them in Files. These are copies: the photos on your card are never changed."
        }
    }
}

struct TouchTipCard: View {
    let tip: Tip

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tip.title).font(.headline)
            Text(tip.touchBody).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Skip tips") { TipGuide.shared.handle(.skip) }.foregroundStyle(.secondary)
                Spacer()
                Button("Got it") { TipGuide.shared.handle(.gotIt) }.fontWeight(.semibold)
            }
            .font(.subheadline).buttonStyle(.borderless).frame(minHeight: 32)
        }
        .padding(16)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 460)
        .padding(12)
    }
}
