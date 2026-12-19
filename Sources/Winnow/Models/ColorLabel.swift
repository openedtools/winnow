import AppKit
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

    var nsColor: NSColor {
        switch self {
        case .red:    return NSColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1)
        case .orange: return NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
        case .yellow: return NSColor(srgbRed: 1.00, green: 0.84, blue: 0.04, alpha: 1)
        case .green:  return NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)
        case .blue:   return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
        case .purple: return NSColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1)
        case .pink:   return NSColor(srgbRed: 1.00, green: 0.39, blue: 0.51, alpha: 1)
        case .gray:   return NSColor(srgbRed: 0.60, green: 0.60, blue: 0.62, alpha: 1)
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// Readable text color when drawn on top of this label color.
    var textColor: NSColor {
        switch self {
        case .yellow, .orange, .green, .gray, .pink:
            return NSColor.black.withAlphaComponent(0.85)
        default:
            return NSColor.white
        }
    }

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
