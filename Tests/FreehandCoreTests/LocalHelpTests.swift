import XCTest
@testable import FreehandCore

final class LocalHelpTests: XCTestCase {
    typealias C = LocalClient
    let ui = """
    e12 Button "Save" at 301,411
    e62 PopUpButton "Plan" = Personal at 345,322
    e63 CheckBox "Send me the newsletter" = 0 at 354,353
    e64 TextField "Full name" at 360,248
    e65 TextField "Address and search bar" = a.example at 700,130
    """
    func testOnlyGemmaGetsHelp() {
        for m in ["inkling-2-mini", "holo4-35b-a3b", "anything"] { XCTAssertEqual(LocalProfile.named(m).help, LocalHelp(), m) }
        var qwen = LocalHelp(); qwen.notice = true; qwen.retryTemperature = 0.6 // Qwen4 gets these two and nothing else
        XCTAssertEqual(LocalProfile.named("qwen4-35b-a3b").help, qwen)
        XCTAssertEqual(LocalProfile.named("gemma-4-26b-a4b").help, .gemma)
        XCTAssertFalse(LocalProfile.named("gemma-4-26b-a4b").pixels)
    }
    func testReadsControls() {
        let c = C.controls(ui)
        XCTAssertEqual(c.count, 5); XCTAssertEqual(c[1].value, "Personal"); XCTAssertEqual(c[0].x, 301); XCTAssertEqual(c[3].value, "")
    }
    func testKeys() {
        XCTAssertEqual(C.fixedKeys("command space"), "command+space"); XCTAssertEqual(C.fixedKeys("cmd+shift+t"), "cmd+shift+t"); XCTAssertEqual(C.fixedKeys("nonsense here"), "nonsense here")
    }
    func testSetValueOnSwitchesPressesOnlyWhenNeeded() {
        let box = C.controls(ui)[2]
        XCTAssertEqual(C.setting(["type": "set_value", "element": "e63", "text": "on"], box).first?["type"] as? String, "press")
        XCTAssertEqual(C.setting(["type": "set_value", "element": "e63", "text": "off"], box).first?["type"] as? String, "wait")
    }
    func testMenuOption() {
        let items = C.controls("e1 MenuItem \"Personal\" at 1,1\ne2 MenuItem \"Team\" at 1,2\ne3 MenuItem \"Business\" at 1,3")
        XCTAssertEqual(C.option("Business plan", items)?.id, "e3"); XCTAssertEqual(C.option("team", items)?.id, "e2"); XCTAssertNil(C.option("Gold", items))
    }
    func testReturnIsHeldBackOnlyForPlainDictation() {
        XCTAssertTrue(C.onlyDictated("fix the login test", "go to the second session and type, fix the login test"))
        XCTAssertFalse(C.onlyDictated("fix the login test", "type fix the login test and send it")); XCTAssertFalse(C.onlyDictated("cats", "search for cats"))
        XCTAssertFalse(C.onlyDictated("something else", "type fix the login test"))
    }
    func testFormReviewAndCommitButtons() {
        let all = C.controls(ui)
        XCTAssertEqual(C.form(all), "e62 Plan: Personal\ne63 Send me the newsletter: off\ne64 Full name: (empty)")
        XCTAssertEqual(C.committing(["type": "press", "element": "e12"], all[0], all)?.id, "e12"); XCTAssertEqual(C.committing(["type": "click", "x": 303, "y": 409], nil, all)?.id, "e12")
        XCTAssertNil(C.committing(["type": "press", "element": "e62"], all[1], all))
    }
    func testNamedTarget() {
        let two = C.controls("e1 Button \"Ship\" at 100,100\ne2 Button \"Ship\" at 100,140\ne3 Row \"Language\" at 400,276")
        XCTAssertEqual(C.named("the Language row", two, near: (396, 298))?.id, "e3"); XCTAssertEqual(C.named("Ship", two, near: (101, 103))?.id, "e1")
        XCTAssertNil(C.named("Ship", two, near: (100, 120)), "halfway between two equal names is a guess"); XCTAssertEqual(C.named("e2", two, near: (0, 0))?.id, "e2")
    }
    func testOnlyTheNewestControlListIsKept() {
        let h = ["a", "b"].map { C.adding("\n<controls>\n\($0)\n</controls>", to: C.user($0, "data:")) }, l = C.latestControls(h)
        XCTAssertEqual((l[0]["content"] as! [[String: Any]]).count, 3); XCTAssertEqual((l[1]["content"] as! [[String: Any]]).count, 4)
    }
    func testMisplacedText() {
        var f: Set<String> = []
        XCTAssertNil(C.misplaced("1. set_value: ok -> TextField \"Subject\" in Mail", filled: &f)); XCTAssertNotNil(C.misplaced("1. type: ok -> TextField \"Subject\" in Mail", filled: &f))
    }
}
