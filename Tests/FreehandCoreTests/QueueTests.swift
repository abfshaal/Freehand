import XCTest
@testable import FreehandCore

final class QueueTests: XCTestCase {
    func testAPlainNextStepWaits() {
        for (after, s) in [("Open the notes.", "Open the calendar."), ("Write to Sam that I am late.", "Go ahead and send it."), ("Open the browser.", "Uh, search for the word tides."), ("Send it.", "and then click next."),
                           ("Open the budget.", "I want us to switch to the first tab."), ("Go to the first tab.", "On the left pane I want you to tell it to run the tests."), ("Fix the title.", "After you finish that, I want you to close the window."), ("Open the page.", "Refresh.")] {
            XCTAssertTrue(Turn.isNext(s, after: after), s)
        }
    }
    func testWhatBelongsToTheRunningTaskDoesNotWait() {
        for (after, s) in [("Open the calendar.", "No, the notes."), ("Open the calendar.", "Open the notes instead."), ("Open the calendar.", "Just go to the notes."), ("Open the March budget.", "The budget for May, not a new one."), ("Type hello.", "Don't write that."),
                           ("Send the following message.", "Open the window, it is hot."), ("Send the following prompt", "Run the tests and tell me what failed."), ("Open the notes.", "That's nice."), ("Open the notes.", "Do you see it?"), ("Play a song by", "Adele."),
                           ("Open the notes.", "Stop what you are doing and open the calendar."), ("Go to the second tab.", "go second tab, the second one")] {
            XCTAssertFalse(Turn.isNext(s, after: after), s)
        }
    }
    func testNothingOvertakesWhatIsWaiting() {
        XCTAssertTrue(Turn.isNext("After that I want you to open the calendar.", after: "Then I want you to send that prompt."))
        for s in ["Send that prompt.", "Send the message", "Go ahead and send my message."] { XCTAssertFalse(Turn.awaitsText(s), s); XCTAssertTrue(Turn.isNext("Open the browser.", after: s), s) }
        for s in ["Send the following prompt.", "Write this message", "Start a new prompt", "Send a message saying"] { XCTAssertTrue(Turn.awaitsText(s), s) }
    }
    func testTasksRunInOrder() {
        var q = TaskQueue()
        q.add("Open the notes"); q.add("click on Monday")
        XCTAssertEqual(q.next(after: "Done.")?.words, "Open the notes"); XCTAssertEqual(q.items.map(\.words), ["click on Monday"])
        XCTAssertEqual(q.next(after: "Done.")?.words, "click on Monday"); XCTAssertNil(q.next(after: "Done.")); XCTAssertFalse(q.isPaused)
    }
    func testAGrowingPhraseStaysOneTask() {
        var q = TaskQueue()
        q.add("Write to Sam", open: true); q.extend("Write to Sam that I am late.", replacing: true); q.extend("Start without me.")
        XCTAssertEqual(q.items.map(\.words), ["Write to Sam that I am late. Start without me."]); XCTAssertFalse(q.items[0].open)
    }
    func testAQuestionOrAFailureHoldsTheRestUp() {
        for (reply, failed) in [("Which Sam do you mean?", false), ("I couldn't find that chat.", false), ("I can’t change that setting.", false), ("There is no session called blue.", false), ("", true)] {
            var q = TaskQueue(); q.add("Send it to Sam")
            XCTAssertNil(q.next(after: reply, failed: failed), reply); XCTAssertTrue(q.isPaused); XCTAssertEqual(q.items.count, 1)
            q.release(); XCTAssertEqual(q.next(after: "Done.")?.words, "Send it to Sam"); XCTAssertFalse(q.isPaused)
        }
        var q = TaskQueue(); q.add("Go ahead and send it.")
        XCTAssertNotNil(q.next(after: "Ready. Should I send it?"), "the answer was given already")
    }

