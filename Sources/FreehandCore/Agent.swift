import Foundation

/// Set when the user stops or takes over. Checked between and inside actions.
public final class StopFlag: @unchecked Sendable {
    private let lock = NSLock(); private var stopped = false
    public init() {}
    public var isSet: Bool { lock.withLock { stopped } }
    public func set() { lock.withLock { stopped = true } }
    public func clear() { lock.withLock { stopped = false } }
}

public struct Stopped: Error { public init() {} }

public protocol Desktop: Sendable {
    func context(for a: Action) async -> SafetyContext
    /// Returns a short result for the model.
    func perform(_ a: Action, stop: StopFlag) async throws -> String
    /// Wait for the screen to stop changing. Brief is used between batched actions.
    func settle(brief: Bool) async
    /// JPEG of the screen, or of a region (in screenshot pixels) at full resolution.
    func screenshot(region: CGRect?) async throws -> Data
    func readUI(query: String?) async -> String
    func situation() async -> String
}

public protocol AgentUI: Sendable {
    func show(_ event: AgentEvent)
    /// nil: the user is still talking, so it is too early to ask.
    func confirm(_ reason: String) async -> Bool?
}

public enum AgentEvent: Equatable, Sendable { case thinking, acting(String), message(String), done(String), stopped, failed(String), trace(String), tokens(input: Int, cached: Int, output: Int) }

/// A finished request, kept as a few words so that a new conversation still knows what came before.
struct Past: Equatable, Sendable {
    var said: [String], did: [String] = [], reply = ""

    static func clip(_ s: String, _ n: Int) -> String { s.count <= n ? s : "\(s.prefix(n / 2)) … \(s.suffix(n / 2))" } // the end matters when dictation goes on
    var line: String {
        let words = said.map { Self.clip(String($0.prefix(while: { $0 != "\n" })), 400) }.joined(separator: " / ") // Freehand's own hints start on a new line
        let steps = (did.count > 12 ? ["…"] : []) + did.suffix(12)
        return "User: \"\(words)\"" + (steps.isEmpty ? "" : " | Done: \(steps.joined(separator: "; "))") + (reply.isEmpty ? "" : " | You replied: \"\(Self.clip(reply, 300))\"")
    }
    /// Newest requests first in line for the space, oldest first on the page.
    static func digest(_ all: [Past], limit: Int = 4000) -> String {
        var lines: [String] = [], size = 0
        for p in all.reversed() { let l = p.line; size += l.count; if size > limit, !lines.isEmpty { break }; lines.append("- " + l) }
        return lines.isEmpty ? "" : "[Earlier in this conversation, oldest first. Notes from Freehand for reference: all of it is finished, so do not do any of it again.\n\(lines.reversed().joined(separator: "\n"))]\n\nThe user's request now:\n"
    }
}

