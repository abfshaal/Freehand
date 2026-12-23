import XCTest
@testable import FreehandCore

final class FakeDesktop: Desktop, @unchecked Sendable {
    var ctx = SafetyContext(bundleID: "com.example.app", appName: "Example")
    var done: [Action] = []; var stopAfter: Int?; var failOn: Action.Kind?
    func context(for a: Action) async -> SafetyContext { ctx }
    var onPreview: (() async -> Void)?
    func previewAction(_ a: Action, stop: StopFlag) async throws { await onPreview?() }
    func perform(_ a: Action, stop: StopFlag) async throws -> String {
        if stop.isSet { throw Stopped() }
        if a.kind == failOn { throw CodexError(message: "boom") }
        done.append(a); if done.count == stopAfter { stop.set() }; return "ok"
    }
    var briefWaits = 0
    var duringSettle: (() -> Void)?
    func settle(brief: Bool) async { if brief { briefWaits += 1; duringSettle?() } }
    var order: [String] = []
    func cursorToEnd() async { order = done.map(\.kind.rawValue) + ["end"] }
    var changedTarget: String?
    func preview() async throws -> Data { Data([9]) }
    func changeSinceScreenshot(for a: Action) async -> String? { changedTarget }
    func screenshot(region: CGRect?) async throws -> Data {
        defer { if region == nil { changedTarget = nil } }
        return Data([changedTarget == nil ? 1 : 2])
    }
    var sceneInfo: Scene?, controls = "e1 button"
    func scene() async -> Scene? { sceneInfo }
    func readUI(query: String?) async -> String { controls }
    func situation() async -> String { "" }
    var at = Place()
    func place() async -> Place { at }
}
final class FakeUI: AgentUI, @unchecked Sendable {
    var answer: Bool? = false; var asked: [String] = []
    func show(_ event: AgentEvent) {}
    var onConfirm: (() async -> Void)?
    func confirm(_ reason: String) async -> Bool? { asked.append(reason); await onConfirm?(); return answer }
    func finished() async -> Bool { answer != nil }
}

/// Answers every request at once, reporting a conversation of the given size.
final class FakeBackend: Backend, @unchecked Sendable {
    var onNotification: ((String, [String: Any]) -> Void)?, onToolCall: (([String: Any], @escaping ([String: Any]) -> Void) -> Void)?, onExit: ((String) -> Void)?
    var hold = false, primes = false
    var size = 0, threads = 0, turns: [(thread: String, text: String)] = [], offered = ""
    func start(cwd: URL) async throws {}
    func terminate() {}
    func request(_ method: String, _ p: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "thread/start": threads += 1; offered = String(describing: p["dynamicTools"] ?? ""); return ["thread": ["id": "t\(threads)"]]
        case "turn/start":
            let t = p["threadId"] as! String, id = "u\(turns.count)"
            turns.append((t, (p["input"] as! [[String: Any]])[0]["text"] as! String))
            if hold { return ["turn": ["id": id]] }
            Task { [self] in
                try? await Task.sleep(for: .milliseconds(20))
                await withCheckedContinuation { c in onToolCall?(["threadId": t, "turnId": id, "tool": "act", "arguments": ["actions": [["type": "type", "text": "typed \(id)"]]]]) { _ in c.resume() } }
                onNotification?("thread/tokenUsage/updated", ["threadId": t, "tokenUsage": ["last": ["inputTokens": size]]])
                onNotification?("item/completed", ["threadId": t, "item": ["type": "agentMessage", "text": "reply \(id)"]])
                onNotification?("turn/completed", ["threadId": t, "turn": ["id": id, "status": "completed"]])
            }
            return ["turn": ["id": id]]
        default: return [:]
        }
    }
}

private extension Verdict { var question: String { if case .confirm(let s) = self { return s }; return "" } }

final class CoreTests: XCTestCase {
    func act(_ d: [String: Any]) -> Action { try! Action.parse(d) }
    func isConfirm(_ v: Verdict) -> Bool { if case .confirm = v { return true }; return false }
    func isBlock(_ v: Verdict) -> Bool { if case .block = v { return true }; return false }

