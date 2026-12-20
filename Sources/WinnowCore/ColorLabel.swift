import SwiftUI

/// The eight color classes, bound to the number keys 1–8 (rainbow order).
/// Red / Yellow / Green / Blue / Purple use the same names Lightroom and Bridge write
/// to `xmp:Label`, so those five round-trip with Adobe tools.
enum ColorLabel: Int, CaseIterable, Identifiable, Codable, Hashable {
    case red = 1, orange, yellow, green, blue, purple, pink, gray

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .gray: return "Gray"
        }
    }

    /// sRGB components, shared by both apps' drawing code.
    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .red:    return (1.00, 0.27, 0.23)
        case .orange: return (1.00, 0.62, 0.04)
        case .yellow: return (1.00, 0.84, 0.04)
        case .green:  return (0.20, 0.78, 0.35)
        case .blue:   return (0.04, 0.52, 1.00)
        case .purple: return (0.75, 0.35, 0.95)
        case .pink:   return (1.00, 0.39, 0.51)
        case .gray:   return (0.60, 0.60, 0.62)
        }
    }

    var color: Color { Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b) }

    /// Text drawn on this color reads better dark than white.
    var usesDarkText: Bool {
        switch self {
        case .yellow, .orange, .green, .gray, .pink: return true
        default: return false
        }
    }

    /// Readable text color when drawn on top of this label color.
    var textSwiftUIColor: Color { usesDarkText ? Color.black.opacity(0.85) : .white }

    var xmpName: String { name }

    /// Accepts our names plus Bridge's default label names.
    init?(xmpName raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {   // newlines too, like Windows: some apps put the label on its own line
        case "red", "select": self = .red
        case "orange": self = .orange
        case "yellow", "second": self = .yellow
        case "green", "approved": self = .green
        case "blue", "review": self = .blue
        case "purple", "to do", "todo": self = .purple
        case "pink", "magenta": self = .pink
        case "gray", "grey": self = .gray
        default: return nil
        }
    }
}
