import XCTest
@testable import FreehandCore

final class ScreenshotTests: XCTestCase {
    func testTheSystemShortcutBecomesACopiedPicture() throws {
        for k in ["cmd+shift+3", "shift+cmd+3", "ctrl+cmd+shift+3", "⇧⌘3"] {
            let a = try Action.parse(["type": "key", "keys": k]); XCTAssertEqual(a.kind, .screenshot, k); XCTAssertNil(a.op); XCTAssertNil(a.keys)
        }
        XCTAssertEqual(try Action.parse(["type": "key", "keys": "cmd+3"]).kind, .key)
        XCTAssertEqual(try Action.parse(["type": "key", "keys": "cmd+shift+t"]).kind, .key)
        XCTAssertEqual(try Action.parse(["type": "key", "keys": "cmd+shift+3", "risk": "send"]).risk, "send", "the model's own warning is kept")
    }
    func testShortcutsThatWaitForAPersonAreRefusedWithTheWayToDoIt() {
        for k in ["cmd+shift+4", "cmd+shift+5", "ctrl+cmd+shift+4"] {
            XCTAssertThrowsError(try Action.parse(["type": "key", "keys": k])) { XCTAssertTrue("\($0)".contains("Use screenshot instead")) }
        }
    }
    func testAnAreaIsGivenWholeOrNotAtAll() throws {
        XCTAssertNoThrow(try Action.parse(["type": "screenshot"])); XCTAssertNoThrow(try Action.parse(["type": "screenshot", "op": "window"]))
        XCTAssertEqual(try Action.parse(["type": "screenshot", "x": 1, "y": 2, "width": 30, "height": 40]).width, 30)
        XCTAssertThrowsError(try Action.parse(["type": "screenshot", "x": 1, "y": 2]))
    }
    func testNoPictureOfAPasswordManager() {
        let c = SafetyContext(bundleID: "com.apple.Passwords", appName: "Passwords")
        guard case .block = Safety.assess(Action(.screenshot), c) else { return XCTFail() }
        XCTAssertEqual(Safety.assess(Action(.screenshot), SafetyContext(bundleID: "com.google.Chrome", appName: "Chrome")), .allow)
    }
    func testLocalModelsAreOfferedItAndTheirAreaIsScaled() {
        XCTAssertTrue(LocalClient.flatTools().contains { ($0["function"] as? [String: Any])?["name"] as? String == "screenshot" })
        let g = LocalClient.grouped([("1", "save_screenshot", [:]), ("2", "screenshot", ["op": "window"])])
        XCTAssertEqual((g[0].args["actions"] as! [[String: Any]]).map { "\($0["type"]!) \($0["op"]!)" }, ["screenshot file", "screenshot window"])
        let c = LocalClient(url: URL(string: "http://localhost")!) { CGSize(width: 2000, height: 1000) }
        let d = c.toPixels(["actions": [["type": "screenshot", "x": 100, "y": 100, "width": 500, "height": 500]]]) as! [String: Any]
        let a = (d["actions"] as! [[String: Any]])[0]
        XCTAssertEqual(a["width"] as? Double, 1000); XCTAssertEqual(a["height"] as? Double, 500)
    }
}
