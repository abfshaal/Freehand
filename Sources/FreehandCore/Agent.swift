import Foundation

/// Set when the user stops or takes over. Checked between and inside actions.
public final class StopFlag: @unchecked Sendable {
    private let lock = NSLock(); private var stopped = false
    private let parents: (StopFlag, StopFlag)?
    public init() { parents = nil }
    init(_ task: StopFlag, _ revision: StopFlag) { parents = (task, revision) }
    public var isSet: Bool { lock.withLock { stopped } || parents?.0.isSet == true || parents?.1.isSet == true }
    public func set() { lock.withLock { stopped = true } }
    public func clear() { lock.withLock { stopped = false } }
}

public struct Stopped: Error { public init() {} }

public protocol Desktop: Sendable {
    func context(for a: Action) async -> SafetyContext
    /// Present the pointer or badge before the last live check, never after it.
    func previewAction(_ a: Action, stop: StopFlag) async throws
    /// Returns a short result for the model.
    func perform(_ a: Action, stop: StopFlag) async throws -> String
    /// Put the cursor behind the last character of the focused input. A click puts it where the pointer was, often in the middle of a word.
    func cursorToEnd() async
    /// Wait for the screen to stop changing. Brief is used between batched actions.
    func settle(brief: Bool) async
    /// JPEG of the screen, or of a region (in screenshot pixels) at full resolution.
    func screenshot(region: CGRect?) async throws -> Data
    /// A speculative frame must not replace the reference for actual actions.
    func preview() async throws -> Data
    /// A reason to discard a model action based on the previous full-screen view.
    func changeSinceScreenshot(for a: Action) async -> String?
    /// The screen without the pointer, for telling whether an action changed anything: the pointer moving would look like a change, and it hides what is under it. nil: not available.
    func bareView() async -> VisualSnapshot?
    func readUI(query: String?) async -> String
    func situation() async -> String
    /// The app and window in front, for choosing a map.
    func place() async -> Place
    /// For requests that need no model. nil: always ask the model.
    func scene() async -> Scene?
}
extension Desktop {
    public func scene() async -> Scene? { nil }
    public func cursorToEnd() async {}
    public func place() async -> Place { Place() }
    public func previewAction(_ a: Action, stop: StopFlag) async throws {}
    public func preview() async throws -> Data { try await screenshot(region: nil) }
    public func changeSinceScreenshot(for a: Action) async -> String? { nil }
    public func bareView() async -> VisualSnapshot? { nil }
}

