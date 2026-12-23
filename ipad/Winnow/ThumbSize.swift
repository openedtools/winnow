import SwiftUI

/// How big the grid's pictures are, in five steps: the same five from the menu, the − and + buttons, and a pinch.
enum ThumbSize: Int, CaseIterable, Identifiable {
    case smallest, small, medium, large, largest

    static let key = "thumbStep"
    static let gap: CGFloat = 8

    var id: Int { rawValue }
    var name: String {
        switch self {
        case .smallest: "Smallest"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .largest: "Largest"
        }
    }

    var smaller: ThumbSize? { ThumbSize(rawValue: rawValue - 1) }
    var larger: ThumbSize? { ThumbSize(rawValue: rawValue + 1) }

    /// On an upright iPhone each step is one photo more or less across, five down to one. Wider screens fit as many
    /// as have room at that size.
    func columns(in width: CGFloat) -> Int {
        if width < 500 { return 5 - rawValue }
        let smallest: CGFloat = [90, 120, 170, 260, 400][rawValue]
        return max(1, Int((width + Self.gap) / (smallest + Self.gap)))
    }
}

/// What to call the thing in the user's hands.
enum ThisDevice {
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    static var name: String { isPhone ? "iPhone" : "iPad" }
    static var symbol: String { isPhone ? "iphone" : "ipad" }
}
