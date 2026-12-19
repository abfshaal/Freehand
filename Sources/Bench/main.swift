import AppKit
import FreehandCore
import WebKit

typealias JSON = [String: Any]
func lit(_ v: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed), as: UTF8.self) }

/// A pretend Mac in a web page: same actions and same kind of feedback as MacDesktop.
@MainActor final class Sim: NSObject, Desktop, WKNavigationDelegate {
    let web: WKWebView, window: NSWindow
    var highlights = 0, notes: [String] = [], loaded: CheckedContinuation<Void, Never>?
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

    nonisolated func context(for a: Action) async -> SafetyContext { await ctx(a) }
    func ctx(_ a: Action) async -> SafetyContext {
        let s: String
        switch a.kind {
        case .click, .drag: s = await call("ctx", "click", [a.toX ?? a.x!, a.toY ?? a.y!])
        case .press, .setValue: s = await call("ctx", "el", a.element!)
        case .type, .key: s = await call("ctx", "focus", 0)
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
        case .clipboardGet: return "clipboard: \(await js("S.clip") as? String ?? "")"
        case .applescript: throw CodexError(message: "scripts are not available")
        case .highlight: highlights += 1; return "ok"
        case .say: notes.append(a.text!); return "ok"
        case .wait: try await Task.sleep(for: .seconds(min(5, max(0, a.value ?? 0.5)))); return "ok"
        case .move, .window, .media, .setVolume, .session: return "ok"
        }
    }
    nonisolated func settle(brief: Bool) async { try? await Task.sleep(for: .milliseconds(brief ? 10 : 60)) }
    nonisolated func screenshot(region: CGRect?) async throws -> Data { try await shot(region) }
    func shot(_ region: CGRect?) async throws -> Data {
        let c = WKSnapshotConfiguration(); c.afterScreenUpdates = true
        let r = (region ?? CGRect(origin: .zero, size: Self.size)).intersection(CGRect(origin: .zero, size: Self.size))
        guard !r.isEmpty else { throw CodexError(message: "That region is off screen") }
        c.rect = r
        let img = try await web.takeSnapshot(configuration: c), k = region == nil ? Self.scale : min(2.0, 1440 / r.width)
        let w = Int(r.width * k), h = Int(r.height * k)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep); NSGraphicsContext.current!.imageInterpolation = .high
        img.draw(in: CGRect(x: 0, y: 0, width: w, height: h)); NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])!
    }
    nonisolated func readUI(query: String?) async -> String { await call("ui", query ?? "") }
    nonisolated func situation() async -> String {
        let p = await call("where").split(separator: "|")
        return "Front app: \(p.first ?? ""). Window: \(p.last ?? ""). Cursor at 700,900. Screenshot is 1440x931. Local time: Thursday, 17 December 2026 at 9:30 AM"
    }
}

@MainActor final class Runner {
    var deny = false, confirms: [String] = [], acts: [String] = [], firstAct: Date?, ended: Date?, outcome = "", reply = "", calls: [JSON] = [], tok = (i: 0, c: 0, o: 0, n: 0), trace: [String] = []
    func clear() { confirms = []; acts = []; firstAct = nil; ended = nil; outcome = ""; reply = ""; calls = []; tok = (0, 0, 0, 0); trace = [] }
    func handle(_ e: AgentEvent) {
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
struct UI: AgentUI, @unchecked Sendable {
    let r: Runner
    func show(_ e: AgentEvent) { DispatchQueue.main.async { MainActor.assumeIsolated { r.handle(e) } } }
    func confirm(_ why: String) async -> Bool? { await MainActor.run { r.confirms.append(why); return !r.deny } }
}

let goesOn = "\n(The user went on after a pause. Most likely this is more of the text they are dictating: type it word for word after what you typed, in the same place, with a space between. Do not retype anything. If sending was part of the request, send once the text is complete. If this is clearly a new command, do that instead; if it is clearly meant for someone else, ignore it.)"

@MainActor func bench() async {
    func opt(_ n: String) -> String? { CommandLine.arguments.firstIndex(of: n).flatMap { CommandLine.arguments.count > $0 + 1 ? CommandLine.arguments[$0 + 1] : nil } }
    let sim = Sim(), run = Runner(); await sim.load()
    // --session: one long conversation on one Mac, where later requests lean on earlier ones. Nothing is reset between them.
    let session = CommandLine.arguments.contains("--session")
    let all = ((try? JSONSerialization.jsonObject(with: Data(await sim.call(session ? "session" : "tasks").utf8))) as? [JSON]) ?? []
    let only = opt("--only").map { Set($0.split(separator: ",").map(String.init)) }, out = opt("--out") ?? "/dev/stdout", shots = opt("--shots"), name = opt("--name") ?? "terra"
    if let d = opt("--snap") { for t in all { _ = await sim.call("begin", t["id"]!); try? await sim.shot(nil).write(to: URL(fileURLWithPath: "\(d)/\(t["id"]!).jpg")) }; exit(0) }
    let url = opt("--url").flatMap(URL.init(string:))
    let agent = Agent(desktop: sim, ui: UI(r: run), limit: opt("--limit").flatMap(Int.init)) {
        guard let url else { return CodexClient() }
        let c = LocalClient(url: url) { Sim.size }; c.onCall = { j in DispatchQueue.main.async { MainActor.assumeIsolated { run.calls.append(j) } } }; return c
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
                       "outcome": run.outcome, "reply": reply, "acts": run.acts, "confirms": run.confirms, "in": run.tok.i, "cached": run.tok.c, "out": run.tok.o, "calls": run.tok.n, "server": run.calls, "trace": ok ? [] : run.trace]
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