public protocol AgentUI: Sendable {
    func show(_ event: AgentEvent)
    /// nil: the user is still talking, so it is too early to ask.
    func confirm(_ reason: String) async -> Bool?
    /// Before something consequential is done without a question. false: the user is still talking, so what they want may change.
    func finished() async -> Bool
    /// Returns once the user is not in the middle of a sentence and what they said has been passed on.
    func settled() async
}
extension AgentUI { public func settled() async {}; public func finished() async -> Bool { true } }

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
    private var coordinator = TaskCoordinator()
    private var reply = "", working = false
    private var context = 0 // size of the conversation at the last call
    private let fixedLimit: Int? // set by a test or FREEHAND_CONTEXT; otherwise the backend says how much room it has
    private var limit: Int { fixedLimit ?? codex?.contextLimit ?? 20_000 } // above this, the next request gets a new conversation that starts from notes
    private var past: [Past] = [], task: Past?, unread = false // unread: this conversation has not been given the notes yet
    private var queued: [(text: String, dictation: Bool, whole: String?, drafting: Bool)] = [] // said before the model had even started
    private var typedInto: String?   // the terminal session that quick dictation goes to
    private var wasQuick = false, runningDirect = false
    private var untold = 0           // requests finished without the model, which it has not heard about yet
    private var priming = false
    private let maps: Maps?, memory: Memory?
    private var shares: Bool
    private let approval: Approval
    private var asks = true // what the model was told when this conversation began
    private var held: (kind: String, after: Int, old: Bool)? // a step the user had not asked for. A yes said after it allows it, in this task or the next
    private var untyped: String?       // text whose typing was cut short in this task
    private var told: Set<String> = [] // what this conversation has heard from the memory
    private var cameFrom = Place()     // where the user was when the request began
    private var wordsLead = false      // the request is a request, not text to type
    /// Maps and memory describe the user's own setup. They go to a server the user runs, and to a cloud model only if the user said so.
    private var personal: Bool { codex?.primes == true || shares }
    private var mapped: Set<String> = [] // the maps this conversation already has
    private var stale: String? // a turn that ended before its ending was announced
    public nonisolated let stopFlag = StopFlag()

    public init(desktop: Desktop, ui: AgentUI, model: String = "gpt-6.1-terra", effort: String = "low", limit: Int? = nil, maps: Maps? = nil, memory: Memory? = nil, shares: Bool = false, approval: Approval = .ask, backend: @escaping @Sendable () -> Backend = { CodexClient() }) {
        makeBackend = backend
        self.maps = maps; self.memory = memory; self.shares = shares; self.approval = approval
        fixedLimit = limit ?? ProcessInfo.processInfo.environment["FREEHAND_CONTEXT"].flatMap(Int.init)
        self.desktop = desktop; self.ui = ui; self.model = model; self.effort = effort
    }

    public var isWorking: Bool { working }
    /// The user changed whether the model may know their setup. The next request starts a conversation in which that is so.
    public func share(_ on: Bool) { shares = on; if !working { threadID = nil } }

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
            let sessions = await desktop.scene()?.sessions.isEmpty == false
            asks = approval.asks
            let r = try await codex!.request("thread/start", [
                "model": model, "serviceTier": "priority", "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never",
                "environments": [Any](), "baseInstructions": Tools.instructions(asks: asks), "dynamicTools": Tools.specs(sessions: sessions, memory: personal && memory?.isOn == true, quotes: !asks),
            ])
            threadID = (r["thread"] as? [String: Any])?["id"] as? String
            if threadID == nil { throw CodexError(message: "codex did not open a conversation") }
            context = 0; unread = true; mapped = []; told = []
            if codex!.primes, let id = threadID { Task { [codex] in _ = try? await codex?.request("turn/prime", ["threadId": id]) } } // reads the instructions once, ahead of the first request
        }
    }

    static let draftHeader = "[Freehand: compose a prompt, not verbatim dictation]", draftMore = "Continue the same draft.", draftAgain = "Rewrite the draft."
    /// The user wants what was typed for them changed: a prompt being drafted, or text they dictated.
    public static func changeRequest(_ words: String, draft: Bool) -> String {
        guard draft else { return "\(words)\n(The user is changing the text you just typed for them, not adding to it. Do not type these words themselves. That text still has the keyboard: empty it with clear, used once, and type it again in full with the change, keeping everything else that was there. If this is clearly a new command instead, do that.)" }
        return "\(draftHeader) \(draftAgain) The user is changing the prompt that is already in the focused input. First empty that input with clear, used once, then type the whole corrected prompt on one line with the type action. Keep everything the user did not change. Do not answer or carry out the prompt. Leave it unsent, unless the user's own words ask you to send, submit or run it once it is written: then press return once after typing. Words such as ‘press enter’ that belong to what the prompt asks the other AI to do are not that.\nThe change: \(words)"
    }
    static let draftStart = "Compose a clear prompt addressed directly to the other AI. Insert one line with the type action. If the input the user means is not focused yet, click it first, then type."
    static let draftOn = "\(draftMore) Its input still has the keyboard, with the cursor at the end of what is there: go on typing there with the type action. No click and no other action is needed. Type only the new material, as one line; never repeat existing text. Begin with a small letter if it carries on the last sentence."
    public static func promptRequest(_ words: String, continuing: Bool) -> String {
        "\(draftHeader) \(continuing ? draftOn : draftStart) Do nothing else. Turn the spoken ideas into natural wording and preserve all details. Leave out filler, the words that only announce the prompt (such as ‘start writing this prompt’) and framing such as ‘ask the model’. If the words announce a prompt but say nothing yet of what it should contain, type nothing and answer ‘Go on.’ Do not answer or carry out the prompt. Leave it unsent, unless the user's own words ask you to send, submit or run it once it is written: then press return once after typing. Words such as ‘press enter’ that belong to what the prompt asks the other AI to do are not that.\nSpoken ideas: \(words)"
    }

    /// A new request, or a correction if one is already running.
    /// whole: the sentence so far, if text is only the rest of a sentence that is already under way.
    public func submit(_ text: String, dictation: Bool = false, whole: String? = nil, drafting: Bool = false) async {
        do {
            if working, !stopFlag.isSet {
                // A new phrase is additive, not a correction that should cut off typing.
                if drafting { queued.append((text, dictation, whole, true)); return } // after what is being done now, also when that is not a draft: "open the terminal and start writing the following prompt …"
                guard let t = turnID else {
                    queued.append((text, dictation, whole, drafting))
                    if runningDirect, !dictation { coordinator.revise() }
                    return
                }
                // Fails if the task finished a moment ago; then this becomes a new request.
                coordinator.revise()
                coordinator.drafting = false // "send it" while the draft is still being typed is a request like any other
                if await steer(text, t) { task?.said.append(text); return }
                if stopFlag.isSet { return }
                stale = t
            }
            endTask(reply) // only if its ending was never announced
            // "Start writing a prompt" types nothing yet, so what follows is still the first of it, and its input may not have been clicked.
            let text = drafting && !coordinator.draftTyped ? text.replacingOccurrences(of: Self.draftOn, with: Self.draftStart) : text
            working = true; queued = []; reply = ""; coordinator.begin(drafting: drafting, appending: text.contains(Self.draftMore), rewriting: text.contains(Self.draftAgain)); turnID = nil
            stopFlag.clear(); ui.show(.thinking)
            freshen()
            lastUse = Date(); task = Past(said: [text])
            untyped = nil
            held = held.flatMap { $0.old ? nil : ($0.kind, 0, true) }
            wordsLead = !drafting && !dictation
            if memory?.isOn == true { cameFrom = await desktop.place() }
            // "Go to freefall" may already be done when "session and type …" follows. Going there again does no harm, so take the sentence as one.
            if !drafting, await quick(wasQuick ? whole ?? text : text, dictation: dictation) { wasQuick = true; return await drain() }
            if stopFlag.isSet { return }
            typedInto = nil; wasQuick = false
            async let shot = desktop.screenshot(region: nil)
            async let now = desktop.situation()
            try await warmUp()
            await noteFront()
            ui.show(.trace(await now))
            let notes = Past.digest(unread ? past : past.suffix(untold))
            // The model must see the exact frame used for target validation.
            let image = try await shot
            var map = await newMaps()
            if let had = personal ? memory?.note(front: cameFrom, told: &told) : nil, !had.isEmpty { map += (map.isEmpty ? "" : "\n\n") + had }
            let input = [Self.text("\(notes)\(text)\n\n[\(await now)]" + (map.isEmpty ? "" : "\n\n" + map)), ["type": "image", "url": Self.dataURL(image)]]
            if stopFlag.isSet { working = false; return }
            let r = try await codex!.request("turn/start", ["threadId": threadID!, "effort": effort, "input": input])
            unread = false; untold = 0
            let id = (r["turn"] as? [String: Any])?["id"] as? String
            if working { turnID = id }
            if stopFlag.isSet, let id { await interrupt(id); return }
            if !drafting { await drain() }
        } catch {
            working = false; turnID = nil; queued = []
            ui.show(.failed(error.localizedDescription))
        }
    }

    private func drain() async {
        let waiting = queued; queued = []
        if !waiting.isEmpty { await submit(waiting.map(\.text).joined(separator: "\n"), dictation: waiting.allSatisfy(\.dictation), whole: waiting.last?.whole, drafting: waiting.contains(where: \.drafting)) }
    }
    /// After a long break, or once the conversation is long, the next request starts a new one. The notes on what was done come along.
    private func freshen() {
        if Date().timeIntervalSince(lastUse) > 600, lastUse != .distantPast { threadID = nil; typedInto = nil; lastUse = Date() }
        if asks != approval.asks { threadID = nil } // the user changed it, and the model has to know
        compact()
    }

    /// Call when the user starts to speak. A local model spends most of each step reading the screenshot, so it can do that while they talk.
    /// Only for a server the user runs: nothing goes to a cloud model before a request is meant for it.
    public func prepare() async {
        guard !working, !priming, codex?.primes == true else { return }
        priming = true; defer { priming = false }
        freshen()
        guard (try? await warmUp()) != nil, let shot = try? await desktop.preview(), !working, let threadID, let codex else { return }
        Task { _ = try? await codex.request("turn/prime", ["threadId": threadID, "url": Self.dataURL(shot)]) }
    }

    /// Does a request without the model if it can only mean one thing (Quick). The same safety checks apply. false: ask the model.
    private func quick(_ text: String, dictation: Bool) async -> Bool {
        guard let (plan, route) = await TaskCoordinator.directPlan(text, desktop: desktop, dictation: dictation, typedInto: typedInto), !stopFlag.isSet else { return false }
        let planRevision = coordinator.revision
        runningDirect = true; defer { runningDirect = false }
        await noteFront()
        let (log, ok) = planRevision.isSet ? ("", false) : await runBatch(plan.actions, route: route)
        if stopFlag.isSet { return true }
        if planRevision.isSet {
            working = false; untold += 1; endTask("Interrupted by a correction")
            return true // drain the replacement; never retry the obsolete command through vision
        }
        let typed = plan.actions.contains { $0.text != nil && $0.kind == .session }
        // A click or a key that did not work out is worth another try with the model. Text for a terminal is not: it could land in the wrong place, or twice.
        if !ok, !typed, !coordinator.declined, !log.contains("BLOCKED") { task?.did = []; return false }
        ui.show(.trace("quick: \(log)"))
        typedInto = ok && !plan.reply.hasPrefix("Sent") ? (typed ? plan.session : typedInto == plan.session ? typedInto : nil) : nil
        let end = ok ? plan.reply : LocalClient.problem(log) ?? "Not done"
        if ok { remember() }
        working = false; lastUse = Date(); untold += 1; endTask(end); ui.show(.done(end))
        return true
    }

    /// Every call sends the whole conversation again, with every old screenshot. Once it is long, go on in a new one that starts from short notes.
    /// This needs nothing special from the model or its server, so it works the same for Codex and local models.
    private func compact() {
        guard context > limit, let old = threadID else { return }
        threadID = nil; context = 0
        if let codex { Task { _ = try? await codex.request("thread/unsubscribe", ["threadId": old]) } } // lets Codex free it; local models have nothing to free
    }
    /// Where a request led is kept with the user's words for it. A page needs a moment to say its name.
    private func remember() {
        guard let memory, memory.isOn, wordsLead, let words = task?.said.first?.prefix(while: { !$0.isNewline }), !words.isEmpty else { return }
        let from = Memory.key(cameFrom)
        Task {
            try? await Task.sleep(for: .seconds(1))
            let p = await desktop.place()
            if !working, Memory.key(p) != from { memory.saw(p, said: String(words)) }
        }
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
        stopFlag.set(); coordinator.revise(); working = false; endTask("(The user stopped this before it was finished)")
        ui.show(.stopped)
        if let t = turnID { await interrupt(t) }
    }

    public func reset() async { await stop(); threadID = nil; past = []; task = nil; typedInto = nil; untold = 0; try? await warmUp() }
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

    func notified(_ method: String, _ p: [String: Any]) async {
        guard p["threadId"] as? String == threadID else { return }
        switch method {
        case "item/completed":
            if let item = p["item"] as? [String: Any], item["type"] as? String == "agentMessage", let t = item["text"] as? String {
                reply = t; if working { ui.show(.message(t)) }
            }
        case "thread/tokenUsage/updated":
            if let u = (p["tokenUsage"] as? [String: Any])?["last"] as? [String: Any] {
                func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
                context = n("conversationTokens") > 0 ? n("conversationTokens") : n("inputTokens")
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
            } else {
                remember(); endTask(reply)
                if !queued.isEmpty, !stopFlag.isSet { return await drain() }
                ui.show(.done(reply))
            }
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
                if region == nil { await noteFront() }
                return Self.result(region == nil ? "Current screen" : "Zoomed region", image: try await desktop.screenshot(region: region))
            case "settle": await ui.settled(); return Self.result("ok")
            case "read_ui":
                if args["quiet"] == nil { ui.show(.acting("reading controls")) }
                return Self.result(await desktop.readUI(query: args["query"] as? String))
            case "act":
                // Parse everything first, so a malformed batch runs nothing.
                let raw = args["actions"] as? [[String: Any]] ?? []
                guard (1...20).contains(raw.count) else { return Self.result("Give 1 to 20 actions", ok: false) }
                let actions = try raw.map(Action.parse)
                let watch = codex?.primes == true ? await desktop.bareView() : nil // a local model is told when its step changed nothing
                let (log, ok) = await runBatch(actions)
                if stopFlag.isSet { return Self.result(log + "\nThe user stopped this task", ok: false) }
                await desktop.settle(brief: false)
                await noteFront()
                var r = Self.result(log, image: try await desktop.screenshot(region: nil), ok: ok)
                if ok, let watch, let d = await desktop.bareView().flatMap({ watch.difference(from: $0) }) { r["unchanged"] = d <= 8 } // a blinking caret is a few points
                let map = await newMaps() // the step may have led to another app
                if !map.isEmpty { r["map"] = map }
                return r
            default: return Self.result("unknown tool", ok: false)
            }
        } catch { return Self.result("\(error)", ok: false) }
    }

    /// The maps for what is in front that this conversation has not been given yet.
    private func newMaps() async -> String {
        guard let maps, personal else { return "" }
        let new = maps.maps(for: await desktop.place()).filter { mapped.insert($0.text).inserted }
        if !new.isEmpty { ui.show(.trace("maps: \(new.map(\.name).joined(separator: ", "))")) }
        return Maps.note(new)
    }

    private func noteFront() async {
        let c = await desktop.context(for: Action(.wait))
        coordinator.seenApp = c.appName
    }

    /// Text that was cut short leaves the input empty or half full. Pressing return there would send that, and the model tends to say it was sent.
    private func runBatch(_ actions: [Action], route: TaskCoordinator.Route = .vision) async -> (String, Bool) {
        let types: (Action) -> Bool = { [.type, .setValue].contains($0.kind) || ($0.kind == .session && $0.text != nil) }
        if let t = untyped, !actions.contains(where: types), actions.contains(where: { $0.kind == .key && ["return", "enter"].contains($0.keys?.lowercased() ?? "") }) {
            untyped = nil
            return ("NOT RUN: the user spoke while you were typing, so this text did not go in completely: \"\(Past.clip(t, 200))\". Nothing was sent. Look at the input, empty it if part of the text is there, and if the user still wants it, type all of it before you do this step.", false)
        }
        let cut = StopFlag(stopFlag, coordinator.revision), (log, ok) = await batch(actions, route: route)
        if ok { if actions.contains(where: types) { untyped = nil } }
        else if cut.isSet, let i = actions.indices.first(where: { types(actions[$0]) && !log.contains("\($0 + 1). \(actions[$0].kind.rawValue): ") }) { untyped = actions[i].text }
        return (log, ok)
    }
    private func batch(_ actions: [Action], route: TaskCoordinator.Route) async -> (String, Bool) {
        let cancelled = StopFlag(stopFlag, coordinator.revision)
        var log: [String] = []
        for (i, given) in actions.enumerated() {
            if cancelled.isSet { return ((log + ["Task interrupted. Replan from the latest request."]).joined(separator: "\n"), false) }
            let a = coordinator.spaced(given)
            // Checked just before each action, because earlier ones change what is in front.
            let ctx = await desktop.context(for: a)
            if let why = coordinator.stale(a, ctx) { return ((log + ["\(i + 1). NOT RUN: \(why) Remaining actions skipped."]).joined(separator: "\n"), false) }
            switch coordinator.assess(a, ctx) {
            case .allow: break
            case .block(let why): return ((log + ["\(i + 1). BLOCKED: \(why). Remaining actions skipped."]).joined(separator: "\n"), false)
            case .confirm(let why) where !approval.asks:
                let done = await ui.finished()
                if stopFlag.isSet { return (log.joined(separator: "\n"), false) }
                guard done, !cancelled.isSet else { return ((log + ["\(i + 1). \(Self.stillTalking)"]).joined(separator: "\n"), false) }
                // The quick path is worked out from the user's words alone, so there the step is what they said.
                guard route.isDirect || wants(why, a) else {
                    held = (Intent.kind(why), task?.said.count ?? 0, false); task?.did.append("not done, because the user had not asked for it: \(why)")
                    return ((log + ["\(i + 1). NOT ASKED FOR: \(why) The user's words do not plainly ask for this. If they do, do this step again with asked set to the user's exact words that ask for it. If not, leave everything ready, do not look for another route, and end with a short question, such as: Ready. Should I send it?"]).joined(separator: "\n"), false)
                }
                guard await desktop.context(for: a) == ctx else {
                    return ((log + ["\(i + 1). NOT RUN: the target changed. Review the new screenshot."]).joined(separator: "\n"), false)
                }
            case .confirm(let why):
                if coordinator.declined { return ((log + ["\(i + 1). The user already declined in this task. Stop and report."]).joined(separator: "\n"), false) }
                let yes = await ui.confirm(why)
                if stopFlag.isSet { return (log.joined(separator: "\n"), false) }
                guard let yes else { return ((log + ["\(i + 1). \(Self.stillTalking)"]).joined(separator: "\n"), false) }
                if !yes { coordinator.declined = true; task?.did.append("the user DECLINED: \(why)"); return ((log + ["\(i + 1). The user DECLINED: \(why). Stop and report."]).joined(separator: "\n"), false) }
                guard await desktop.context(for: a) == ctx else {
                    return ((log + ["\(i + 1). NOT RUN: target changed during approval. Review the new screenshot."]).joined(separator: "\n"), false)
                }
            }
            guard !cancelled.isSet else { return (log.joined(separator: "\n"), false) }
            do { try await desktop.previewAction(a, stop: cancelled) }
            catch { return ((log + ["\(i + 1). Preview interrupted: \(error)"]).joined(separator: "\n"), false) }
            if let change = await route.change(for: a, on: desktop) {
                return ((log + ["\(i + 1). NOT RUN: \(change). Remaining actions skipped. Replan from the new screenshot."]).joined(separator: "\n"), false)
            }
            guard !cancelled.isSet else {
                return ((log + ["NOT RUN: task interrupted. Replan from the latest request."]).joined(separator: "\n"), false)
            }
            ui.show(.acting(a.kind == .reopen && !ctx.targetLabel.isEmpty ? "going back to \(ctx.targetLabel)" : a.summary))
            do {
                log.append("\(i + 1). \(a.kind.rawValue): \(try await desktop.perform(a, stop: cancelled))\(Self.target(a, ctx))")
                if let s = Self.note(a, ctx) { task?.did.append(s) }
                coordinator.typed(given)
                // A draft always goes on after what is there. The click has to reach the input first: it may have to bring its pane to the front.
                if coordinator.drafting, a.kind == .click { await desktop.settle(brief: true); if !cancelled.isSet { await desktop.cursorToEnd() } }
                // The app expected in front is fixed here, not after settling: an unrelated window may appear in that interval.
                // A click brings the app it landed on to the front, but not at once, so that app is taken from the target.
                if i + 1 < actions.count, a.canChangeFocus {
                    if [.click, .drag].contains(a.kind) { coordinator.seenApp = ctx.appName } else { await noteFront() }
                }
                // Menus and popups swallow clicks while they animate away.
                if i < actions.count - 1, [.click, .drag, .key, .press, .menu, .setValue, .window, .session].contains(a.kind) { await desktop.settle(brief: true) }
            }
            catch { return ((log + ["\(i + 1). \(a.kind.rawValue) FAILED: \(error). Remaining actions skipped."]).joined(separator: "\n"), false) }
        }
        return (log.joined(separator: "\n"), true)
    }

    private static let stillTalking = "NOT RUN: the user is still talking. Their new words are in this conversation. Deal with those first, then do this step if it is still wanted."
    /// Whether the user asked for a consequential step: in their own words, or with a yes after it was held back.
    private func wants(_ why: String, _ a: Action) -> Bool {
        let said = task?.said ?? []
        if let held, held.kind == Intent.kind(why), let last = said.dropFirst(held.after).last, Intent.isYes(last) { return true }
        return Intent.asked(said, for: why, quote: a.asked, quoteOnly: coordinator.drafting)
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
        case .clear: return "cleared what was typed\(app)"
        case .say: return "told the user \"\(Past.clip(a.text!, 200))\""
        case .applescript: return "ran an AppleScript"
        case .session: return a.text.map { "typed \"\(Past.clip($0, 400))\" in the terminal session \(a.element!)" } ?? "showed the terminal session \(a.element!)"
        case .clipboardSet: return "copied \"\(Past.clip(a.text!, 100))\""
        case .reopen: return "went back to\(on)"
        case .screenshot: return "copied a picture of \(a.op == "window" ? "the front window" : a.x != nil ? "part of the screen" : "the screen") to the clipboard\(app)"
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
