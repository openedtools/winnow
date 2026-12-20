import XCTest
@testable import Winnow

final class TipGuideTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        suite = "winnow-tips-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testANewUserStartsAtTheFirstTip() {
        XCTAssertEqual(TipGuide(defaults: defaults).step, .label)
    }

    func testTheStepSurvivesAQuit() {
        let guide = TipGuide(defaults: defaults)
        guide.handle(.gotIt)
        guide.handle(.gotIt)
        XCTAssertEqual(TipGuide(defaults: defaults).step, .copy)
    }

    func testSkippedTipsStaySkipped() {
        TipGuide(defaults: defaults).handle(.skip)
        let later = TipGuide(defaults: defaults)
        XCTAssertEqual(later.step, .done)
        XCTAssertNil(TipRules.visible(later.step, hasPhotos: true, labeledCount: 10))
    }

    func testAStepFromANewerVersionCountsAsDone() {
        defaults.set(42, forKey: "tipStep")
        XCTAssertEqual(TipGuide(defaults: defaults).step, .done)
    }
}
