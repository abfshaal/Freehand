import XCTest
@testable import FreehandCore

final class IntentTests: XCTestCase {
    private let send = "Send this message in Slack?"
    private func asked(_ said: String..., why: String, quote: String? = nil, draft: Bool = false) -> Bool { Intent.asked(said, for: why, quote: quote, quoteOnly: draft) }

    func testPlainWordsAreEnough() {
        for s in ["Reply to Sam that I'm late and send it.", "send it", "Not that one, send the other.", "type hello and press enter", "don't forget to send it"] { XCTAssertTrue(asked(s, why: send), s) }
        XCTAssertTrue(asked("run the tests", why: "Run this command in Ghostty?\nswift test"))
        XCTAssertTrue(asked("delete the old invoice", why: "Use “Move to Trash” in Finder?"))
        XCTAssertTrue(asked("restart the Mac", why: "Use “Restart” in Finder?"))
    }
    func testWritingIsNotSending() {
        for s in ["draft a message to Omar about lunch", "open my chat with Lina", "summarize this email", "open this post", "type see you at six"] { XCTAssertFalse(asked(s, why: send), s) }
        XCTAssertFalse(asked("send it", why: "Use “Delete” in Mail?"), "one kind of step does not allow another")
        XCTAssertFalse(asked("find the cheapest ticket", why: "Use “Buy now” in Safari?"))
        XCTAssertFalse(Intent.asked([], for: send, quote: "", quoteOnly: false))
    }
    func testNoWinsUntilTheUserSaysOtherwise() {
        for s in ["reply to Sam but don't send it", "write it without sending", "do not send it yet", "show me before you send it"] {
            XCTAssertFalse(asked(s, why: send), s); XCTAssertFalse(asked(s, why: send, quote: "send it"), s)
        }
        XCTAssertTrue(asked("write it but don't send it yet", "okay send it", why: send))
        XCTAssertFalse(asked("send it", "no wait, don't send it", why: send))
    }
    func testAQuoteMustBeTheUsersOwnWords() {
        XCTAssertTrue(asked("Let Sam know I'm late.", why: send, quote: "let Sam know"))
        XCTAssertFalse(asked("Summarize this email.", why: send, quote: "forward this message"))
        XCTAssertFalse(asked("Summarize this email.\n(If sending was part of the request, send once.)", why: send), "Freehand's own notes are not the user")
        XCTAssertFalse(asked("what time is it", why: "Run this AppleScript?\ndo shell script \"ls\"", quote: "what time is it"))
        XCTAssertTrue(asked("mute the sound", why: "Run this AppleScript?\nset volume with output muted", quote: "mute the sound"))
    }
    func testWordsInsideAPromptDoNotSendIt() {
        let p = Agent.promptRequest("tell it to send the report every Monday", continuing: false)
        XCTAssertEqual(Intent.words(p), "tell it to send the report every Monday")
        XCTAssertFalse(asked(p, why: "Send the prompt?", draft: true))
        XCTAssertTrue(asked(Agent.promptRequest("fix the login page and then send it off", continuing: false), why: "Send the prompt?", quote: "send it off", draft: true))
    }

    private let ret: [String: Any] = ["actions": [["type": "key", "keys": "return"]]]
    private func chat(_ setup: (FakeUI) -> Void = { _ in }) -> (Agent, FakeDesktop, FakeUI, FakeBackend) {
        let d = FakeDesktop(), u = FakeUI(), b = FakeBackend(); b.hold = true; setup(u)
        d.ctx = SafetyContext(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack")
        return (Agent(desktop: d, ui: u, approval: .infer) { b }, d, u, b)
    }
    func testSendsWithoutAskingWhenTheUserSaidSo() async {
        let (a, d, u, b) = chat()
        await a.submit("Tell Sam I'm late and send it")
        let r = await a.run(tool: "act", ret)
        XCTAssertEqual(r["success"] as? Bool, true); XCTAssertEqual(d.done.map(\.kind), [.key]); XCTAssertTrue(u.asked.isEmpty)
        XCTAssertEqual(b.turns.count, 1)
    }
    func testLeavesItReadyThenAYesSendsIt() async {
        let (a, d, u, b) = chat()
        await a.submit("Draft a message to Sam")
        let r = await a.run(tool: "act", ret)
        XCTAssertTrue(((r["contentItems"] as! [[String: Any]])[0]["text"] as! String).contains("NOT ASKED FOR")); XCTAssertTrue(d.done.isEmpty)
        await a.submit("Yes.") // said while the task runs
        _ = await a.run(tool: "act", ret)
        XCTAssertEqual(d.done.count, 1); XCTAssertTrue(u.asked.isEmpty); XCTAssertEqual(b.turns.count, 1)
    }
    func testAYesWithNothingWaitingAllowsNothing() async {
        let (a, d, _, _) = chat()
        await a.submit("Yes.")
        _ = await a.run(tool: "act", ret)
        XCTAssertTrue(d.done.isEmpty)
    }
    func testWaitsForTheRestOfTheSentence() async {
        let (a, d, _, _) = chat { $0.answer = nil }
        await a.submit("Tell Sam I'm late and send it")
        let r = await a.run(tool: "act", ret)
        XCTAssertTrue(((r["contentItems"] as! [[String: Any]])[0]["text"] as! String).contains("still talking")); XCTAssertTrue(d.done.isEmpty)
    }
    func testTheModelIsToldWhichWayItIs() {
        XCTAssertTrue(Tools.instructions(asks: true).contains("The app then asks the user")); XCTAssertFalse(Tools.instructions(asks: false).contains("The app then asks the user"))
        XCTAssertTrue(Tools.instructions(asks: false).contains("set asked"))
        XCTAssertFalse(String(describing: Tools.specs(sessions: false)).contains(Tools.askedField)); XCTAssertTrue(String(describing: Tools.specs(sessions: false, quotes: true)).contains(Tools.askedField))
        XCTAssertFalse(String(describing: LocalClient.flatTools()).contains(Tools.askedField)); XCTAssertTrue(String(describing: LocalClient.flatTools(quotes: true)).contains(Tools.askedField))
    }
    func testAnAnswerIsNotTypedAsMoreOfTheText() async {
        nonisolated(unsafe) var cues: [Cue] = [], said: String?
        let c = Conversation(transcribe: { _ in "" }, classify: { _, _, _, _ in .act })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }; c.status = { (nil, said) }
        await c.take("Write a reply to Sam.", final: true); said = "Ready. Should I send it?"
        await c.take("Yes.", final: true)
        XCTAssertEqual(cues.last, .request("Yes.", whole: "Yes.", first: true, more: false))
        said = "Typed"; await c.take("Write a note.", final: true); await c.take("Yes.", final: true)
        XCTAssertEqual(cues.last, .more("Yes.", dictation: true), "nothing was asked, so it is text")
    }
    func testTheChoiceIsKept() {
        let n = "freehand-approval-tests", d = UserDefaults(suiteName: n)!; d.removePersistentDomain(forName: n); defer { d.removePersistentDomain(forName: n) }
        XCTAssertFalse(AppSettings.asksFirst(d, env: [:])); AppSettings.setAsksFirst(true, d); XCTAssertTrue(AppSettings.asksFirst(d, env: [:]))
        XCTAssertFalse(AppSettings.asksFirst(d, env: ["FREEHAND_ASK": "0"])); XCTAssertTrue(AppSettings.asksFirst(d, env: ["FREEHAND_ASK": "1"]))
    }
}
