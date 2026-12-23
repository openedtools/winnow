import SwiftUI

func photoCount(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n) photos" }

/// After a copy: offers to delete the copied photos from the card, once each copy is proven the same.
struct ClearCopiedCard: View {
    let receipts: [CopyReceipt]
    let card: String
    let clear: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(photoCount(receipts.count)) copied. Make room on “\(card)”?").font(.headline)
            Text("Frees at least \(bytes). Winnow deletes a photo only after checking that its copy is exactly the same.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not Now", action: notNow).foregroundStyle(.secondary)
                Spacer()
                Button("Check and Delete…", role: .destructive, action: clear).fontWeight(.semibold)
            }
            .font(.subheadline).buttonStyle(.borderless).frame(minHeight: 32)
        }
        .padding(16)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 460)
        .padding(12)
    }

    private var bytes: String { receipts.reduce(Int64(0)) { $0 + $1.photo.fileSize }.formatted(.byteCount(style: .file)) }
}