    private func talk(_ label: @escaping (String) -> Heard = { _ in .act }, doing: String? = nil) -> (Conversation, () -> [Cue]) {
        final class Box: @unchecked Sendable { var cues: [Cue] = [] }
        let box = Box(), c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, partial in partial ? .wait : label(t) })
        c.patience = 0.2; c.status = { (doing, nil) }
        c.onCue = { if case .caption = $0 { return }; box.cues.append($0) }
        return (c, { box.cues })
    }
    private func words(_ cues: [Cue]) -> [String] { cues.compactMap { if case .request(_, let w, _, _) = $0 { return w }; return nil } }
    func testHalfAMessageIsNotSent() async {
        for doing in [nil, "Open the chat"] {
            let (c, cues) = talk(doing: doing)
            await c.take("Send the following message. We moved", final: true)
            XCTAssertTrue(words(cues()).isEmpty, "\(cues())")
            await c.take("the meeting to noon.", final: true); await c.finish()
            XCTAssertEqual(words(cues()), ["Send the following message. We moved the meeting to noon."])
        }
    }
    func testAnUnfinishedMessageIsHandedOverWhenNothingFollows() async throws {
        let (c, cues) = talk()
        await c.take("Send the following message. We moved", final: true)
        try await Task.sleep(for: .milliseconds(1800)); await c.finish()
        XCTAssertEqual(words(cues()), ["Send the following message. We moved"])
    }
    func testTheRestIsWaitedForWhileTheUserSpeaks() async throws {
        let speaking = StopFlag(), (c, cues) = talk(); c.talking = { speaking.isSet }
        speaking.set(); await c.take("Send the following message. We moved", final: true)
        try await Task.sleep(for: .milliseconds(1600)); XCTAssertTrue(words(cues()).isEmpty)
        speaking.clear(); await c.take("the meeting to noon.", final: true)
        try await Task.sleep(for: .milliseconds(1600)); await c.finish()
        XCTAssertEqual(words(cues()), ["Send the following message. We moved the meeting to noon."])
    }
    func testGoOnOnlyMeansTheQueueWhenSomethingWaits() async {
        let (c, cues) = talk(); c.waiting = { true }
        await c.take("Go on.", final: true); XCTAssertEqual(cues(), [.goOn])
        c.waiting = { false }; await c.take("Continue.", final: true); XCTAssertEqual(cues().filter { $0 == .goOn }.count, 1)
    }
    func testWordsThatAreDroppedAreReported() async {
        final class Box: @unchecked Sendable { var s: [String] = [] }
        let box = Box(), (c, _) = talk({ _ in .ignore }, doing: "Open the chat")
        c.onDropped = { box.s.append($0) }
        await c.take("dinner is on the table", final: true)
        XCTAssertEqual(box.s, ["dinner is on the table"])
    }

    func testAskingToSendIsNeverTextToType() async {
        for s in ["So now go ahead and send it.", "Go ahead and send.", "Send it.", "Okay, press enter.", "Now send the prompt please.", "send it to him"] { XCTAssertTrue(Gate.isSend(s), s) }
        for s in ["Go ahead and send it once the tests pass.", "Send it to the printer in the hall.", "and then run the tests", "sending it"] { XCTAssertFalse(Gate.isSend(s), s) }
        let c = Conversation(transcribe: { _ in "" }, classify: { _, _, _, partial in partial ? .wait : .act }, follow: { _, _, _ in .more })
        final class Box: @unchecked Sendable { var cues: [Cue] = [] }
        let box = Box(); c.onCue = { if case .caption = $0 { return }; box.cues.append($0) }; c.status = { ("typing", nil) }
        await c.take("Type the following prompt. Check the login page for mistakes.", final: true)
        await c.take("Please run the tests first.", final: true); await c.take("So now go ahead and send it.", final: true)
        guard case .more? = box.cues.dropLast().last else { return XCTFail("\(box.cues)") }
        guard case .request(_, "So now go ahead and send it.", true, _)? = box.cues.last else { return XCTFail("\(box.cues)") }
        let ret: [String: Any] = ["actions": [["type": "key", "keys": "return"]]], on = "\n(The user went on after a pause. …)"
        XCTAssertFalse(LocalClient.sendsTooEarly(ret, ["So now go ahead and send it." + on])); XCTAssertTrue(LocalClient.sendsTooEarly(ret, ["Please run the tests first." + on]))
    }
    func testReturnIsHeldBackAfterTypingWasCutShort() async {
        let d = FakeDesktop(), b = FakeBackend(); b.hold = true
        d.ctx = SafetyContext(bundleID: "com.example.notes", appName: "Notes")
        let a = Agent(desktop: d, ui: FakeUI(), approval: .infer) { b }
        await a.submit("Type hello there and press return")
        d.onPreview = { d.onPreview = nil; await a.submit("and do it quickly") } // the user speaks as the typing begins
        let cut = await a.run(tool: "act", ["actions": [["type": "type", "text": "hello there"]]])
        XCTAssertEqual(cut["success"] as? Bool, false); XCTAssertTrue(d.done.isEmpty)
        let ret: [String: Any] = ["actions": [["type": "key", "keys": "return"]]]
        let r = await a.run(tool: "act", ret)
        XCTAssertTrue(((r["contentItems"] as! [[String: Any]])[0]["text"] as! String).contains("did not go in")); XCTAssertTrue(d.done.isEmpty)
        _ = await a.run(tool: "act", ["actions": [["type": "type", "text": "hello there"]]]); _ = await a.run(tool: "act", ret)
        XCTAssertEqual(d.done.map(\.kind), [.type, .key])
    }
}
