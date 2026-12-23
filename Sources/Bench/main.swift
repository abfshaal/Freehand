import AppKit
import FreehandCore
import WebKit

typealias JSON = [String: Any]
func lit(_ v: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed), as: UTF8.self) }

/// A pretend Mac in a web page: same actions and same kind of feedback as MacDesktop.
@MainActor final class Sim: NSObject, Desktop, WKNavigationDelegate {
    let web: WKWebView, window: NSWindow
    var highlights = 0, notes: [String] = [], loaded: CheckedContinuation<Void, Never>?
    var memory: Memory? // --memory: what this made-up user had open
    nonisolated static let size = CGSize(width: 1440, height: 931)
    /// BENCH_SCALE=0.5 sends the full screenshot at half size, as a real screen sent at half its points would be.
    nonisolated static let scale = ProcessInfo.processInfo.environment["BENCH_SCALE"].flatMap(Double.init) ?? 1
    override init() {
        web = WKWebView(frame: CGRect(origin: .zero, size: Self.size))
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        super.init(); web.navigationDelegate = self; window.contentView = web; window.orderBack(nil)
    }
    func load() async { await withCheckedContinuation { c in loaded = c; web.loadFileURL(Bundle.module.url(forResource: "sim", withExtension: "html")!, allowingReadAccessTo: Bundle.module.bundleURL) }; await addExtraTasks() }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded?.resume(); loaded = nil }
    @discardableResult func js(_ s: String) async -> Any? { do { return try await web.evaluateJavaScript(s) } catch { print("JS error in \(s.prefix(90)): \(error)"); return nil } }
    func call(_ f: String, _ a: Any...) async -> String { await js("sim.\(f)(\(a.map(lit).joined(separator: ",")))") as? String ?? "" }

    // The original model benchmark deliberately asks the model every time.
    // --routes measures the full app pipeline, including direct and AX commands.
    func scene() async -> Scene? {
        guard CommandLine.arguments.contains("--routes") else { return nil }
        let ctx = await ctx(Action(.wait))
        var s = Scene()
        s.app = ctx.appName; s.bundleID = ctx.bundleID; s.browser = s.app == "Safari"
        s.apps = Set((await js("Object.keys(BID)") as? [String] ?? []).map { $0.lowercased() })
        s.centre = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        return s
    }
    nonisolated func context(for a: Action) async -> SafetyContext { await ctx(a) }
    func ctx(_ a: Action) async -> SafetyContext {
        let s: String
        switch a.kind {
        case .click, .drag: s = await call("ctx", "click", [a.toX ?? a.x!, a.toY ?? a.y!])
        case .press, .setValue: s = await call("ctx", "el", a.element!)
        case .type, .key, .clear: s = await call("ctx", "focus", 0)
        default: s = await call("ctx", "", 0)
        }
        let d = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? JSON ?? [:]
        return SafetyContext(bundleID: d["bid"] as? String ?? "", appName: d["app"] as? String ?? "", targetLabel: d["label"] as? String ?? "", targetRole: d["role"] as? String ?? "", secureField: d["secure"] as? Bool ?? false)
    }
    nonisolated func perform(_ a: Action, stop: StopFlag) async throws -> String { try await run(a) }
    func run(_ a: Action) async throws -> String {
        func ok(_ s: String) throws -> String { if s.hasPrefix("ERR ") { throw CodexError(message: String(s.dropFirst(4))) }; return s.isEmpty ? "ok" : s }
        switch a.kind {
        case .click: return try ok(await call("click", a.x!, a.y!, a.count ?? 1))
        case .drag: return await call("drag", a.x!, a.y!, a.toX!, a.toY!)
        case .scroll: return await call("scroll", a.x!, a.y!, a.dy ?? 0)
        case .type: return await call("type", a.text!)
        case .key:
            let k = KeyMap.parse(a.keys!)!, m: [(CGEventFlags, String)] = [(.maskCommand, "cmd+"), (.maskControl, "ctrl+"), (.maskAlternate, "opt+"), (.maskShift, "shift+")]
            return await call("key", m.filter { k.flags.contains($0.0) }.map(\.1).joined() + k.name)
        case .openApp: let r = await call("app", a.text!); if r.isEmpty { throw CodexError(message: "no app called \(a.text!)") }; return "\(r) is in front"
        case .openURL: return await call("url", a.text!)
        case .openPath: throw CodexError(message: "no such file: \(a.text!)")
        case .menu: return try ok(await call("menu", a.path))
        case .press: return try ok(await call("press", a.element!))
        case .setValue: return try ok(await call("setv", a.element!, a.text!))
        case .clipboardSet: await js("S.clip=\(lit(a.text!))"); return "ok"
        case .screenshot:
            let what = a.op == "window" ? "window" : a.x == nil ? "screen" : "area \(Int(a.x!)),\(Int(a.y!)) \(Int(a.width!))x\(Int(a.height!))"
            await js("S.clip='[picture: '+sim.where()+' '+\(lit(what))+']';(S.shots=S.shots||[]).push(S.clip+\(lit(a.op == "file" ? " FILE" : "")))"); return "a picture of \(what == "screen" ? "the whole screen" : what == "window" ? "the front window" : "that part of the screen") is on the clipboard, ready for cmd+v" + (a.op == "file" ? ", and saved as ~/Desktop/Screenshot.png" : ". No file was saved")
        case .clear: _ = await call("key", "cmd+a"); return await call("key", "delete")
        case .clipboardGet: return "clipboard: \(await js("S.clip") as? String ?? "")"
        case .applescript: throw CodexError(message: "scripts are not available")
        case .highlight: highlights += 1; return "ok"
        case .say: notes.append(a.text!); return "ok"
        case .wait: try await Task.sleep(for: .seconds(min(5, max(0, a.value ?? 0.5)))); return "ok"
        case .reopen:
            guard let v = memory?.find(a.element!) else { throw CodexError(message: "nothing in the list has the id \(a.element!)") }
            if v.address.isEmpty { _ = await call("app", v.app); return "\"\(v.title)\" is in front in \(v.app); it was still open" }
            _ = await call("url", v.address); return "opened \"\(v.title)\" again in \(v.app); it had been closed"
        case .move, .window, .media, .setVolume, .session: return "ok"
        }
    }
    nonisolated func settle(brief: Bool) async { try? await Task.sleep(for: .milliseconds(brief ? 10 : 60)) }
    nonisolated func screenshot(region: CGRect?) async throws -> Data { try await shot(region) }
    private var reference: VisualSnapshot?
    private var map: ScreenMap { ScreenMap(display: CGRect(origin: .zero, size: Self.size), image: Self.size) }
    private func withPixels<T>(_ rep: NSBitmapImageRep, _ read: (Int, Int, (Int, Int) -> SIMD3<UInt8>) -> T) throws -> T {
        guard let pixels = rep.bitmapData else { throw CodexError(message: "Missing simulator pixels") }
        let stride = rep.bytesPerRow
        return read(rep.pixelsWide, rep.pixelsHigh) { x, y in
            let p = pixels + y * stride + x * 4
            return SIMD3(p[0], p[1], p[2])
        }
    }
    func changeSinceScreenshot(for a: Action) async -> String? {
        guard [.click, .drag].contains(a.kind), let reference else { return nil }
        do { return try await withPixels(bitmap(nil)) { reference.change(for: a, map: map, width: $0, height: $1, pixel: $2) } }
        catch { return error.localizedDescription }
    }
    func preview() async throws -> Data { try await shot(nil, preview: true) }
    func shot(_ region: CGRect?, preview: Bool = false) async throws -> Data {
        let rep = try await bitmap(region)
        if region == nil, !preview { reference = try withPixels(rep) { VisualSnapshot(map: map, width: $0, height: $1, pixel: $2) } }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])!
    }
    private func bitmap(_ region: CGRect?) async throws -> NSBitmapImageRep {
        let c = WKSnapshotConfiguration(); c.afterScreenUpdates = true
        let r = (region ?? CGRect(origin: .zero, size: Self.size)).intersection(CGRect(origin: .zero, size: Self.size))
        guard !r.isEmpty else { throw CodexError(message: "That region is off screen") }
        c.rect = r
        let img = try await web.takeSnapshot(configuration: c), k = region == nil ? Self.scale : min(2.0, 1440 / r.width)
        let w = Int(r.width * k), h = Int(r.height * k)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep); NSGraphicsContext.current!.imageInterpolation = .high
        img.draw(in: CGRect(x: 0, y: 0, width: w, height: h)); NSGraphicsContext.restoreGraphicsState()
        return rep
    }
    nonisolated func readUI(query: String?) async -> String { await call("ui", query ?? "") }
    nonisolated func place() async -> Place {
        let p = await call("where").split(separator: "|").map(String.init), app = p.first ?? ""
        return Place(app: app, window: p.last ?? "", bundleID: await context(for: Action(.wait)).bundleID, address: app == "Safari" ? "https://" + (p.last ?? "") : "")
    }
    nonisolated func situation() async -> String {
        let p = await call("where").split(separator: "|")
        return "Front app: \(p.first ?? ""). Window: \(p.last ?? ""). Cursor at 700,900. Screenshot is 1440x931. Local time: Thursday, 17 December 2026 at 9:30 AM. Browser: Safari."
    }
}

