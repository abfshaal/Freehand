import XCTest
@testable import FreehandCore

final class FakeDesktop: Desktop, @unchecked Sendable {
    var ctx = SafetyContext(bundleID: "com.example.app", appName: "Example")
    var done: [Action] = []; var stopAfter: Int?; var failOn: Action.Kind?
    func context(for a: Action) async -> SafetyContext { ctx }
    func perform(_ a: Action, stop: StopFlag) async throws -> String {
        if a.kind == failOn { throw CodexError(message: "boom") }
        done.append(a); if done.count == stopAfter { stop.set() }; return "ok"
    }
    var briefWaits = 0
    func settle(brief: Bool) async { if brief { briefWaits += 1 } }
    func screenshot(region: CGRect?) async throws -> Data { Data([1]) }
    func readUI(query: String?) async -> String { "e1 button" }
    func situation() async -> String { "" }
}
final class FakeUI: AgentUI, @unchecked Sendable {
    var answer: Bool? = false; var asked: [String] = []
    func show(_ event: AgentEvent) {}
    func confirm(_ reason: String) async -> Bool? { asked.append(reason); return answer }
}

/// Answers every request at once, reporting a conversation of the given size.
final class FakeBackend: Backend, @unchecked Sendable {
    var onNotification: ((String, [String: Any]) -> Void)?, onToolCall: (([String: Any], @escaping ([String: Any]) -> Void) -> Void)?, onExit: ((String) -> Void)?
    var size = 0, threads = 0, turns: [(thread: String, text: String)] = []
    func start(cwd: URL) async throws {}
    func terminate() {}
    func request(_ method: String, _ p: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "thread/start": threads += 1; return ["thread": ["id": "t\(threads)"]]
        case "turn/start":
            let t = p["threadId"] as! String, id = "u\(turns.count)"
            turns.append((t, (p["input"] as! [[String: Any]])[0]["text"] as! String))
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
    func testScreenshotsAreTakenOutOfToolResults() {
        let s = CodexClient.split(Agent.result("ok", image: Data([1, 2])))
        XCTAssertEqual(s.images.count, 1); XCTAssertEqual(s.items.count, 1); XCTAssertEqual(s.items[0]["text"] as? String, "ok")
    }
    func testDictationGoesOnAfterAPause() async {
        nonisolated(unsafe) var cues: [Cue] = []
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.hasPrefix("Type") || t.hasPrefix("Open") ? .act : .ignore })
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
        let send = "Send this message in WhatsApp?", del = "Use “Delete” in Mail?"
        for s in ["Send.", "Send it.", "Yes, send it please.", "Yes.", "Go ahead.", "Press enter.", "Okay, send the message."] { XCTAssertEqual(Gate.reply(s, to: send), true, s) }
        for s in ["No.", "Not yet.", "Don’t send it."] { XCTAssertEqual(Gate.reply(s, to: send), false, s) }
        for s in ["Okay.", "Yeah.", "Um", "", "Send it to Sam instead.", "No, make it shorter.", "I will send it tomorrow.", "Delete it."] { XCTAssertNil(Gate.reply(s, to: send), s) }
        XCTAssertNil(Gate.reply("Send it.", to: del)); XCTAssertEqual(Gate.reply("Delete it.", to: del), true)
        XCTAssertNil(Gate.reply("Send.", to: "Run this AppleScript?\nsend the message"), "content below the question does not count")
        XCTAssertEqual(Gate.reply("Send.", to: Safety.assess(act(["type": "key", "keys": "return"]), SafetyContext(bundleID: "com.apple.Terminal", appName: "Terminal")).question), true)
        XCTAssertEqual(Gate.suggestion(for: send), "send"); XCTAssertEqual(Gate.suggestion(for: del), "yes")
    }
    func testAnswersTheQuestionOnScreenEvenWhileDictating() async {
        nonisolated(unsafe) var cues: [Cue] = [], open: String?
        let c = Conversation(transcribe: { _ in "" }, classify: { t, _, _, _ in t.hasPrefix("Type") || t.hasPrefix("Go") ? .act : .ignore })
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        c.question = { open }; c.status = { (open == nil ? nil : "x", nil) }
        await c.take("Type hello.", final: true)
        open = "Send this message in WhatsApp?"
        await c.take("Go ahead", final: false); await c.take("Go ahead", final: false); await c.take("Go ahead.", final: true)
        open = nil
        await c.take("Send.", final: true)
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
    }
    func testHoloCallsAreGroupedInOrder() {
        let g = LocalClient.grouped([("1", "click", ["x": 1, "y": 2]), ("2", "type", ["text": "a"]), ("3", "read_ui", [:]), ("4", "key", ["keys": "return"]), ("5", "answer", ["content": "ok"])])
        XCTAssertEqual(g.map(\.tool), ["act", "read_ui", "act", "answer"]); XCTAssertEqual(g[0].ids, ["1", "2"])
        XCTAssertNoThrow(try (g[0].args["actions"] as! [[String: Any]]).map(Action.parse))
        for t in LocalClient.flatTools() { XCTAssertNotNil(Action.Kind(rawValue: (t["function"] as! [String: Any])["name"] as! String)) }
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
}