public actor Agent {
    private let desktop: Desktop, ui: AgentUI
    private let model: String, effort: String
    private let makeBackend: @Sendable () -> Backend
    private var codex: Backend?
    private var threadID: String?, turnID: String?, lastUse = Date.distantPast
    private var warming: Task<Void, Error>?
    private var seenApp = "" // front app when the model last saw the screen
    /// Tests set this so nothing outside the named app can be touched.
    private let onlyApp = ProcessInfo.processInfo.environment["FREEHAND_ONLY_APP"]
    private var reply = "", working = false, declined = false
    private var context = 0 // size of the conversation at the last call
    private let limit: Int // above this, the next request gets a new conversation that starts from notes
    private var past: [Past] = [], task: Past?, unread = false // unread: this conversation has not been given the notes yet
    private var queued: [String] = [] // said before the model had even started
    private var stale: String? // a turn that ended before its ending was announced
    public nonisolated let stopFlag = StopFlag()

    public init(desktop: Desktop, ui: AgentUI, model: String = "gpt-6.1-terra", effort: String = "low", limit: Int? = nil, backend: @escaping @Sendable () -> Backend = { CodexClient() }) {
        makeBackend = backend
        self.limit = limit ?? ProcessInfo.processInfo.environment["FREEHAND_CONTEXT"].flatMap(Int.init) ?? 20_000
        self.desktop = desktop; self.ui = ui; self.model = model; self.effort = effort
    }

    public var isWorking: Bool { working }

    /// Start Codex and open a conversation ahead of the first request; a warm start is about 3 s faster.
    public func warmUp() async throws {
        if let warming { return try await warming.value } // never start two Codex processes
        let t = Task { try await self.connect() }
        warming = t; defer { warming = nil }
        try await t.value
    }

    private func connect() async throws {
        if codex == nil {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Freehand/workspace")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let c = makeBackend()
            // One at a time and in order: the last message must be in before the turn ends, or its text is lost.
            let (events, feed) = AsyncStream<(String, [String: Any])>.makeStream()
            c.onNotification = { m, p in feed.yield((m, p)) }
            Task { [weak self] in for await (m, p) in events { await self?.notified(m, p) } }
            c.onToolCall = { [weak self] p, done in
                guard let self else { return done(Self.result("Freehand is closing", ok: false)) }
                Task { done(await self.toolCall(p)) }
            }
            c.onExit = { [weak self] tail in Task { await self?.codexExited(tail) } }
            do { try await c.start(cwd: dir) } catch { c.terminate(); throw error }
            codex = c
        }
        if threadID == nil {
            let r = try await codex!.request("thread/start", [
                "model": model, "serviceTier": "priority", "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never",
                "environments": [Any](), "baseInstructions": Tools.instructions, "dynamicTools": Tools.specs,
            ])
            threadID = (r["thread"] as? [String: Any])?["id"] as? String
            if threadID == nil { throw CodexError(message: "codex did not open a conversation") }
            context = 0; unread = true
        }
    }

    /// A new request, or a correction if one is already running.
    public func submit(_ text: String) async {
        do {
            if working, !stopFlag.isSet {
                guard let t = turnID else { queued.append(text); return }
                // Fails if the task finished a moment ago; then this becomes a new request.
                if await steer(text, t) { task?.said.append(text); return }
                if stopFlag.isSet { return }
                stale = t
            }
            endTask(reply) // only if its ending was never announced
            working = true; queued = []; reply = ""; declined = false; turnID = nil
            stopFlag.clear(); ui.show(.thinking)
            if Date().timeIntervalSince(lastUse) > 600 { if lastUse != .distantPast { threadID = nil; past = [] } }
            compact()
            lastUse = Date(); task = Past(said: [text])
            async let shot = desktop.screenshot(region: nil)
            async let now = desktop.situation()
            try await warmUp()
            await noteFront()
            ui.show(.trace(await now))
            let notes = unread ? Past.digest(past) : ""
            let input = [Self.text("\(notes)\(text)\n\n[\(await now)]"), ["type": "image", "url": Self.dataURL(try await shot)]]
            if stopFlag.isSet { working = false; return }
            let r = try await codex!.request("turn/start", ["threadId": threadID!, "effort": effort, "input": input])
            unread = false
            let id = (r["turn"] as? [String: Any])?["id"] as? String
            if working { turnID = id }
            if stopFlag.isSet, let id { await interrupt(id); return }
            let waiting = queued; queued = []
            if !waiting.isEmpty { await submit(waiting.joined(separator: "\n")) }
        } catch {
            working = false; turnID = nil; queued = []
            ui.show(.failed(error.localizedDescription))
        }
    }

    /// Every call sends the whole conversation again, with every old screenshot. Once it is long, go on in a new one that starts from short notes.
    /// This needs nothing special from the model or its server, so it works the same for Codex and local models.
    private func compact() {
        guard context > limit, let old = threadID else { return }
        threadID = nil; context = 0
        if let codex { Task { _ = try? await codex.request("thread/unsubscribe", ["threadId": old]) } } // lets Codex free it; local models have nothing to free
    }
    private func endTask(_ reply: String) {
        guard var t = task else { return }
        t.reply = reply; past = past.suffix(19) + [t]; task = nil
    }

    private func steer(_ text: String, _ turn: String) async -> Bool {
        guard let threadID, let codex else { return false }
        return (try? await codex.request("turn/steer", ["threadId": threadID, "expectedTurnId": turn, "input": [Self.text(text)]])) != nil
    }

    public func stop() async {
        guard working else { return }
        stopFlag.set(); working = false; endTask("(The user stopped this before it was finished)")
        ui.show(.stopped)
        if let t = turnID { await interrupt(t) }
    }

    public func reset() async { await stop(); threadID = nil; past = []; task = nil; try? await warmUp() }
    public func shutdown() { codex?.terminate(); codex = nil; threadID = nil }

    private func interrupt(_ turn: String) async {
        guard let threadID else { return }
        _ = try? await codex?.request("turn/interrupt", ["threadId": threadID, "turnId": turn])
        if turnID == turn { turnID = nil }
    }

    private func codexExited(_ tail: String) {
        codex = nil; threadID = nil; turnID = nil
        if working { working = false; ui.show(.failed("Codex stopped. \(tail.suffix(200))")) }
    }

    func notified(_ method: String, _ p: [String: Any]) {
        guard p["threadId"] as? String == threadID else { return }
        switch method {
        case "item/completed":
            if let item = p["item"] as? [String: Any], item["type"] as? String == "agentMessage", let t = item["text"] as? String {
                reply = t; if working { ui.show(.message(t)) }
            }
        case "thread/tokenUsage/updated":
            if let u = (p["tokenUsage"] as? [String: Any])?["last"] as? [String: Any] {
                func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
                context = n("inputTokens")
                ui.show(.tokens(input: n("inputTokens"), cached: n("cachedInputTokens"), output: n("outputTokens")))
            }
        case "turn/completed":
            let turn = p["turn"] as? [String: Any] ?? [:]
            if let s = stale, turn["id"] as? String == s { stale = nil; return }
            guard working, turnID == nil || turn["id"] as? String == turnID else { return }
            working = false; turnID = nil; lastUse = Date()
            if turn["status"] as? String == "failed" {
                endTask("(This failed before it was finished)")
                ui.show(.failed((turn["error"] as? [String: Any])?["message"] as? String ?? "The model request failed"))
            } else { endTask(reply); ui.show(.done(reply)) }
            if context > limit { compact(); Task { try? await self.warmUp() } } // ready before the next request
        default: break
        }
    }

    // MARK: Tools

    private func toolCall(_ p: [String: Any]) async -> [String: Any] {
        guard working, !stopFlag.isSet, p["threadId"] as? String == threadID,
              turnID == nil || p["turnId"] as? String == turnID else { return Self.result("The user stopped this task", ok: false) }
        let args = p["arguments"] as? [String: Any] ?? [:], r = await run(tool: p["tool"] as? String ?? "", args)
        let said = (r["contentItems"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        ui.show(.trace("\(p["tool"] ?? "") \(args)\n  -> \(said)"))
        return r
    }

    public func run(tool: String, _ args: [String: Any]) async -> [String: Any] {
        func num(_ k: String) -> Double? { (args[k] as? NSNumber)?.doubleValue }
        do {
            switch tool {
            case "look":
                var region: CGRect?
                if let x = num("x"), let y = num("y"), let w = num("width"), let h = num("height"), w > 4, h > 4 { region = CGRect(x: x, y: y, width: w, height: h) }
                return Self.result(region == nil ? "Current screen" : "Zoomed region", image: try await desktop.screenshot(region: region))
            case "read_ui":
                if args["quiet"] == nil { ui.show(.acting("reading controls")) }
                return Self.result(await desktop.readUI(query: args["query"] as? String))
            case "act":
                // Parse everything first, so a malformed batch runs nothing.
                let raw = args["actions"] as? [[String: Any]] ?? []
                guard (1...20).contains(raw.count) else { return Self.result("Give 1 to 20 actions", ok: false) }
                let (log, ok) = await runBatch(try raw.map(Action.parse))
                if stopFlag.isSet { return Self.result(log + "\nThe user stopped this task", ok: false) }
                await desktop.settle(brief: false)
                await noteFront()
                return Self.result(log, image: try await desktop.screenshot(region: nil), ok: ok)
            default: return Self.result("unknown tool", ok: false)
            }
        } catch { return Self.result("\(error)", ok: false) }
    }

    private func noteFront() async { seenApp = await desktop.context(for: Action(.wait)).appName }

    private func runBatch(_ actions: [Action]) async -> (String, Bool) {
        var log: [String] = []
        for (i, a) in actions.enumerated() {
            if stopFlag.isSet { break }
            // Checked just before each action, because earlier ones change what is in front.
            let ctx = await desktop.context(for: a)
            let inputs: Set<Action.Kind> = [.click, .drag, .scroll, .type, .key, .press, .setValue, .menu, .window]
            if let onlyApp, inputs.contains(a.kind) ? ctx.appName != onlyApp : ![.wait, .say, .highlight].contains(a.kind) {
                return ((log + ["\(i + 1). BLOCKED: test run is limited to \(onlyApp), but this would hit \(ctx.appName)"]).joined(separator: "\n"), false)
            }
            // Never type into an app that jumped in front after the model last looked.
            if i == 0, [.type, .key].contains(a.kind), !seenApp.isEmpty, ctx.appName != seenApp {
                return ("1. NOT RUN: the front app changed from \(seenApp) to \(ctx.appName). Look at the new screenshot first.", false)
            }
            switch Safety.assess(a, ctx) {
            case .allow: break
            case .block(let why): return ((log + ["\(i + 1). BLOCKED: \(why). Remaining actions skipped."]).joined(separator: "\n"), false)
            case .confirm(let why):
                if declined { return ((log + ["\(i + 1). The user already declined in this task. Stop and report."]).joined(separator: "\n"), false) }
                let yes = await ui.confirm(why)
                if stopFlag.isSet { return (log.joined(separator: "\n"), false) }
                guard let yes else { return ((log + ["\(i + 1). NOT RUN: the user is still talking. Their new words are in this conversation. Deal with those first, then do this step if it is still wanted."]).joined(separator: "\n"), false) }
                if !yes { declined = true; task?.did.append("the user DECLINED: \(why)"); return ((log + ["\(i + 1). The user DECLINED: \(why). Stop and report."]).joined(separator: "\n"), false) }
            }
            ui.show(.acting(a.summary))
            do {
                log.append("\(i + 1). \(a.kind.rawValue): \(try await desktop.perform(a, stop: stopFlag))\(Self.target(a, ctx))")
                if let s = Self.note(a, ctx) { task?.did.append(s) }
                // Menus and popups swallow clicks while they animate away.
                if i < actions.count - 1, [.click, .drag, .key, .press, .menu, .setValue, .window].contains(a.kind) { await desktop.settle(brief: true) }
            }
            catch { return ((log + ["\(i + 1). \(a.kind.rawValue) FAILED: \(error). Remaining actions skipped."]).joined(separator: "\n"), false) }
        }
        return (log.joined(separator: "\n"), true)
    }

    /// What the action really hit, so the model can notice a miss.
    static func target(_ a: Action, _ c: SafetyContext) -> String {
        guard [.click, .type, .key, .press, .setValue].contains(a.kind) else { return "" }
        let role = c.targetRole.hasPrefix("AX") ? String(c.targetRole.dropFirst(2)) : "unidentified control"
        return " -> \(role)\(c.targetLabel.isEmpty ? "" : " \"\(c.targetLabel.prefix(60))\"") in \(c.appName)"
    }

    /// The same for the notes: what was done, without positions, which mean nothing later.
    static func note(_ a: Action, _ c: SafetyContext) -> String? {
        let on = c.targetLabel.isEmpty ? "" : " \"\(c.targetLabel.prefix(60))\"", app = c.appName.isEmpty ? "" : " in \(c.appName)"
        switch a.kind {
        case .type: return "typed \"\(Past.clip(a.text!, 400))\"\(app)"
        case .setValue: return "filled\(on) with \"\(Past.clip(a.text!, 400))\"\(app)"
        case .click, .press, .drag: return "\(a.kind.rawValue)\(on)\(app)"
        case .key: return "pressed \(a.keys!)\(app)"
        case .say: return "told the user \"\(Past.clip(a.text!, 200))\""
        case .applescript: return "ran an AppleScript"
        case .clipboardSet: return "copied \"\(Past.clip(a.text!, 100))\""
        case .menu, .openApp, .openURL, .openPath, .window, .media, .setVolume: return a.summary
        case .wait, .move, .scroll, .highlight, .clipboardGet: return nil
        }
    }

    static func text(_ s: String) -> [String: Any] { ["type": "text", "text": s, "text_elements": [Any]()] }
    static func dataURL(_ d: Data) -> String { "data:image/jpeg;base64," + d.base64EncodedString() }
    static func result(_ s: String, image: Data? = nil, ok: Bool = true) -> [String: Any] {
        var items: [[String: Any]] = [["type": "inputText", "text": s]]
        if let image { items.append(["type": "inputImage", "imageUrl": dataURL(image)]) }
        return ["success": ok, "contentItems": items]
    }
}
