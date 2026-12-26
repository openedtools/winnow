import Foundation

/// Which marked photos to show, for photos that aren't in a `Library`. The same rules as `PhotoFilter`: several colors
/// show photos with any of them, and with nothing chosen it is every photo with a color.
struct MarkFilter: Equatable {
    var colors: Set<ColorLabel> = []
    var minRating = 0

    func matches(_ marks: MarkState) -> Bool {
        if marks.rating < minRating { return false }
        let color = marks.label.flatMap(ColorLabel.init(rawValue:))
        if !colors.isEmpty { return color.map(colors.contains) ?? false }
        return color != nil || minRating > 0
    }
}

/// How many photos have each mark.
struct MarkTally: Equatable {
    private(set) var colors: [ColorLabel: Int] = [:]
    private(set) var labeled = 0, starred = 0, rejected = 0
    /// Photos with a color, stars or both, which is what clearing those would change.
    private(set) var colorsOrStars = 0
    /// Photos with any mark at all.
    private(set) var marked = 0

    init() {}

    init(_ all: some Sequence<MarkState>) {
        for marks in all where !marks.isEmpty {
            marked += 1
            if let color = marks.label.flatMap(ColorLabel.init(rawValue:)) { colors[color, default: 0] += 1; labeled += 1 }
            if marks.rating > 0 { starred += 1 }
            if marks.label != nil || marks.rating > 0 { colorsOrStars += 1 }
            if marks.rejected { rejected += 1 }
        }
    }
}

/// Taking marks off many photos at once. The photos themselves are never touched.
enum ClearMarks: String, CaseIterable, Identifiable {
    case rejects, colorsAndStars, everything
    var id: String { rawValue }

    /// What the button says. The dots mean Winnow asks first.
    var title: String {
        switch self {
        case .rejects: "Clear Rejects…"
        case .colorsAndStars: "Clear Colors and Stars…"
        case .everything: "Clear All Marks…"
        }
    }

    func count(in tally: MarkTally) -> Int {
        switch self {
        case .rejects: tally.rejected
        case .colorsAndStars: tally.colorsOrStars
        case .everything: tally.marked
        }
    }

    /// A rejected photo keeps its color when only the reject is cleared, and the other way round.
    func applied(to marks: MarkState) -> MarkState {
        switch self {
        case .rejects: MarkState(label: marks.label, rating: marks.rating, rejected: false)
        case .colorsAndStars: MarkState(label: nil, rating: 0, rejected: marks.rejected)
        case .everything: .none
        }
    }

    func question(_ count: Int) -> String {
        let photos = "\(count.formatted()) photo\(count == 1 ? "" : "s")"
        return switch self {
        case .rejects: "Take the reject off \(photos)?"
        case .colorsAndStars: "Take the colors and stars off \(photos)?"
        case .everything: "Take every color, star and reject off \(photos)?"
        }
    }
}
