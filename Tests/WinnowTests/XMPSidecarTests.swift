import XCTest
@testable import Winnow

final class XMPSidecarTests: TempDirTestCase {

    func testCreatesSidecarWithLabelAndRating() throws {
        let xmp = dir.appendingPathComponent("A.xmp")
        try XMPSidecar.write(to: xmp, label: .red, rating: 3, rejected: false)

        let values = try XCTUnwrap(XMPSidecar.read(xmp))
        XCTAssertEqual(values.label, .red)
        XCTAssertEqual(values.rating, 3)
        // Must be well-formed XML so Lightroom / Bridge accept it.
        XCTAssertNotNil(try? XMLDocument(contentsOf: xmp, options: []))
    }

    func testRejectedIsWrittenAsMinusOne() throws {
        let xmp = dir.appendingPathComponent("A.xmp")
        try XMPSidecar.write(to: xmp, label: nil, rating: 4, rejected: true)
        XCTAssertEqual(XMPSidecar.read(xmp)?.rating, -1)
    }

    func testNothingToWriteCreatesNoFile() throws {
        let xmp = dir.appendingPathComponent("A.xmp")
        try XMPSidecar.write(to: xmp, label: nil, rating: 0, rejected: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: xmp.path))
    }

    func testClearingEverythingRemovesOurOwnSidecar() throws {
        let xmp = dir.appendingPathComponent("A.xmp")
        try XMPSidecar.write(to: xmp, label: .blue, rating: 0, rejected: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: xmp.path))
        try XMPSidecar.write(to: xmp, label: nil, rating: 0, rejected: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: xmp.path), "an empty Winnow-made sidecar is just clutter")
    }

    /// The important one: sidecars written by Lightroom carry develop settings. Never lose them.
    func testEditsExistingLightroomSidecarWithoutClobberingIt() throws {
        let lightroom = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           xmp:Rating="2"
           crs:Exposure2012="+0.65"
           crs:Contrast2012="+12">
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        let xmp = try write("L.xmp", lightroom)

        try XMPSidecar.write(to: xmp, label: .green, rating: 5, rejected: false)

        let text = try String(contentsOf: xmp, encoding: .utf8)
        XCTAssertTrue(text.contains("crs:Exposure2012=\"+0.65\""), "develop settings must survive")
        XCTAssertTrue(text.contains("crs:Contrast2012=\"+12\""))
        XCTAssertTrue(text.contains("xmp:Rating=\"5\""))
        XCTAssertFalse(text.contains("xmp:Rating=\"2\""))
        XCTAssertEqual(XMPSidecar.read(xmp)?.label, .green)
        XCTAssertNotNil(try? XMLDocument(contentsOf: xmp, options: []))

        // Clearing the label removes only the label; the file (not ours) stays.
        try XMPSidecar.write(to: xmp, label: nil, rating: 5, rejected: false)
        XCTAssertNil(XMPSidecar.read(xmp)?.label)
        XCTAssertTrue(try String(contentsOf: xmp, encoding: .utf8).contains("crs:Exposure2012"))
    }

    func testHandlesElementFormLabels() throws {
        let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Label>Yellow</xmp:Label></rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """
        let xmp = try write("E.xmp", xml)
        XCTAssertEqual(XMPSidecar.read(xmp)?.label, .yellow)
        try XMPSidecar.write(to: xmp, label: .purple, rating: 0, rejected: false)
        XCTAssertEqual(XMPSidecar.read(xmp)?.label, .purple)
        XCTAssertFalse(try String(contentsOf: xmp, encoding: .utf8).contains("Yellow"))
    }

    func testBridgeLabelNamesMap() {
        XCTAssertEqual(ColorLabel(xmpName: "Select"), .red)
        XCTAssertEqual(ColorLabel(xmpName: "Approved"), .green)
        XCTAssertEqual(ColorLabel(xmpName: "  review "), .blue)
        XCTAssertNil(ColorLabel(xmpName: "nonsense"))
    }

    func testDefaultSidecarPath() {
        let url = XMPSidecar.url(for: URL(fileURLWithPath: "/Volumes/Card/DCIM/DSC0001.ARW"))
        XCTAssertEqual(url.path, "/Volumes/Card/DCIM/DSC0001.xmp")
    }
}