    func testKeyParsing() {
        XCTAssertEqual(KeyMap.parse("cmd+shift+T"), KeyChord(code: 17, flags: [.maskCommand, .maskShift], name: "t"))
        XCTAssertEqual(KeyMap.parse("Enter")?.code, 36)
        XCTAssertNil(KeyMap.parse("cmd+")); XCTAssertNil(KeyMap.parse("bogus+a")); XCTAssertNil(KeyMap.parse("nope"))
    }
    func testParseRejectsIncompleteActions() {
        XCTAssertThrowsError(try Action.parse(["type": "click", "x": 1]))
        XCTAssertThrowsError(try Action.parse(["type": "launch_missiles"]))
        XCTAssertThrowsError(try Action.parse(["type": "menu", "path": ["File"]]))
        XCTAssertEqual(act(["type": "click", "x": 1, "y": 2, "count": 9]).count, 3)
    }
    func testPictureFillsWholeBlocks() {
        for (w, h, iw, ih) in [(1728.0, 1117.0, 1720.0, 1120.0), (2560, 1440, 2560, 1440), (3840, 2160, 2560, 1440)] {
            let m = ScreenMap.fit(display: CGRect(x: 0, y: 0, width: w, height: h), maxWidth: 2560, grid: 40)
            XCTAssertEqual(m.image, CGSize(width: iw, height: ih))
            let p = m.toScreen(iw / 2, ih / 2); XCTAssertEqual(p.x, w / 2, accuracy: 0.01); XCTAssertEqual(p.y, h / 2, accuracy: 0.01)
        }
    }
    func testScreenMapping() {
        let m = ScreenMap.fit(display: CGRect(x: 100, y: 0, width: 1728, height: 1117), maxWidth: 1440)
        XCTAssertEqual(m.image, CGSize(width: 1440, height: 931))
        XCTAssertEqual(m.toScreen(720, 0), CGPoint(x: 964, y: 0))
        XCTAssertLessThan(m.toScreen(99999, 5).x, 1828)
        XCTAssertGreaterThanOrEqual(m.toScreen(-50, 5).x, 100)
        XCTAssertEqual(m.toImage(m.display).width, 1440, accuracy: 0.01)
    }
    func testConsequentialLabels() {
        for l in ["Send", "Delete 3 Items", "Buy Now", "Move to Trash", "Don't Save"] { XCTAssertTrue(Safety.isConsequential(l), l) }
        for l in ["Sender", "Postpone", "Save", "Display", "Next", ""] { XCTAssertFalse(Safety.isConsequential(l), l) }
    }
    func testSafetyRules() {
        let click = act(["type": "click", "x": 1, "y": 1]), ret = act(["type": "key", "keys": "return"])
        XCTAssertEqual(Safety.assess(click, SafetyContext(targetLabel: "Next", targetRole: "AXButton")), .allow)
        XCTAssertTrue(isConfirm(Safety.assess(click, SafetyContext(targetLabel: "Send", targetRole: "AXButton"))))
        XCTAssertTrue(isConfirm(Safety.assess(act(["type": "click", "x": 1, "y": 1, "risk": "purchase"]), SafetyContext())))
        XCTAssertTrue(isConfirm(Safety.assess(ret, SafetyContext(bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp"))))
        XCTAssertTrue(isConfirm(Safety.assess(ret, SafetyContext(bundleID: "com.mitchellh.ghostty"))))
        XCTAssertEqual(Safety.assess(ret, SafetyContext(bundleID: "com.apple.Safari")), .allow)
        XCTAssertTrue(isBlock(Safety.assess(act(["type": "type", "text": "x"]), SafetyContext(secureField: true))))
        XCTAssertTrue(isBlock(Safety.assess(click, SafetyContext(bundleID: "com.apple.Passwords"))))
        XCTAssertTrue(isConfirm(Safety.assess(act(["type": "applescript", "text": "beep"]), SafetyContext())))
        XCTAssertTrue(isConfirm(Safety.assess(act(["type": "open_url", "text": "ssh://x"]), SafetyContext())))
        XCTAssertEqual(Safety.assess(act(["type": "open_url", "text": "https://x.com"]), SafetyContext()), .allow)
        XCTAssertTrue(isConfirm(Safety.assess(act(["type": "menu", "path": ["File", "Move to Trash"]]), SafetyContext())))
    }
    func testDeclineStopsBatchAndLaterConfirmations() async {
        let d = FakeDesktop(), u = FakeUI(), a = Agent(desktop: d, ui: u)
        let batch: [String: Any] = ["actions": [["type": "wait"], ["type": "key", "keys": "cmd+delete"], ["type": "say", "text": "x"]]]
        let r = await a.run(tool: "act", batch)
        XCTAssertEqual(r["success"] as? Bool, false); XCTAssertEqual(d.done.map(\.kind), [.wait])
        _ = await a.run(tool: "act", batch)
        XCTAssertEqual(u.asked.count, 1, "must not nag after a decline")
    }
    func testDirectCorrectionReplacesClickInsteadOfExecutingBoth() async {
        let d = FakeDesktop(), b = FakeBackend()
        d.sceneInfo = Scene(); b.hold = true
        let agent = Agent(desktop: d, ui: FakeUI()) { b }
        d.controls = "e1 Button \"Details\" at 30,60\ne2 Button \"Help\" at 70,60"
        d.onPreview = { d.onPreview = nil; await agent.submit("Click Help") }
        await agent.submit("Click Details")
        XCTAssertEqual(d.done.map(\.x), [70]); XCTAssertTrue(b.turns.isEmpty)
    }
    func testDirectAccessibilityTargetMustStillBeUniqueAndInPlace() async {
        let d = FakeDesktop(), b = FakeBackend()
        b.hold = true; d.sceneInfo = Scene()
        let agent = Agent(desktop: d, ui: FakeUI()) { b }
        d.controls = "e1 Button \"Details\" at 30,60"
        await agent.submit("Click Details")
        XCTAssertEqual(d.done.map(\.x), [30]); XCTAssertTrue(b.turns.isEmpty)
        d.onPreview = { d.controls = "e1 Button \"Details\" at 90,60" }
        await agent.submit("Click Details")
        XCTAssertEqual(d.done.count, 1, "never click the old location")
        XCTAssertEqual(b.turns.count, 1, "request a visual plan")
    }
    func testTargetChangesDuringPointerPreview() async {
        let d = FakeDesktop(), agent = Agent(desktop: d, ui: FakeUI())
        d.onPreview = { d.changedTarget = "dialog appeared during pointer movement" }
        let r = await agent.run(tool: "act", ["actions": [["type": "click", "x": 10, "y": 20]]])
        XCTAssertEqual(r["success"] as? Bool, false)
        XCTAssertTrue(d.done.isEmpty)
    }
    func testCorrectionDuringPointerPreviewStopsInput() async {
        let d = FakeDesktop(), b = FakeBackend()
        b.hold = true
        let agent = Agent(desktop: d, ui: FakeUI()) { b }
        await agent.submit("Click the first link")
        d.onPreview = { await agent.submit("No, the second link") }
        _ = await agent.run(tool: "act", ["actions": [["type": "click", "x": 30, "y": 50]]])
        XCTAssertTrue(d.done.isEmpty)
        XCTAssertFalse(agent.stopFlag.isSet, "a revision isn't an emergency stop")
        d.onPreview = nil
        _ = await agent.run(tool: "act", ["actions": [["type": "click", "x": 30, "y": 80]]])
        XCTAssertEqual(d.done.map(\.y), [80])
    }
    func testCorrectionInvalidatesPendingBatch() async {
        let d = FakeDesktop(), ui = FakeUI(), b = FakeBackend()
        b.hold = true
        let agent = Agent(desktop: d, ui: ui) { b }
        await agent.submit("Delete the selected file")
        ui.answer = true
        ui.onConfirm = { await agent.submit("Actually keep it and show me the folder instead") }
        let result = await agent.run(tool: "act", ["actions": [["type": "key", "keys": "cmd+delete"], ["type": "key", "keys": "return"]]])
        XCTAssertEqual(result["success"] as? Bool, false)
        XCTAssertTrue(d.done.isEmpty)
    }
    func testApprovalDoesNotFollowAChangedTarget() async {
        let d = FakeDesktop(), ui = FakeUI(), agent = Agent(desktop: d, ui: ui)
        ui.answer = true
        ui.onConfirm = { d.ctx.targetLabel = "Another document" }
        let result = await agent.run(tool: "act", ["actions": [["type": "key", "keys": "cmd+delete"]]])
        XCTAssertEqual(result["success"] as? Bool, false)
        XCTAssertTrue(d.done.isEmpty)
    }
    func testApprovedBatchRuns() async {
        let d = FakeDesktop(), u = FakeUI(), a = Agent(desktop: d, ui: u); u.answer = true
        _ = await a.run(tool: "act", ["actions": [["type": "key", "keys": "cmd+delete"], ["type": "wait"]]])
        XCTAssertEqual(d.done.count, 2)
    }
    func testStopAndFailureHaltBatch() async {
        let d = FakeDesktop(); d.stopAfter = 1
        _ = await Agent(desktop: d, ui: FakeUI()).run(tool: "act", ["actions": [["type": "wait"], ["type": "wait"]]])
        XCTAssertEqual(d.done.count, 1)
        let f = FakeDesktop(); f.failOn = .say
        let r = await Agent(desktop: f, ui: FakeUI()).run(tool: "act", ["actions": [["type": "say", "text": "a"], ["type": "wait"]]])
        XCTAssertEqual(r["success"] as? Bool, false); XCTAssertTrue(f.done.isEmpty)
    }
    func testWaitsBetweenActionsAndReportsTargets() async {
        let d = FakeDesktop(); d.ctx.targetRole = "AXButton"; d.ctx.targetLabel = "Save"
        let r = await Agent(desktop: d, ui: FakeUI()).run(tool: "act", ["actions": [["type": "key", "keys": "down"], ["type": "click", "x": 1, "y": 1]]])
        XCTAssertEqual(d.briefWaits, 1)
        let text = (r["contentItems"] as! [[String: Any]])[0]["text"] as! String
        XCTAssertTrue(text.contains("2. click: ok -> Button \"Save\" in Example"), text)
    }
    func testSpeculativeCaptureCannotAdvanceModelReference() async throws {
        let d = FakeDesktop(), b = FakeBackend()
        b.primes = true
        let a = Agent(desktop: d, ui: FakeUI()) { b }
        try await a.warmUp()
        d.changedTarget = "a dialog appeared"
        await a.prepare()
        XCTAssertEqual(d.changedTarget, "a dialog appeared")
    }
    func testChangedTargetSkipsBatchAndReturnsFreshView() async {
        let d = FakeDesktop(), a = Agent(desktop: d, ui: FakeUI())
        _ = await a.run(tool: "look", [:])
        d.changedTarget = "the click target changed"
        let batch: [String: Any] = ["actions": [["type": "click", "x": 40, "y": 50], ["type": "type", "text": "hello"]]]
        let result = await a.run(tool: "act", batch)
        XCTAssertTrue(d.done.isEmpty)
        XCTAssertEqual(result["success"] as? Bool, false)
        let items = result["contentItems"] as! [[String: Any]]
        XCTAssertTrue((items[0]["text"] as! String).contains("the click target changed"))
        XCTAssertTrue((items[1]["imageUrl"] as! String).hasSuffix("Ag=="))
        _ = await a.run(tool: "act", batch)
        XCTAssertEqual(d.done.map(\.kind), [.click, .type])
    }
    func testFocusTheftBetweenClickAndType() async {
        let d = FakeDesktop(), agent = Agent(desktop: d, ui: FakeUI())
        d.duringSettle = { d.ctx.appName = "Unrelated window" }
        let result = await agent.run(tool: "act", ["actions": [["type": "click", "x": 20, "y": 50], ["type": "type", "text": "private"]]])
        XCTAssertEqual(result["success"] as? Bool, false)
        XCTAssertEqual(d.done.map(\.kind), [.click])
    }
    func testDoesNotTypeIntoAnAppThatJumpedInFront() async {
        let d = FakeDesktop(), a = Agent(desktop: d, ui: FakeUI())
        _ = await a.run(tool: "act", ["actions": [["type": "wait"]]])
        d.ctx.appName = "Other"
        _ = await a.run(tool: "act", ["actions": [["type": "type", "text": "hi"]]])
        XCTAssertEqual(d.done.map(\.kind), [.wait])
        _ = await a.run(tool: "act", ["actions": [["type": "type", "text": "hi"]]])
        XCTAssertEqual(d.done.count, 2, "fine once the model has seen the new app")
    }
    func testGateRulesNeverNeedTheModel() {
        XCTAssertEqual(Gate.rule("Stop!", working: true, asked: false), .stop)
        XCTAssertEqual(Gate.rule("Wait, wait, hold on.", working: true, asked: false), .stop)
        XCTAssertEqual(Gate.rule("Um…", working: false, asked: false), .ignore)
        XCTAssertEqual(Gate.rule("Yes.", working: false, asked: true), .act)
        XCTAssertNil(Gate.rule("stop the music in spotify", working: false, asked: false))
    }
    func testUnreachableGateIgnores() async {
        let r = await Gate(url: URL(string: "http://127.0.0.1:9")!).classify("open safari", doing: nil, assistantSaid: nil)
        XCTAssertEqual(r, .ignore)
    }
    /// Feeds growing transcripts the way live speech arrives; the fake classifier calls everything listed a request.
    private func hear(_ partials: [String], _ final: String, acts: Set<String>, doing: String? = nil) async -> (cues: [Cue], asked: [String]) {
        nonisolated(unsafe) var cues: [Cue] = [], asked: [String] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in asked.append(t); return acts.contains(t) ? .act : .ignore })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        c.status = { (doing, nil) }
        for p in partials { await c.take(p, final: false) }
        await c.take(final, final: true)
        return (cues, asked)
    }
    func testActsBeforeTheSentenceEnds() async {
        let r = await hear(["Open", "Open saf", "Open Safari", "Open Safari and", "Open Safari and go to", "Open Safari and go to Hacker News", "Open Safari and go to Hacker News"], "Open Safari and go to Hacker News.", acts: ["Open Safari", "go to Hacker News"])
        XCTAssertEqual(r.cues, [.request("Open Safari", whole: "Open Safari", first: true, more: true), .request("go to Hacker News", whole: "Open Safari and go to Hacker News", first: false, more: true)])
        XCTAssertFalse(r.asked.contains("Open saf"), "a half-heard word is never judged")
    }
    func testRestOfSentenceIsPassedOnOnce() async {
        let r = await hear(["Open Safari", "Open Safari settings", "Open Safari settings please"], "Open Safari settings please.", acts: ["Open Safari"])
        XCTAssertEqual(r.cues, [.request("Open Safari", whole: "Open Safari", first: true, more: true), .request("settings please.", whole: "Open Safari settings please.", first: false, more: false)])
        let p = await hear(["Open Safari", "Open Safari please"], "Open Safari please.", acts: ["Open Safari"])
        XCTAssertEqual(p.cues.count, 1, "politeness costs no tokens")
    }
    func testHalfCommandsAreNotJudged() {
        for s in ["make this window", "turn the volume", "could you open", "open my", "send it"] { XCTAssertTrue(Gate.needsMore(s), s) }
        for s in ["open safari", "make this window full screen", "scroll down"] { XCTAssertFalse(Gate.needsMore(s), s) }
    }
    func testContentAndSideTalkAreNotSentEarly() async {
        let m = await hear(["Type hello", "Type hello my name", "Type hello my name is"], "Type hello my name is Sam.", acts: ["Type hello", "Type hello my name is Sam."])
        XCTAssertEqual(m.cues, [.request("Type hello my name is Sam.", whole: "Type hello my name is Sam.", first: true, more: false)])
        let t = await hear(["Pass me", "Pass me the water", "Pass me the water now"], "Pass me the water now.", acts: [])
        XCTAssertEqual(t.cues, [.ignored])
    }
    func testStopIsHeardMidPhraseOnlyWhileWorking() async {
        let r = await hear(["Stop", "Stop the music"], "Stop the music.", acts: ["Stop the music."], doing: "x")
        XCTAssertEqual(r.cues.first, .stop); XCTAssertTrue(r.asked.allSatisfy { $0.hasPrefix("Stop the music") })
        let i = await hear(["Stop", "Stop the music"], "Stop the music.", acts: ["Stop the music."])
        XCTAssertFalse(i.cues.contains(.stop))
    }
    func testRunningModelNamesWhatIsAtWork() {
        let d = UserDefaults(suiteName: "running-model")!; d.removePersistentDomain(forName: "running-model")
        XCTAssertEqual(RunningModel(.terra(model: "gpt-6.1-terra", effort: "low")).name, "GPT-6.1 Terra")
        let s = Brain.server(URL(string: "http://127.0.0.1:8961/v1")!)
        XCTAssertEqual(RunningModel(s, server: .serves("some-model")).name, "some-model")
        XCTAssertEqual(RunningModel(s, server: .serves("some-model")).detail, "Your model server at 127.0.0.1:8961")
        XCTAssertFalse(RunningModel(s, server: .silent).works)
        XCTAssertNil(RunningModel.usual(d, env: [:]))
        XCTAssertEqual(RunningModel.usual(d, env: ["FREEHAND_LOCAL_URL": "127.0.0.1:8961"]), .terra(model: "gpt-6.1-terra", effort: "low"))
    }

    func testAStopWithARequestDoesBoth() async {
        // running: what the app is doing. A stop ends it, as in the app.
        func hear(_ partials: [String], _ final: String, _ label: Heard, more: Bool) async -> [Cue] {
            var cues: [Cue] = [], doing: String? = "clicking"
            let c = Conversation(transcribe: { _ in "" }, classify: { _, _, _, partial in partial ? .wait : label }, asksMore: { _ in more })
            c.onCue = { if case .caption = $0 { return }; if $0 == .stop { doing = nil }; cues.append($0) }
            c.status = { (doing, nil) }
            for p in partials { await c.take(p, final: false) }
            await c.take(final, final: true)
            return cues
        }
        let s = "Stop what you're doing and open the terminal."
        for (partials, label) in [([], Heard.stop), (["Stop", "Stop what you're"], .stop), (["Stop", "Stop what you're"], .ignore)] {
            let cues = await hear(partials, s, label, more: true)
            XCTAssertEqual(cues.first, .stop)
            guard case .request(let text, let whole, true, false)? = cues.last else { return XCTFail("the request was lost: \(cues)") }
            XCTAssertTrue(text.hasPrefix(s)); XCTAssertEqual(whole, s)
        }
        let only = await hear([], "Stop what you're doing.", .stop, more: false)
        XCTAssertEqual(only, [.stop])
        let word = await hear(["Stop"], "Stop.", .stop, more: true)
        XCTAssertTrue(word.allSatisfy { $0 == .stop }, "the bare word is never a request")
    }
    func testScreenshotsAreTakenOutOfToolResults() {
        let s = CodexClient.split(Agent.result("ok", image: Data([1, 2])))
        XCTAssertEqual(s.images.count, 1); XCTAssertEqual(s.items.count, 1); XCTAssertEqual(s.items[0]["text"] as? String, "ok")
    }
    func testPromptContinuationWaitsForInsertionToFinish() async {
        let b = FakeBackend(), d = FakeDesktop(); b.hold = true
        let agent = Agent(desktop: d, ui: FakeUI()) { b }
        await agent.submit(Agent.promptRequest("Consider public release", continuing: false), drafting: true)
        d.onPreview = {
            d.onPreview = nil
            await agent.submit(Agent.promptRequest("Mention dictation too", continuing: true), drafting: true)
        }
        _ = await agent.run(tool: "act", ["actions": [["type": "type", "text": "Is Freehand ready for public release?"]]])
        XCTAssertEqual(d.done.map(\.text), ["Is Freehand ready for public release?"])
        XCTAssertEqual(b.turns.count, 1)
        await agent.notified("turn/completed", ["threadId": "t1", "turn": ["id": "u0", "status": "completed"]])
        XCTAssertEqual(b.turns.count, 2)
        XCTAssertTrue(b.turns.last?.text.contains("Mention dictation too") == true)
        _ = await agent.run(tool: "act", ["actions": [["type": "type", "text": "Consider dictation too."]]])
        XCTAssertEqual(d.done.compactMap(\.text).joined(), "Is Freehand ready for public release? Consider dictation too")
    }
    func testDraftPartsJoinIntoSentences() async {
        let b = FakeBackend(), d = FakeDesktop(); b.hold = true
        let agent = Agent(desktop: d, ui: FakeUI()) { b }
        for (i, part) in ["Run all the tests.", "and fix whatever fails.", " Do not push anything.", ", for now."].enumerated() {
            await agent.submit(Agent.promptRequest("x", continuing: i > 0), drafting: true)
            _ = await agent.run(tool: "act", ["actions": [["type": "type", "text": part]]])
            await agent.notified("turn/completed", ["threadId": "t1", "turn": ["id": "u\(i)", "status": "completed"]])
        }
        XCTAssertEqual(d.done.compactMap(\.text).joined(), "Run all the tests and fix whatever fails. Do not push anything, for now")    }
    func testPromptIntroductionInTheMiddleOfASentence() async {
        var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.contains("prompt") ? .prompt : .act })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        for _ in 1...2 { await c.take("Open the terminal and", final: false) }
        await c.take("Open the terminal and start writing this prompt, ask it whether the importer is fixed.", final: true)
        XCTAssertEqual(cues, [.request("Open the terminal", whole: "Open the terminal", first: true, more: true), .draft("start writing this prompt, ask it whether the importer is fixed.", continuing: false)])
    }
    func testAFinishedPhraseDuringATaskIsNeverHeldBack() async {
        var cues: [Cue] = [], doing: String? = "adding to basket"
        let c = Conversation(transcribe: { _ in "" }, classify: { _, _, _, _ in .wait })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        c.status = { (doing, nil) }
        await c.take("No wait, make that medium.", final: true)
        doing = nil
        await c.take("Open the", final: true)
        XCTAssertEqual(cues, [.request("No wait, make that medium.", whole: "No wait, make that medium.", first: true, more: false), .unfinished("Open the")])
    }
    func testAShortcutIsReadInEveryShapeModelsSendIt() throws {
        for keys in ["ctrl+c", ["ctrl", "c"], "\"ctrl+c\"", "[\"ctrl\", \"c\"]"] as [Any] {
            XCTAssertEqual(try Action.parse(["type": "key", "keys": keys]).keys, "ctrl+c")
        }
        XCTAssertEqual(try Action.parse(["type": "key", "keys": "["]).keys, "[")
        XCTAssertEqual(try Action.parse(["type": "key", "keys": "1"]).keys, "1")
    }
    func testCopiedTextIsCorrectedAgainstTheScreen() {
        let screen = "The server is at https://build-214c.labnet2c.example.com:8443/ and the old one was (https://build-999a.labnet2c.example.com:8443/)."
        XCTAssertEqual(Exact.match("https://build-214c.labnett2c.example.com:8443/", in: screen), "https://build-214c.labnet2c.example.com:8443/", "one letter too many")
        XCTAssertNil(Exact.match("https://build-214c.labnet2c.example.com:8443/", in: screen), "already exact")
        XCTAssertNil(Exact.match("https://example.com/somewhere/else", in: screen), "nothing like it on screen")
        XCTAssertNil(Exact.match("the server is at", in: screen), "sentences are left alone")
        XCTAssertNil(Exact.match("https://build-2x4c.labnet2c.example.com:8443/", in: "a https://build-214c.labnet2c.example.com:8443/ b https://build-224c.labnet2c.example.com:8443/"), "two equally near: no guess")
    }
    func testAShortcutMayBeWrittenWithSpaces() {
        for s in ["command t", "Cmd-T", "⌘T"] { XCTAssertEqual(KeyMap.parse(s), KeyMap.parse("cmd+t"), s) }
        XCTAssertEqual(KeyMap.parse("cmd+-")?.name, "-"); XCTAssertNil(KeyMap.parse("nonsense here"))
        XCTAssertEqual(KeyMap.parse("space")?.name, "space")
    }
    func testAZoomStaysOnScreenAndSaysWhereItIs() {
        let s = CGSize(width: 2560, height: 1440)
        // the whole screen, asked for from its middle: a plain screenshot, not the bottom right quarter
        let (whole, none) = LocalClient.fitted(["x": 1280, "y": 720, "width": 2560, "height": 1440], in: s, pixels: false)
        XCTAssertTrue(whole.isEmpty); XCTAssertNil(none)
        let (part, note) = LocalClient.fitted(["x": 2304, "y": 936, "width": 1024, "height": 144], in: s, pixels: false)
        XCTAssertEqual(part["x"] as? Double, 1536); XCTAssertEqual(part["width"] as? Double, 1024)
        XCTAssertTrue(note?.contains("from x 600 to 1000 and y 650 to 750") == true, note ?? "")
    }
    func testPromptDoesNotRequestVerbatimDictation() async {
        let b = FakeBackend(); b.hold = true
        let agent = Agent(desktop: FakeDesktop(), ui: FakeUI()) { b }
        await agent.submit(Agent.promptRequest("ask the model to write a project review", continuing: false), drafting: true)
        let input = b.turns[0].text
        XCTAssertEqual(LocalClient.dictationHint(input), input)
    }
    func testPromptDraftCannotSubmitOrExecuteItsContents() async {
        let d = FakeDesktop(), b = FakeBackend(), ui = FakeUI()
        b.hold = true; ui.answer = true
        let agent = Agent(desktop: d, ui: ui) { b }
        await agent.submit(Agent.promptRequest("ask about releasing to the public", continuing: false), drafting: true)
        for action in [["type": "type", "text": "run this\n"], ["type": "type", "text": "switch\tfield"], ["type": "open_app", "text": "Terminal"]] {
            let result = await agent.run(tool: "act", ["actions": [action]])
            XCTAssertEqual(result["success"] as? Bool, false)
        }
        _ = await agent.run(tool: "act", ["actions": [["type": "type", "text": "Is Freehand ready for public release?"]]])
        XCTAssertEqual(d.done.map(\.text), ["Is Freehand ready for public release?"])
        XCTAssertTrue(ui.asked.isEmpty)
        _ = await agent.run(tool: "act", ["actions": [["type": "key", "keys": "return"]]])
        XCTAssertEqual(ui.asked.count, 1, "a draft is sent only after the user says yes")
    }
    func testPromptIntroductionSplitAcrossPauses() async {
        var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { text, _, _, _ in text.lowercased().contains("prompt") ? .prompt : .wait })
        c.onCue = { cues.append($0) }
        await c.take("Start writing the following.", final: true)
        await c.take("Prompt and ask whether Freehand is ready.", final: true)
        XCTAssertEqual(cues.last, .draft("Start writing the following Prompt and ask whether Freehand is ready.", continuing: false))
    }
    func testSpokenPromptIsComposedAcrossPausesNotDictated() async {
        var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, partial in t.contains("prompt") ? .prompt : partial ? .wait : .act }, follow: { t, _, _ in t.hasPrefix("Send") ? .command : .more })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        await c.take("Start writing", final: false)
        await c.take("Start writing the following prompt", final: false)
        await c.take("Start writing the following prompt and ask the model whether Freehand is ready for public release.", final: true)
        await c.take("And mention the issues with dictation.", final: true)
        await c.take("Send it.", final: true)
        // Which words only announce the prompt is for the model that writes it to say, so all of them go on.
        XCTAssertEqual(cues, [.draft("Start writing the following prompt and ask the model whether Freehand is ready for public release.", continuing: false),
                              .draft("And mention the issues with dictation.", continuing: true),
                              .request("Send it.", whole: "Send it.", first: true, more: false)])
    }
    /// What a phrase is while text is being dictated is the model's call: more text, a change to it, a new command, the end, or not for Freehand.
    func testWordsDuringDictationGoWhereTheModelSaysTheyBelong() async {
        nonisolated(unsafe) var cues: [Cue] = [], seen: [[String]] = []
        let kinds: [String: Follow] = ["and the footer too.": .more, "No, the header, not the footer.": .change, "Not the diff, the whole branch.": .change, "He never answers.": .ignore, "Open the notes app.": .command, "That's everything.": .done]
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.contains("prompt") ? .prompt : .act }, follow: { t, about, last in seen.append([t, about, last]); return kinds[t] ?? .more })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        await c.take("Type fix the login page.", final: true)
        for s in ["and the footer too.", "No, the header, not the footer.", "He never answers.", "Open the notes app.", "and the footer too."] { await c.take(s, final: true) }
        XCTAssertEqual(cues.dropFirst(), [.more("and the footer too.", dictation: true), .change("No, the header, not the footer.", draft: false), .ignored,
                                          .request("Open the notes app.", whole: "Open the notes app.", first: true, more: false),
                                          .request("and the footer too.", whole: "and the footer too.", first: true, more: false)], "after a command the dictation is over")
        XCTAssertEqual(seen[1], ["No, the header, not the footer.", "Type fix the login page.", "and the footer too."], "the model is told what is being dictated and its latest words")
        cues = []
        await c.take("Start writing the following prompt and ask it to review the diff.", final: true)
        for s in ["Not the diff, the whole branch.", "That's everything.", "and the footer too."] { await c.take(s, final: true) }
        XCTAssertEqual(cues, [.draft("Start writing the following prompt and ask it to review the diff.", continuing: false), .change("Not the diff, the whole branch.", draft: true), .ignored,
                              .request("and the footer too.", whole: "and the footer too.", first: true, more: false)])
        XCTAssertEqual(seen.last?[1], Conversation.promptTopic)
    }
    func testADraftCanBeEmptiedOnlyToRewriteIt() {
        var k = Action(.key); k.keys = "ctrl+c"
        var t = TaskCoordinator(); let ctx = SafetyContext(appName: "Terminal")
        t.begin(drafting: true, appending: true)
        if case .block = t.assess(k, ctx) {} else { XCTFail("adding to a draft never empties it") }
        t.begin(drafting: true, rewriting: true)
        if case .block = t.assess(k, ctx) { XCTFail("a rewrite may empty the input") }
        k.keys = "return"
        if case .block = t.assess(k, ctx) { XCTFail("sending is for the usual check to ask about, not refused outright") }
    }
    func testADraftMayClickATextInputToFocusItAndNothingElse() {
        var click = Action(.click); click.x = 500; click.y = 900
        var t = TaskCoordinator(); t.begin(drafting: true)
        if case .block = t.assess(click, SafetyContext(appName: "Google Chrome", targetRole: "AXTextField")) { XCTFail("the input the draft goes into may be clicked") }
        if case .block = t.assess(click, SafetyContext(appName: "Google Chrome", targetLabel: "Send", targetRole: "AXButton")) {} else { XCTFail("a draft clicks nothing but a text input") }
        t.begin(drafting: true, appending: true)
        if case .block = t.assess(Action(.clear), SafetyContext(appName: "Terminal")) {} else { XCTFail("adding to a draft never empties it") }
        t.begin(drafting: true, rewriting: true)
        if case .block = t.assess(Action(.clear), SafetyContext(appName: "Terminal")) { XCTFail("a rewrite may empty the input") }
    }
    /// A click in the text already typed put the next words into the middle of a word.
    func testMoreOfADraftGoesBehindWhatIsThere() async throws {
        XCTAssertTrue(Agent.promptRequest("x", continuing: false).contains("click it first"), "the first part may have to focus the input")
        XCTAssertFalse(Agent.promptRequest("x", continuing: true).contains("click it"), "the next part is already in it")
        XCTAssertFalse(Agent.changeRequest("x", draft: false).contains("Click"))
        let d = FakeDesktop(), b = FakeBackend(); d.ctx = SafetyContext(bundleID: "com.mitchellh.ghostty", appName: "Ghostty", targetRole: "AXTextArea"); b.hold = true
        let a = Agent(desktop: d, ui: FakeUI()) { b }
        await a.submit(Agent.promptRequest("Consider a dark mode", continuing: false), drafting: true)
        _ = await a.run(tool: "act", ["actions": [["type": "click", "x": 5, "y": 5]]])
        XCTAssertEqual(d.order, ["click", "end"], "after a click the cursor goes to the end, before anything is typed")
        d.order = []
        _ = await a.run(tool: "act", ["actions": [["type": "type", "text": "Consider a dark mode"]]]); XCTAssertEqual(d.order, [], "typing alone needs no key")
    }
    func testADraftThatHasNoTextYetMayStillClickItsInput() async {
        let d = FakeDesktop(), b = FakeBackend(); b.hold = true; let a = Agent(desktop: d, ui: FakeUI()) { b }
        for (i, typed) in [nil, "Do the tests pass?", "And the build?"].enumerated() {
            await a.submit(Agent.promptRequest("x", continuing: i > 0), drafting: true)
            if let typed { _ = await a.run(tool: "act", ["actions": [["type": "type", "text": typed]]]) }
            await a.notified("turn/completed", ["threadId": "t1", "turn": ["id": "u\(i)", "status": "completed"]])
        }
        XCTAssertEqual(b.turns.map { $0.text.contains("click it first") }, [true, true, false], "nothing was typed for the first part")
        XCTAssertEqual(b.turns.map { $0.text.contains(Agent.draftMore) }, [false, false, true])
        XCTAssertEqual(d.done.compactMap(\.text).joined(), "Do the tests pass? And the build?")
    }
    func testAClickOutsideADraftLeavesTheCursorWhereItIs() async {
        let d = FakeDesktop(); d.ctx = SafetyContext(appName: "Notes", targetRole: "AXTextArea"); let a = Agent(desktop: d, ui: FakeUI()) { FakeBackend() }
        _ = await a.run(tool: "act", ["actions": [["type": "click", "x": 5, "y": 5]]])
        XCTAssertEqual(d.done.map(\.kind), [.click]); XCTAssertEqual(d.order, [])
    }
    func testADescriptionIsKeptForTheRequestThatFollows() async {
        var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.contains("Send") ? .act : .note })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        let t = Date()
        await c.take("The login page is broken.", final: true, now: t)
        await c.take("Nothing happens on submit.", final: true, now: t.addingTimeInterval(3))
        await c.take("Send that to the model.", final: true, now: t.addingTimeInterval(6))
        await c.take("Send it again.", final: true, now: t.addingTimeInterval(9))
        guard cues.count == 4, case .request(let text, let whole, _, _) = cues[2] else { return XCTFail("\(cues)") }
        XCTAssertEqual(Array(cues.prefix(2)), [.noted("The login page is broken."), .noted("Nothing happens on submit.")], "nothing is done with a description")
        XCTAssertEqual(whole, "Send that to the model."); XCTAssertTrue(text.contains("The login page is broken. Nothing happens on submit."))
        XCTAssertEqual(cues[3], .request("Send it again.", whole: "Send it again.", first: true, more: false), "the notes go with one request only")
    }
    func testPromptIdeasAreNotDesktopCommandsAndExpire() async {
        var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.contains("prompt") ? .prompt : .ignore })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        let t = Date()
        await c.take("Start the following prompt.", final: true, now: t)
        await c.take("Don't send it to production.", final: true, now: t.addingTimeInterval(1))
        await c.take("It needs another test.", final: true, now: t.addingTimeInterval(23))
        XCTAssertEqual(cues, [.draft("Start the following prompt.", continuing: false), .draft("Don't send it to production.", continuing: true), .ignored])
    }
    func testPromptStarterWaitsForContentEvenDuringDictation() async {
        var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.contains("prompt") ? .prompt : .act }, follow: { t, _, _ in t.contains("prompt") ? .command : .more })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        await c.take("Type hello.", final: true)
        cues.removeAll()
        await c.take("Start writing the following prompt.", final: true)
        await c.take("Why is the editor slow?", final: true)
        XCTAssertEqual(cues, [.draft("Start writing the following prompt.", continuing: false), .draft("Why is the editor slow?", continuing: true)])
    }
    func testDictationGoesOnAfterAPause() async {
        nonisolated(unsafe) var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.hasPrefix("Type") || t.hasPrefix("Open") || t.hasPrefix("Send") ? .act : .ignore }, follow: { t, _, _ in t.hasPrefix("Send") ? .command : .more })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        let t = Date()
        await c.take("Type fix the login page.", final: true, now: t)
        await c.take("and the footer too.", final: true, now: t.addingTimeInterval(6))
        await c.take("It broke yesterday.", final: false, now: t.addingTimeInterval(24)) // begins in time, ends later
        await c.take("It broke yesterday.", final: true, now: t.addingTimeInterval(35))
        await c.take("Um.", final: true, now: t.addingTimeInterval(36))
        await c.take("Send it.", final: true, now: t.addingTimeInterval(38))
        await c.take("He went home.", final: true, now: t.addingTimeInterval(39))
        XCTAssertEqual(cues, [.request("Type fix the login page.", whole: "Type fix the login page.", first: true, more: false),
                              .more("and the footer too.", dictation: true), .more("It broke yesterday.", dictation: true),
                              .request("Send it.", whole: "Send it.", first: true, more: false), .ignored])
    }
    func testDictationWindowCloses() async {
        nonisolated(unsafe) var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.hasPrefix("Type") || t.hasPrefix("Open") ? .act : .ignore })
        c.onCue = { cues.append($0) }
        let t = Date()
        await c.take("Type hello.", final: true, now: t); await c.take("He went home.", final: true, now: t.addingTimeInterval(21))
        XCTAssertEqual(cues.last, .ignored)
        await c.take("Open Safari.", final: true, now: t.addingTimeInterval(22)); await c.take("He went home.", final: true, now: t.addingTimeInterval(24))
        XCTAssertEqual(cues.last, .ignored, "only dictation keeps the door open")
    }
    func testOneLongBreathIsNotLost() async {
        nonisolated(unsafe) var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.hasPrefix("Open") ? .act : .ignore })
        c.onCue = { cues.append($0) }
        await c.take("Open the report and compare it.", final: true, cut: true); await c.take("with last year", final: true, cut: true); await c.take("and print both.", final: true)
        await c.take("He went home.", final: true)
        XCTAssertEqual(Array(cues.dropFirst()), [.more("with last year", dictation: false), .more("and print both.", dictation: false), .ignored])
    }
    func testStillTalkingIsNotARefusal() async {
        let d = FakeDesktop(), u = FakeUI(); u.answer = nil
        let a = Agent(desktop: d, ui: u)
        for _ in 0..<2 {
            let r = await a.run(tool: "act", ["actions": [["type": "click", "x": 1, "y": 1, "risk": "send"]]])
            XCTAssertTrue(((r["contentItems"] as! [[String: Any]])[0]["text"] as! String).contains("still talking"))
        }
        XCTAssertEqual(u.asked.count, 2, "it may be asked again later"); XCTAssertTrue(d.done.isEmpty)
    }
    func testSpokenApproval() {
        for s in ["Yes.", "yes", "Yes, please.", "Yes yes."] { XCTAssertEqual(Gate.reply(s), true, s) }
        for s in ["Cancel.", "cancel", "Cancel, please.", "No.", "no", "No, thank you."] { XCTAssertEqual(Gate.reply(s), false, s) }
        for s in ["Send.", "Send it.", "Yes, send it.", "Go ahead.", "Delete it.", "Okay.", "Yeah.", "Um", "", "Please.", "No, make it shorter.", "Yes, no."] { XCTAssertNil(Gate.reply(s), s) }
    }
    func testAnswersTheQuestionOnScreenEvenWhileDictating() async {
        nonisolated(unsafe) var cues: [Cue] = [], open: String?
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.hasPrefix("Type") || t.hasPrefix("Go") ? .act : .ignore })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        c.question = { open }; c.status = { (open == nil ? nil : "x", nil) }
        await c.take("Type hello.", final: true)
        open = "Send this message in WhatsApp?"
        await c.take("Yes", final: false); await c.take("Yes", final: false); await c.take("Yes.", final: true)
        open = nil
        await c.take("Yes.", final: true)
        XCTAssertEqual(cues, [.request("Type hello.", whole: "Type hello.", first: true, more: false), .answer(true), .ignored])
    }
    func testJoiningPhrases() {
        var u = Utterance(); let t = Date()
        u.add("Search for flights to", now: t); u.add("Beirut.", now: t.addingTimeInterval(2)); XCTAssertEqual(u.text, "Search for flights to Beirut.")
        u.add("New thing", now: t.addingTimeInterval(30)); XCTAssertEqual(u.text, "New thing")
    }
    func testHoloCoordinatesAndHistory() {
        let h = LocalClient(url: URL(string: "http://x")!) { CGSize(width: 1440, height: 931) }
        let d = h.toPixels(["actions": [["type": "click", "x": 500, "y": 1000], ["type": "wait", "value": 2]]]) as! [String: Any]
        let a = d["actions"] as! [[String: Any]]
        XCTAssertEqual(a[0]["x"] as? Double, 720); XCTAssertEqual(a[0]["y"] as? Double, 931); XCTAssertEqual((a[1]["value"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(h.toModel("e1 Button \"Save\" at 720,931"), "e1 Button \"Save\" at 500,1000")
        let hist = (0..<5).map { LocalClient.user("\($0)", "data:") }
        XCTAssertEqual(LocalClient.trimmed(hist, keep: 3, limit: 3).filter { $0["content"] is String }.count, 2)
        // Large screenshots fill the server's context sooner, so fewer of them are kept.
        let p = LocalProfile()
        XCTAssertEqual(p.limit(for: CGSize(width: 1440, height: 931)), 8); XCTAssertEqual(p.limit(for: CGSize(width: 2560, height: 1440)), 5); XCTAssertEqual(p.limit(for: CGSize(width: 2560, height: 1655)), 4)
    }
    func testHoloCallsAreGroupedInOrder() {
        let g = LocalClient.grouped([("1", "click", ["x": 1, "y": 2]), ("2", "type", ["text": "a"]), ("3", "read_ui", [:]), ("4", "press_key", ["keys": "return"]), ("5", "answer", ["content": "ok"])])
        XCTAssertEqual(g.map(\.tool), ["act", "read_ui", "act", "answer"]); XCTAssertEqual(g[0].ids, ["1", "2"])
        XCTAssertNoThrow(try (g[0].args["actions"] as! [[String: Any]]).map(Action.parse))
        for t in LocalClient.flatTools() { let n = (t["function"] as! [String: Any])["name"] as! String; XCTAssertNotNil(Action.Kind(rawValue: LocalClient.flatNames[n] ?? n)) }
        // The names a local model sees are mapped back to the action they stand for.
        let c = LocalClient.grouped([("1", "clear_typed", [:]), ("2", "press_control", ["element": "e3"]), ("3", "press_key", ["keys": "cmd+v"])])
        XCTAssertEqual((c[0].args["actions"] as! [[String: Any]]).compactMap { try? Action.parse($0).kind }, [.clear, .press, .key])
        XCTAssertNil(try Action.parse(["type": "clear", "risk": "true"]).risk) // clearing what is typed never asks first
    }
    func converse(_ b: FakeBackend, _ said: [String], reset: Bool = false) async -> FakeDesktop {
        let d = FakeDesktop(), a = Agent(desktop: d, ui: FakeUI(), limit: 100) { b }
        for s in said {
            await a.submit(s)
            for _ in 0..<200 { if await !a.isWorking { break }; try? await Task.sleep(for: .milliseconds(10)) }
            if reset { await a.reset() }
        }
        return d
    }
    func testLongConversationGoesOnFromNotes() async {
        let b = FakeBackend(); b.size = 500
        let d = await converse(b, ["first\n(a hint from Freehand)", "second", "third"])
        XCTAssertEqual(b.turns.map(\.thread), ["t1", "t2", "t3"]); XCTAssertEqual(d.done.count, 3)
        XCTAssertFalse(b.turns[0].text.contains("Earlier in this conversation"))
        let t = b.turns[2].text
        for s in ["\"first\"", "\"second\"", "typed u0", "typed u1", "reply u0", "reply u1"] { XCTAssertTrue(t.contains(s), s) }
        XCTAssertFalse(t.contains("hint")); XCTAssertTrue(t.contains("request now:\nthird"))
        XCTAssertLessThan(t.range(of: "reply u0")!.lowerBound, t.range(of: "reply u1")!.lowerBound)
    }
    func testShortConversationIsLeftAlone() async {
        let b = FakeBackend(); b.size = 50; _ = await converse(b, ["first", "second"])
        XCTAssertEqual(b.turns.map(\.thread), ["t1", "t1"]); XCTAssertFalse(b.turns[1].text.contains("Earlier"))
    }
    func testStartingFreshForgetsTheNotes() async {
        let b = FakeBackend(); b.size = 500; _ = await converse(b, ["first", "second"], reset: true)
        XCTAssertFalse(b.turns[1].text.contains("first"))
    }
    func testNotesStaySmallAndKeepTheNewest() {
        let all = (0..<50).map { Past(said: ["request \($0) " + String(repeating: "x", count: 900)], did: ["step"], reply: "r") }, s = Past.digest(all)
        XCTAssertLessThan(s.count, 4600); XCTAssertTrue(s.contains("request 49")); XCTAssertFalse(s.contains("request 10 "))
        XCTAssertEqual(Past.digest([]), "")
    }
    func testMalformedBatchRunsNothing() async {
        let d = FakeDesktop()
        let r = await Agent(desktop: d, ui: FakeUI()).run(tool: "act", ["actions": [["type": "wait"], ["type": "click"]]])
        XCTAssertEqual(r["success"] as? Bool, false); XCTAssertTrue(d.done.isEmpty)
    }
    func testCodexArgumentsDisableUserServers() {
        let a = CodexClient.arguments(config: "[mcp_servers.blender]\n[mcp_servers.blender.env]\n[plugins.\"x\"]\n[mcp_servers.node_repl]")
        XCTAssertEqual(a.filter { $0.hasPrefix("mcp_servers.") }, ["mcp_servers.blender.enabled=false", "mcp_servers.node_repl.enabled=false"])
        XCTAssertFalse(a.contains("code_mode_host"))
    }

    func testActionsWithoutAPlaceOnScreenHaveABadge() throws {
        func badge(_ d: [String: Any]) throws -> String? { try Action.parse(d).badge }
        XCTAssertEqual(try badge(["type": "key", "keys": "cmd+shift+a"]), "⇧⌘A")
        XCTAssertEqual(try badge(["type": "key", "keys": "enter"]), "Return")
        XCTAssertEqual(try badge(["type": "open_app", "text": "Google Chrome"]), "Opening Google Chrome")
        XCTAssertEqual(try badge(["type": "set_volume", "value": 130]), "Volume 100%")
        XCTAssertEqual(try badge(["type": "window", "op": "left"]), "Window to the left half")
        XCTAssertNil(try badge(["type": "click", "x": 1, "y": 1]), "the pointer shows this one")
        XCTAssertNil(try badge(["type": "type", "text": "private"]), "typed text is never repeated on screen")
        XCTAssertEqual(try Action.parse(["type": "open_url", "text": "https://www.youtube.com/results?search_query=x"]).site, "youtube.com")
        XCTAssertEqual(try Action.parse(["type": "open_url", "text": "mail.google.com"]).site, "mail.google.com")
    }

    func testProblemNote() {
        XCTAssertEqual(LocalClient.problem("1. set_value FAILED: Password fields are yours to type. Remaining actions skipped."), "I could not finish: Password fields are yours to type.")
        XCTAssertNil(LocalClient.problem("1. click: ok"))
    }
    func testLeakedToolCall() {
        let s = #"click<|content_invoke_tool_json|>{"name":"click","args":{"x":5,"note":"a } b"}}and more"#
        let f = LocalClient.leaked(s)?.0["function"] as? [String: Any]
        XCTAssertEqual(f?["name"] as? String, "click")
        let args = (try? JSONSerialization.jsonObject(with: Data((f?["arguments"] as? String ?? "").utf8))) as? [String: Any]
        XCTAssertEqual(args?["note"] as? String, "a } b"); XCTAssertEqual(args?["x"] as? Int, 5)
        XCTAssertNil(LocalClient.leaked("All done."))
    }

    func testAStepThatChangedNothingIsToldFromOneThatDid() {
        let m = ScreenMap.fit(display: CGRect(x: 0, y: 0, width: 600, height: 300), maxWidth: 600)
        func view(_ box: Bool, clock: Bool = false) -> VisualSnapshot {
            VisualSnapshot(map: m, width: 600, height: 300) { x, y in
                if clock, y < 20, x > 500 { return SIMD3(255, 255, 255) }
                return box && (200..<260).contains(x) && (100..<160).contains(y) ? SIMD3(0, 0, 255) : .zero
            }
        }
        XCTAssertEqual(view(false).difference(from: view(false, clock: true)), 0) // the menu bar clock is not a change
        XCTAssertGreaterThan(view(false).difference(from: view(true)) ?? 0, 8)
    }
}
