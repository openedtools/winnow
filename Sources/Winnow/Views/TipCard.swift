import SwiftUI

/// The first-run tip that fits what is on screen now (see TipRules), as a small card above the status bar.
/// It never blocks the photos or the keys: everything keeps working while it shows.
struct TipOverlay: View {
    @Bindable var lib: Library
    @Bindable var guide = TipGuide.shared

    var body: some View {
        let tip = TipRules.visible(guide.step, hasPhotos: !lib.isScanning && lib.hasPhotos, labeledCount: lib.labeledCount)
        ZStack {
            if let tip { TipCard(tip: tip, guide: guide).id(tip).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: tip)
    }
}

struct TipCard: View {
    let tip: Tip
    let guide: TipGuide

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            symbol.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(tip.title).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("Tip \(tip.rawValue + 1) of \(Tip.allCases.count)")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(tip.body).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Spacer()
                    Button("Skip tips") { guide.handle(.skip) }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Got it") { guide.handle(.gotIt) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(width: 430)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .focusable(false)
    }

    @ViewBuilder private var symbol: some View {
        switch tip {
        case .label:
            // The first four label colors, as a tiny fan of dots.
            ZStack {
                ForEach(Array([ColorLabel.red, .yellow, .green, .blue].enumerated()), id: \.offset) { i, l in
                    Circle().fill(l.color).frame(width: 14, height: 14)
                        .offset(x: CGFloat(i % 2) * 12 - 6, y: CGFloat(i / 2) * 12 - 6)
                }
            }
        case .filter:
            Image(systemName: "line.3.horizontal.decrease.circle.fill").font(.system(size: 28)).foregroundStyle(.tint)
        case .copy:
            Image(systemName: "square.and.arrow.down.on.square.fill").font(.system(size: 26)).foregroundStyle(.tint)
        }
    }
}
