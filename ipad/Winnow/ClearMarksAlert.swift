import SwiftUI

extension View {
    /// Asks before marks come off many photos, and says how many.
    func clearMarksAlert(_ what: Binding<ClearMarks?>, count: @escaping (ClearMarks) -> Int, clear: @escaping (ClearMarks) -> Void) -> some View {
        let n = what.wrappedValue.map(count) ?? 0
        return alert(n == 0 ? "Nothing to clear" : what.wrappedValue?.question(n) ?? "",
                     isPresented: Binding(get: { what.wrappedValue != nil }, set: { if !$0 { what.wrappedValue = nil } }),
                     presenting: what.wrappedValue) { asked in
            if n > 0 {
                Button("Clear", role: .destructive) { clear(asked) }
                Button("Cancel", role: .cancel) { }
            }
        } message: { _ in
            if n > 0 { Text("No photo is deleted. Undo brings the marks back.") }
        }
    }
}