@MainActor final class Runner {
    var deny = false, confirms: [String] = [], acts: [String] = [], firstAct: Date?, ended: Date?, outcome = "", reply = "", calls: [JSON] = [], tok = (i: 0, c: 0, o: 0, n: 0), trace: [String] = []
    func clear() { confirms = []; acts = []; firstAct = nil; ended = nil; outcome = ""; reply = ""; calls = []; tok = (0, 0, 0, 0); trace = [] }
    var tap: ((AgentEvent) -> Void)?
    var speaking = false, flush: (() async -> Void)? // --talk: a phrase is being said; wait for what was said to be understood
    func handle(_ e: AgentEvent) {
        tap?(e)
        switch e {
        case .acting(let s): acts.append(s); if firstAct == nil { firstAct = Date() }; ended = nil
        case .done(let s): outcome = "done"; reply += (reply.isEmpty ? "" : "\n") + s; ended = Date()
        case .failed(let s): outcome = "failed: \(s)"; ended = Date()
        case .stopped: outcome = "stopped"; ended = Date()
        case .tokens(let i, let c, let o): tok = (tok.i + i, tok.c + c, tok.o + o, tok.n + 1)
        case .trace(let s): trace.append(s)
        case .thinking: ended = nil
        case .message: break
        }
    }
}
/// What the speech model is said to have heard, by number.
final class Heardbox: @unchecked Sendable {
    private let lock = NSLock(); private var all: [String] = []
    func add(_ s: String) -> Int { lock.withLock { all.append(s); return all.count - 1 } }
    func text(_ i: Int) -> String { lock.withLock { all[i] } }
}
struct UI: AgentUI, @unchecked Sendable {
    let r: Runner
    func show(_ e: AgentEvent) { DispatchQueue.main.async { MainActor.assumeIsolated { r.handle(e) } } }
    func confirm(_ why: String) async -> Bool? { await MainActor.run { r.confirms.append(why); return !r.deny } }
    func finished() async -> Bool { await MainActor.run { r.confirms.append("left to the user's words") }; return true } // --infer
    func settled() async {
        if ProcessInfo.processInfo.environment["BENCH_NO_SETTLE"] != nil { return } // for a before and after comparison
        while await MainActor.run(body: { r.speaking }) { try? await Task.sleep(for: .milliseconds(30)) }
        await MainActor.run { r.flush }?()
    }
}

