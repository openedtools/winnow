import XCTest
@testable import Winnow

/// Runs the cases in `Tests/SharedFixtures`, which the Windows tests run too (SharedFixtureTests.cs), so the two
/// apps read and write sidecars by the same rules.
final class SharedFixtureTests: TempDirTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("SharedFixtures")

    private func json(_ path: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(contentsOf: Self.root.appendingPathComponent(path)), options: .fragmentsAllowed)
    }

    private static func label(_ name: Any?) -> ColorLabel? {
        guard let name = name as? String else { return nil }
        return ColorLabel.allCases.first { $0.xmpName.lowercased() == name }
    }

    func testLabelNames() throws {
        let cases = try XCTUnwrap(json("labels.json") as? [String: Any])
        for (raw, expected) in cases {
            XCTAssertEqual(ColorLabel(xmpName: raw), Self.label(expected), "label name \"\(raw)\"")
        }
    }

    func testReadingSidecars() throws {
        let cases = try XCTUnwrap(json("xmp/read/cases.json") as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let file = try XCTUnwrap(c["file"] as? String)
            let values = try XCTUnwrap(XMPSidecar.read(Self.root.appendingPathComponent("xmp/read/\(file)")), file)
            XCTAssertEqual(values.label, Self.label(c["label"]), "\(file): label")
            XCTAssertEqual(values.rating, c["rating"] as? Int, "\(file): rating")
        }
    }

    func testWritingSidecars() throws {
        let cases = try XCTUnwrap(json("xmp/write/cases.json") as? [[String: Any]])
        for (i, c) in cases.enumerated() {
            let name = c["name"] as? String ?? "case \(i)"
            let sidecar = dir.appendingPathComponent("photo\(i).xmp")
            switch c["start"] as? String {
            case nil: break
            case "@winnow-made-red": try XMPSidecar.write(to: sidecar, label: .red, rating: 0, rejected: false)
            case let file?: try FileManager.default.copyItem(at: Self.root.appendingPathComponent("xmp/write/\(file)"), to: sidecar)
            }

            try XMPSidecar.write(to: sidecar, label: Self.label(c["label"]),
                                 rating: c["rating"] as? Int ?? 0, rejected: c["rejected"] as? Bool ?? false)

            let exists = FileManager.default.fileExists(atPath: sidecar.path)
            XCTAssertEqual(exists, c["exists"] as? Bool, "\(name): file exists")
            guard exists else { continue }
            let values = XMPSidecar.read(sidecar)
            XCTAssertEqual(values?.label, Self.label(c["readLabel"]), "\(name): label")
            XCTAssertEqual(values?.rating, c["readRating"] as? Int, "\(name): rating")
            let text = try String(contentsOf: sidecar, encoding: .utf8)
            for kept in c["keeps"] as? [String] ?? [] { XCTAssertTrue(text.contains(kept), "\(name): kept \(kept)") }
        }
    }
}

// MARK: - First-run tips

extension SharedFixtureTests {
    private static func step(_ name: String) -> TipStep {
        ["label": .label, "filter": .filter, "copy": .copy, "done": .done][name]!
    }

    private static func event(_ text: String) -> TipEvent {
        if text.hasPrefix("labeled:") { return .labeled(total: Int(text.dropFirst(8))!) }
        return ["showedLabeledOnly": .showedLabeledOnly, "copied": .copied, "gotIt": .gotIt,
                "skip": .skip, "showAgain": .showAgain][text]!
    }

    func testTipRules() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("SharedFixtures/tips.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let next = try XCTUnwrap(root["next"] as? [[String: Any]])
        XCTAssertFalse(next.isEmpty)
        for c in next {
            let got = TipRules.next(Self.step(c["step"] as! String), Self.event(c["event"] as! String))
            XCTAssertEqual(got, Self.step(c["expect"] as! String), c["name"] as! String)
        }
        let visible = try XCTUnwrap(root["visible"] as? [[String: Any]])
        for c in visible {
            let got = TipRules.visible(Self.step(c["step"] as! String), hasPhotos: c["hasPhotos"] as! Bool,
                                       labeledCount: c["labeled"] as! Int)
            let want = (c["expect"] as? String).map { ["label": Tip.label, "filter": .filter, "copy": .copy][$0]! }
            XCTAssertEqual(got, want, c["name"] as! String)
        }
    }
}
