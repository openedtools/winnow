import Foundation
import Observation

/// The three first-run tips, each shown when it is useful rather than as a tour up front:
/// label the ones you like → see only those (F) → copy them off the card.
enum Tip: Int, CaseIterable {
    case label, filter, copy

    var title: String {
        switch self {
        case .label: return "Pick the ones you like"
        case .filter: return "Now see only your picks"
        case .copy: return "Copy your keepers off the card"
        }
    }

    var body: String {
        switch self {
        case .label:
            return "Press a number key to give a photo a color: 1 is red, 4 is green, any color you like works. Winnow moves on to the next photo for you."
        case .filter:
            return "Press F to show just the photos you colored. Press F again to see them all."
        case .copy:
            return "Press ⌘A to select them, then drag them to a folder in the sidebar, or press ⌘E. These are copies: the photos on your card are never changed."
        }
    }
}

/// Where someone is in the tips. Stored as a number, so it survives quitting.
enum TipStep: Int {
    case label = 0, filter = 1, copy = 2, done = 3
}

/// Something that happened in the app that the tips care about.
enum TipEvent: Equatable {
    case labeled(total: Int)      // a label changed; `total` photos now have one
    case showedLabeledOnly        // the "only labeled" filter was turned on
    case copied                   // photos were copied somewhere (Copy to Folder, a sidebar drop, a drag out)
    case gotIt                    // the tip's "Got it" button
    case skip                     // "Skip tips"
    case showAgain                // Help ▸ Show Tips Again
}

/// The rules, as pure functions: the Windows app follows the same ones (Tests/SharedFixtures/tips.json).
enum TipRules {
    /// Labeling this many photos counts as having learned the first tip.
    static let labelsToLearn = 3

    static func next(_ step: TipStep, _ event: TipEvent) -> TipStep {
        switch event {
        case .skip: return .done
        case .showAgain: return .label
        case .copied: return .done
        case .gotIt: return TipStep(rawValue: step.rawValue + 1) ?? .done
        case .labeled(let total):
            return step == .label && total >= labelsToLearn ? .filter : step
        case .showedLabeledOnly:
            return step == .label || step == .filter ? .copy : step
        }
    }

    /// The tip to show now, if any. Later tips wait until they make sense: nothing to filter or copy before
    /// anything is labeled.
    static func visible(_ step: TipStep, hasPhotos: Bool, labeledCount: Int) -> Tip? {
        guard hasPhotos else { return nil }
        switch step {
        case .label: return .label
        case .filter: return labeledCount > 0 ? .filter : nil
        case .copy: return labeledCount > 0 ? .copy : nil
        case .done: return nil
        }
    }
}

/// The app's copy of the tips' state.
@Observable
final class TipGuide {
    static let shared = TipGuide()

    private static let key = "tipStep"
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var step: TipStep

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        step = TipStep(rawValue: defaults.integer(forKey: Self.key)) ?? .done
    }

    func handle(_ event: TipEvent) {
        let new = TipRules.next(step, event)
        guard new != step else { return }
        step = new
        defaults.set(new.rawValue, forKey: Self.key)
    }
}