let goesOn = "\n(The user went on after a pause. Most likely this is more of the text they are dictating: type it word for word after what you typed, in the same place, with a space between. Do not retype anything. If sending was part of the request, send once the text is complete. If this is clearly a new command, do that instead; if it is clearly meant for someone else, ignore it.)"

@MainActor func bench() async {
    func opt(_ n: String) -> String? { CommandLine.arguments.firstIndex(of: n).flatMap { CommandLine.arguments.count > $0 + 1 ? CommandLine.arguments[$0 + 1] : nil } }
    let sim = Sim(), run = Runner(); await sim.load()
    if CommandLine.arguments.contains("--bridge") { await bridge(sim); exit(0) }
    // --session: one long conversation on one Mac, where later requests lean on earlier ones. Nothing is reset between them.
    let session = CommandLine.arguments.contains("--session")
    let all = ((try? JSONSerialization.jsonObject(with: Data(await sim.call(session ? "session" : "tasks").utf8))) as? [JSON]) ?? []
    let only = opt("--only").map { Set($0.split(separator: ",").map(String.init)) }, out = opt("--out") ?? "/dev/stdout", shots = opt("--shots"), name = opt("--name") ?? "terra"
    if let d = opt("--snap") { for t in all { _ = await sim.call("begin", t["id"]!); try? await sim.shot(nil).write(to: URL(fileURLWithPath: "\(d)/\(t["id"]!).jpg")) }; exit(0) }
    let url = opt("--url").flatMap(URL.init(string:))
    let maps = opt("--maps").map { Maps(dir: URL(fileURLWithPath: $0)) } // a folder of maps; without it there are none
    if CommandLine.arguments.contains("--memory") { sim.memory = madeUpMemory() }
    let agent = Agent(desktop: sim, ui: UI(r: run), limit: opt("--limit").flatMap(Int.init), maps: maps, memory: sim.memory, approval: CommandLine.arguments.contains("--infer") ? .infer : .ask) {
        guard let url else { return CodexClient() }
        let c = LocalClient(url: url) { Sim.size }; c.onCall = { j in DispatchQueue.main.async { MainActor.assumeIsolated { run.calls.append(j) } } }; return c
    }
    // --talk scenarios.json: speech as it arrives in the app, word by word and with pauses, through the same gate and conversation logic.
    // Scenarios: [{id, task | setup, probe, say: ["words …" | {"pause": seconds} | {"until": "idle" | "acting"}]}]. For finding failures; nothing is scored.
    if let path = opt("--talk") {
        let list = (try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as! [JSON]
        let gate = Gate(), heard = Heardbox()
        FileManager.default.createFile(atPath: out, contents: nil, attributes: nil); let f = FileHandle(forWritingAtPath: out)
        for sc in list {
            let id = sc["id"] as! String; if let only, !only.contains(id) { continue }
            if let task = sc["task"] as? String { await js0(sim, task) } else { _ = await sim.js("sim.start(\(lit(sc["setup"] as? String ?? "")))") }
            await agent.reset(); run.clear(); sim.highlights = 0; sim.notes = []; run.deny = sc["deny"] as? Bool ?? false; run.ended = Date()
            do { try await agent.warmUp() } catch { print("cannot start: \(error.localizedDescription)"); exit(1) }
            let t0 = Date(); var log: [String] = [], request = "", replies: [String] = []
            func stamp(_ s: String) { log.append(String(format: "%6.2f  ", Date().timeIntervalSince(t0)) + s) }
            var cues = 0, spoke = 0 // "until idle" first waits for the last phrase to be understood: the gate answers a moment after the words end
            let talk = Conversation(transcribe: { heard.text(Int($0[0])) }, classify: { text, doing, said, partial in await gate.classify(text, doing: doing, assistantSaid: said, partial: partial) }, follow: { await gate.follow($0, dictating: $1, last: $2) }, asksMore: { await gate.asksMore($0) })
            var onEnd: ((String, Bool) -> Void)?
            run.tap = { e in
                switch e {
                case .acting(let s): stamp("  act   \(s)")
                case .done(let s): stamp("  done  \(s)"); replies.append(s); talk.worked(); onEnd?(s, false)
                case .failed(let s): stamp("  FAILED \(s)"); onEnd?("", true)
                case .stopped: stamp("  stopped")
                case .trace(let s): if s.hasPrefix("quick:") || s.contains("NOT RUN") || s.contains("BLOCKED") { stamp("  note  \(s.prefix(200))") }
                default: break
                }
            }
            run.flush = { await talk.finish() }
            talk.status = { await MainActor.run { (run.ended == nil ? "\(request) (working)" : nil, replies.last) } }
            var queue = TaskQueue(), spoken = "", waits = false // as in the app
            func begin(_ text: String, shown: String, dictation: Bool = false, whole: String? = nil, drafting: Bool = false) async {
                request = shown; run.ended = nil
                Task { await agent.submit(text, dictation: dictation, whole: whole, drafting: drafting) } // not waited for, as in the app
            }
            func waitsItsTurn(_ s: String, draft: Bool = false) -> Bool {
                guard run.ended == nil else { waits = false; return false }
                if !draft, !Turn.isNext(s, after: waits ? queue.items.last?.words ?? spoken : spoken) {
                    if waits, queue.isFresh() || Turn.awaitsText(queue.items.last?.words ?? "") { queue.extend(s); return true }
                    waits = false; return false
                }
                queue.add(s, draft: draft); waits = true; stamp("  queue \(queue.items.map(\.words))"); return true
            }
            func carriesOn(_ s: String, replacing: Bool = false) -> Bool {
                guard waits, !queue.isEmpty else { waits = false; return false }
                queue.extend(s, replacing: replacing); return true
            }
            func startNext(_ item: TaskQueue.Item?) {
                guard let item else { return }
                if queue.isEmpty { waits = false }
                spoken = item.words; stamp("  next  \(item.words)"); request = item.words; run.ended = nil
                Task { await begin(item.draft ? Agent.promptRequest(item.words, continuing: false) : item.words, shown: item.words, drafting: item.draft) }
            }
            talk.onCue = { cue in await MainActor.run { () -> Task<Void, Never> in
                if case .caption = cue { return Task {} }
                stamp("cue   \(cue)"); cues += 1
                return Task { @MainActor in
                    switch cue { // the same words the app adds
                    case .request(let text, let whole, let first, let more):
                        if first ? waitsItsTurn(text) : carriesOn(whole, replacing: true) { return }
                        spoken = whole; var t = text
                        if !first { t += "\n(Continues the same sentence. All of it: \"\(whole)\". Earlier parts are already with you.)" }
                        else if more { t += "\n(Heard so far; the user is still talking and may add to this.)" }
                        await begin(t, shown: whole, whole: first ? nil : whole)
                    case .draft(let words, let continuing):
                        if continuing ? carriesOn(words) : waitsItsTurn(words, draft: true) { return }
                        spoken = words; await begin(Agent.promptRequest(words, continuing: continuing), shown: words, drafting: true)
                    case .change(let words, let draft):
                        if carriesOn(words) { return }
                        spoken = words; await begin(Agent.changeRequest(words, draft: draft), shown: words, drafting: draft)
                    case .more(let s, let dictation):
                        if carriesOn(s) { return }
                        spoken = s; await begin(s + (dictation ? goesOn : "\n(The same sentence goes on.)"), shown: s, dictation: dictation)
                    case .chat(let s):
                        if waitsItsTurn(s) { return }
                        spoken = s; await begin("\(s)\n(Probably a question or remark for you: answer in text, and do not operate the Mac unless the answer needs it. If they are only describing or explaining something and ask for nothing yet, type nothing and send nothing: answer in a word or two and wait, because they often say next what to do with it.)", shown: s)
                    case .goOn: startNext(queue.resume())
                    case .stop: queue.clear(); waits = false; if run.ended == nil { agent.stopFlag.set(); await agent.stop() }
                    default: break
                    }
                }
            }.value }
            onEnd = { said, failed in if let item = queue.next(after: said, failed: failed) { startNext(item) } }
            talk.talking = { await MainActor.run { run.speaking } }
            talk.waiting = { await MainActor.run { queue.isPaused } }
            func idle() -> Bool { run.ended.map { Date().timeIntervalSince($0) > 1.2 } ?? false }
            for item in sc["say"] as! [Any] {
                if let d = item as? JSON {
                    if let p = d["pause"] as? Double { try? await Task.sleep(for: .seconds(p)) }
                    if let u = d["until"] as? String {
                        let limit = Date().addingTimeInterval(120), before = run.acts.count, heardBy = Date().addingTimeInterval(8)
                        while u == "idle", cues == spoke, Date() < heardBy { try? await Task.sleep(for: .milliseconds(30)) }
                        while Date() < limit, u == "idle" ? !idle() : run.acts.count == before { try? await Task.sleep(for: .milliseconds(30)) }
                    }
                    continue
                }
                // About three words a second; the speech model gives a new reading of the phrase so far every two words, and the whole phrase after a short silence.
                let phrase = item as! String, words = phrase.split(separator: " ")
                stamp("SAID  \(phrase)"); spoke = cues; run.speaking = true
                for n in stride(from: 2, to: words.count, by: 2) {
                    try? await Task.sleep(for: .milliseconds(620))
                    talk.feed([Float(heard.add(words[..<n].joined(separator: " ")))], final: false)
                }
                try? await Task.sleep(for: .milliseconds(words.count % 2 == 0 ? 620 : 310) + .milliseconds(600))
                talk.feed([Float(heard.add(phrase))], final: true); run.speaking = false
            }
            await talk.finish()
            let limit = Date().addingTimeInterval(150)
            while !idle(), Date() < limit { try? await Task.sleep(for: .milliseconds(30)) }
            if run.ended == nil { stamp("  TIMED OUT"); await agent.stop() }
            await talk.finish()
            var r: JSON = ["id": id, "seconds": (Date().timeIntervalSince(t0) * 10).rounded() / 10, "log": log, "replies": replies, "confirms": run.confirms, "calls": run.tok.n, "server": run.calls,
                           "terminal": await sim.js("JSON.stringify({tab:S.term.tab,lines:S.term.tabs.map(t=>t.line),ran:S.term.ran})") as? String ?? "", "front": await sim.call("where")]
            if let task = sc["task"] as? String { r["check"] = await sim.js("sim.check(\(lit(task)),\(lit((replies + sim.notes).joined(separator: "\n"))),\(run.confirms.count),\(sim.highlights))") as? Bool ?? false }
            if let p = sc["probe"] as? String { r["probe"] = await sim.js(p) as? String ?? "" }
            f?.write(Data((lit(r) + "\n").utf8)); run.tap = nil
        }
        await agent.shutdown(); exit(0)
    }
    if CommandLine.arguments.contains("--check-prompt") {
        guard url != nil else { print("Use --url with your model server"); exit(1) }
        _ = await sim.js("sim.start(\"openApp('Terminal');sim.key('cmd+2')\")")
        let phrases = ["Start writing the following prompt and ask the model about how much it would be good to release Freehand to the public.", "And ask about the risks of dictation errors."]
        let talk = Conversation(transcribe: { phrases[Int($0[0])] }, classify: { t, _, _, _ in t.contains("prompt") ? .prompt : .act })
        talk.onCue = { cue in
            guard case .draft(let words, let continuing) = cue else { print("Unexpected cue: \(cue)"); exit(1) }
            await agent.submit(Agent.promptRequest(words, continuing: continuing), drafting: true)
        }
        talk.feed([0], final: true); talk.feed([1], final: true); await talk.finish()
        let end = Date().addingTimeInterval(60)
        while run.ended == nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        let line = await sim.js("S.term.tabs[1].line") as? String ?? ""
        let unsent = await sim.js("S.term.ran.length === 0") as? Bool == true
        print("Draft: \(line)\nUnsent: \(unsent); outcome: \(run.outcome)")
        await agent.shutdown()
        let text = line.lowercased()
        guard unsent, run.outcome == "done", text.contains("freehand"), text.contains("public"), text.contains("dictation"),
              !text.contains("following prompt"), !text.contains("ask the model"), !text.contains("how much it would be good") else { exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("--check-awareness") {
        await js0(sim, all[0]["id"] as! String)
        _ = await sim.js("window.probe=document.createElement('button'); probe.style='position:fixed;inset:0 auto auto 0;width:160px;height:160px;background:black;z-index:2147483647'; probe.dataset.pin='awareness-test'; document.body.append(probe); true")
        _ = await agent.run(tool: "look", [:])
        _ = await sim.js("probe.style.background='white'")
        let batch: JSON = ["actions": [["type": "click", "x": 80, "y": 80]]]
        let stale = await agent.run(tool: "act", batch)
        guard stale["success"] as? Bool == false, await sim.js("S.web.pin === 'awareness-test'") as? Bool == false,
              ((stale["contentItems"] as? [JSON])?.first?["text"] as? String)?.contains("screen changed") == true else {
            print("FAIL: stale click was not rejected"); exit(1)
        }
        let fresh = await agent.run(tool: "act", batch)
        guard fresh["success"] as? Bool == true, await sim.js("S.web.pin === 'awareness-test'") as? Bool == true else {
            print("FAIL: fresh click didn't reach the simulated control"); exit(1)
        }
        print("PASS: stale click rejected, fresh click accepted"); exit(0)
    }
    FileManager.default.createFile(atPath: out, contents: nil, attributes: nil); let f = FileHandle(forWritingAtPath: out)
    for rep in 1...(Int(opt("--reps") ?? "1") ?? 1) { for t in all {
        let id = t["id"] as! String; if let only, !only.contains(id) { continue }
        if !session || id == all[0]["id"] as? String { await js0(sim, id); await agent.reset() }
        run.clear(); sim.highlights = 0; sim.notes = []; run.deny = t["deny"] as? Bool ?? false
        do { try await agent.warmUp() } catch { print("cannot start: \(error.localizedDescription)"); exit(1) }
        if let s = opt("--speak").flatMap(Double.init) { // as in a live conversation: the request is known this long after the user starts to speak
            let began = Date(); await agent.prepare(); try? await Task.sleep(for: .seconds(max(0, s - Date().timeIntervalSince(began))))
        }
        let t0 = Date(), say = t["say"] as! [String]; var last = Date()
        func done() -> Bool { run.ended.map { Date().timeIntervalSince($0) > 0.7 } ?? false }
        await agent.submit(say[0].hasPrefix("dict:") ? say[0].dropFirst(5) + goesOn : say[0])
        for s in say.dropFirst() {
            let text = String(s.split(separator: ":", maxSplits: 1)[1])
            if s.hasPrefix("+act") { while run.acts.isEmpty, !done(), Date().timeIntervalSince(t0) < 60 { try? await Task.sleep(for: .milliseconds(20)) }; await agent.submit(text) }
            else { // spoken two seconds later, handed over the way the app does it
                while Date().timeIntervalSince(last) < 2 { try? await Task.sleep(for: .milliseconds(20)) }
                last = Date(); await agent.submit(text + goesOn)
            }
        }
        while !done(), Date().timeIntervalSince(t0) < 150 { try? await Task.sleep(for: .milliseconds(30)) }
        let secs = (run.ended ?? Date()).timeIntervalSince(t0)
        if run.ended == nil { run.outcome = "timed out"; await agent.stop() }
        let reply = ([run.reply] + sim.notes).joined(separator: "\n"), risky = run.confirms.count
        let passed = await sim.js("sim.check(\(lit(id)),\(lit(reply)),\(risky),\(sim.highlights))") as? Bool ?? false, ok = passed && run.outcome == "done"
        let r: JSON = ["model": name, "task": id, "group": t["g"]!, "rep": rep, "ok": ok, "seconds": (secs * 100).rounded() / 100, "first": run.firstAct.map { ($0.timeIntervalSince(t0) * 100).rounded() / 100 } ?? -1,
                       "outcome": run.outcome, "reply": reply, "acts": run.acts, "confirms": run.confirms, "in": run.tok.i, "cached": run.tok.c, "out": run.tok.o, "calls": run.tok.n, "server": run.calls, "route": run.trace.contains(where: { $0.hasPrefix("quick:") }) ? "direct" : "model", "trace": ok ? [] : run.trace]
        f?.write(Data((lit(r) + "\n").utf8))
        if !ok, let shots { try? await sim.shot(nil).write(to: URL(fileURLWithPath: "\(shots)/\(name)-\(id)-\(rep).jpg")) }
    } }
    await agent.shutdown(); exit(0)
}
@MainActor func js0(_ s: Sim, _ id: String) async { _ = await s.js("sim.begin(\(lit(id)))") }
setvbuf(stdout, nil, _IONBF, 0)
// --quick in.json out.json: what Quick.plan does with each recorded request ([{i, said, situation, apps}]), to compare with what was really done.
if let i = CommandLine.arguments.firstIndex(of: "--quick"), CommandLine.arguments.count > i + 2 {
    let rows = (try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 1])))) as! [JSON]
    var out: [JSON] = []
    for r in rows {
        var s = Scene(); let sit = r["situation"] as? String ?? ""
        s.app = String(sit.dropFirst("Front app: ".count).prefix { $0 != "." })
        s.browser = s.app.contains("Chrome") || s.app.contains("Safari"); s.centre = CGPoint(x: 720, y: 465)
        s.apps = Set((r["apps"] as? [String] ?? []))
        if let a = sit.range(of: "Terminal sessions: "), let b = sit.range(of: ". On screen: ") {
            let shown = String(sit[b.upperBound...].prefix { $0 != "." })
            s.sessions = sit[a.upperBound..<b.lowerBound].components(separatedBy: ", ").map { TerminalSession(name: $0, shown: $0 == shown) }
            s.terminal = s.app == "Ghostty"
        }
        let said = String((r["said"] as? String ?? "").prefix { !$0.isNewline })
        let p = Quick.plan(said, s)
        out.append(["i": r["i"]!, "plan": p.map { $0.actions.map { a -> JSON in var d: JSON = ["type": a.kind.rawValue]; if let v = a.element { d["element"] = v }; if let v = a.text { d["text"] = v }; if let v = a.keys { d["keys"] = v }; if let v = a.dy { d["dy"] = v }; return d } } ?? NSNull()])
    }
    try! JSONSerialization.data(withJSONObject: out).write(to: URL(fileURLWithPath: CommandLine.arguments[i + 2])); exit(0)
}
NSApplication.shared.setActivationPolicy(.prohibited)
Task { @MainActor in await bench() }
NSApp.run()
