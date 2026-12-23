import XCTest
import AppKit
@testable import FreehandMac

final class PictureTests: XCTestCase {
    func testOnlyAPictureCountsAsOne() {
        let p = NSPasteboard(name: .init("freehand-test-\(UUID().uuidString)")); defer { p.releaseGlobally() }
        p.clearContents(); p.setData(Data([1]), forType: .png); XCTAssertTrue(MacDesktop.onlyPicture(p))
        p.setString("text", forType: .string); XCTAssertFalse(MacDesktop.onlyPicture(p), "copied from a page: the text is what a terminal can take")
        p.clearContents(); p.setString("text", forType: .string); XCTAssertFalse(MacDesktop.onlyPicture(p))
        p.clearContents(); XCTAssertFalse(MacDesktop.onlyPicture(p))
    }
    func testTheAreaIsCutOutInPixelsAndKeptOnScreen() {
        let d = CGRect(x: 0, y: 0, width: 1000, height: 500)
        XCTAssertEqual(Screen.pixels(CGRect(x: 10, y: 20, width: 100, height: 50), on: d, scale: 2), CGRect(x: 20, y: 40, width: 200, height: 100))
        XCTAssertEqual(Screen.pixels(CGRect(x: 900, y: -50, width: 300, height: 100), on: d, scale: 2), CGRect(x: 1800, y: 0, width: 200, height: 100))
        XCTAssertNil(Screen.pixels(CGRect(x: 1200, y: 0, width: 10, height: 10), on: d, scale: 2))
    }
}
