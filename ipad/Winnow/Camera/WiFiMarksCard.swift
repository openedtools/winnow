import SwiftUI

/// Offers the marks made over Wi-Fi when the same photos turn up on a card in a reader.
struct WiFiMarksCard: View {
    let marks: [MarkState]
    let add: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("You marked \(marks.count) of these over Wi-Fi").font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not Now", action: notNow).foregroundStyle(.secondary)
                Spacer()
                Button("Add Marks", action: add).fontWeight(.semibold)
            }
            .font(.subheadline).buttonStyle(.borderless).frame(minHeight: 32)
        }
        .padding(16)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 460)
        .padding(12)
    }

    private var detail: String {
        let keepers = marks.filter(\.isKeeper).count, rejects = marks.filter(\.rejected).count
        return "\(keepers) with a color or stars, \(rejects) rejected. Add those marks to the photos here? Photos you already marked here stay as they are."
    }
}
