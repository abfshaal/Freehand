import Foundation

/// What differs between open models: how they give coordinates, how many screenshots they handle, and request settings.
public struct LocalProfile: Sendable {
    public var pixels = false          // coordinates in screenshot pixels instead of 0-1000
    public var keep = 2, limit = 8     // at `limit` screenshots, drop back to `keep`. Dropping rarely keeps the server's prompt cache useful.
    /// How many screenshots of this size fit the server's context beside the instructions: about one token per 1024 pixels, and 18,000 tokens for pictures out of the 32,768 our vLLM servers allow.
    public func limit(for s: CGSize) -> Int { min(limit, max(keep + 1, Int(18_000 * 1024 / max(1, s.width * s.height)))) }
    public var pictureFirst = false    // the screenshot comes before the request, so the server can read it while the user still speaks. Off: Inkling then thinks longer and follows the request less exactly
    public var rules = ""              // added to the instructions
    public var body = "{}"             // merged into each request, as JSON
    public var help = LocalHelp()      // extra help for models that need it (LocalHelp.swift). Off by default.
    public init() {}
    /// Settings found by testing. Anything else gets the defaults.
    public static func named(_ model: String) -> LocalProfile {
        var p = LocalProfile(); let m = model.lowercased(), env = ProcessInfo.processInfo.environment
        if m.contains("holo") { p.keep = 2; p.limit = 3 }
        if m.contains("inkling") { p.pixels = true; p.limit = 6; p.rules = "- In a terminal, type the text the user asked for and stop there: no return unless they said to send or run it. Then call answer at once. Never wait to see what a command or a coding agent does with it, unless the user asked what it says."; p.body = #"{"tool_choice":"auto","chat_template_kwargs":{"reasoning_effort":"none"}}"# }
        // Qwen4-35B-A3B on vLLM, tested 18 December 2026. Left alone it keeps clicking what is in front when the answer is in another app; with this it passed 72 of 72.
        if m.contains("qwen4") {
            p.body = #"{"chat_template_kwargs":{"reasoning_effort":"none"}}"#; p.help.notice = true; p.help.retryTemperature = 0.6
            p.rules = """
            - Notes and lists the user calls theirs ("my shopping list", "my books note") are in the Notes app. Messages, bills and invoices from other people or companies are in Mail. Open that app first, whatever is in front now.
            - If a step changed nothing, do not repeat it: do something different.
            - Copy text such as numbers and codes exactly as the screen shows them, character by character. Never write one from memory.
            - To copy something you can read on screen, call clipboard_set with its exact text. Do it first, while it is still in front of you: once you open another app you cannot see it any more. Never drag over text to select it and never press cmd+c for it; in a terminal both fail.
            - "Copy this and paste it there" is one job, finished only when the text is in the other place: clipboard_set, go there, click the field, press_key cmd+v. To open a copied web address: clipboard_set, open the browser, press_key cmd+l (cmd+t first if a new tab was asked for), press_key cmd+v, press_key return, all in one reply. Opening the app is never the end of it.
            - "Paste" with nothing new to copy means press_key cmd+v: what was copied earlier is still on the clipboard. Never type an address or a code that you cannot see on screen or in these notes.
            """
        }
        if let c = env["FREEHAND_LOCAL_COORDS"] { p.pixels = c == "pixels" }
        if let b = env["FREEHAND_LOCAL_BODY"] { p.body = b }
        p.tuneHelp(model: m, env: env)
        return p
    }
}

/// Runs an open model behind any OpenAI-compatible server (llama.cpp, vLLM), using the same tools as Terra. Nothing leaves your own machines.
public final class LocalClient: Backend, @unchecked Sendable {
    public typealias JSON = [String: Any]
    public var onNotification: ((String, JSON) -> Void)?, onToolCall: ((JSON, @escaping (JSON) -> Void) -> Void)?, onExit: ((String) -> Void)?
    private let url: URL, size: @Sendable () -> CGSize
    private var model = ""
    var profile = LocalProfile()
    var reviewed: Set<String> = []
    var request = "", lastTyped: String? // what the user asked for last, and the text just typed for it
    var imageSize: CGSize { size() }
    var currentThread: String { lock.withLock { threadID } }
    /// Server timings of each call, for measurements.
    public var onCall: ((JSON) -> Void)?
    private let lock = NSLock()
    private var history: [JSON] = [], tools: [JSON] = [], threadID = "", steers: [String] = [], loop: Task<Void, Never>?, asking: Task<(Data, URLResponse), Error>?
    private var primer: (image: String, task: Task<Void, Never>)?
    public let primes = true
    private var window = 32_768 // tokens the server takes in one request; it says so in its model list
    /// Room for the reply and for the text one more request can add is left free.
    public var contextLimit: Int? { window - 2048 - 4000 }

    public init(url: URL, profile: LocalProfile? = nil, imageSize: @escaping @Sendable () -> CGSize) {
        self.url = url; size = imageSize; if let profile { self.profile = profile }
    }
    public func start(cwd: URL) async throws {
        guard let card = await Self.card(url) else { throw CodexError(message: "The local model is not reachable at \(url.absoluteString)") }
        model = card["id"] as? String ?? "local"
        if let n = (card["max_model_len"] as? NSNumber)?.intValue, n >= 16_384 { window = n }
        profile = .named(model)
    }
    /// What the server says about the model it serves; nil when it does not answer.
    private static func card(_ url: URL) async -> JSON? {
        var r = URLRequest(url: url.appendingPathComponent("models"), timeoutInterval: 5); r.httpMethod = "GET"; r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, x) = try? await URLSession.shared.data(for: r), (x as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (((try? JSONSerialization.jsonObject(with: d)) as? JSON)?["data"] as? [JSON])?.first ?? [:]
    }
    /// The name of the model the server runs right now; nil when it does not answer.
    public static func served(_ url: URL) async -> String? { await card(url).map { $0["id"] as? String ?? "unnamed model" } }
    public func terminate() { lock.withLock { loop?.cancel(); loop = nil } }

    public func request(_ method: String, _ p: JSON) async throws -> JSON {
        switch method {
        case "thread/start":
            let id = UUID().uuidString
            let offered = String(describing: p["dynamicTools"] ?? ""), flat = Self.flatTools(pixels: profile.pixels, sessions: offered.contains("session{"), memory: offered.contains("reopen{"), quotes: offered.contains(Tools.askedField))
            let specs = (profile.help.zoom ? Self.withTarget(flat) : flat) + (p["dynamicTools"] as? [JSON] ?? []).filter { $0["name"] as? String != "act" }.map { t -> JSON in
                ["type": "function", "function": ["name": t["name"]!, "description": t["description"]!, "parameters": t["inputSchema"]!] as JSON]
            }
            let answer: JSON = ["type": "function", "function": ["name": "answer", "description": "Finish the task, or reply to the user, in one short sentence.",
                "parameters": ["type": "object", "properties": ["content": ["type": "string"]], "required": ["content"]] as JSON] as JSON]
            let sys = (p["baseInstructions"] as? String ?? "") + "\n- Use one tool call per action. Every reply costs the user seconds, so put all the steps you can already see into one reply; they run in order and you then get one new screenshot. For a form that means click, type, click, type and the final click in the same reply. Stop and look only when the next place to click is not on the screen yet.\n- All x, y, width and height values are integers \(profile.pixels ? "in pixels of the full screenshot, which is \(Int(size().width)) wide and \(Int(size().height)) high" : "from 0 to 1000, relative to the full screenshot").\n- Type dictated text in full: keep every word of the text itself, including its first ones such as please. The words that asked you for it (\"insert the following prompt\", \"tell the session that\") are not part of the text.\n- If what the user names is not there after one good look, do not keep searching: call answer and say so.\n- One wait is enough. If the screen still looks the same, the action may already have worked: carry on.\n- Typing is not sending. In a terminal, chat or message box, press return only if the user asked to send or run it. When the user asks you to write, start or draft a prompt for another model or coding agent, word it well, type it without the words that announced it, and leave it unsent unless they asked you to send it.\n- Always end with an answer that has text in it; if the user asked a question, the answer is in there.\n- Keep thinking very short. For a password, do the other steps, leave that field, and tell the user to type it.\n- When finished, call answer." + (profile.rules.isEmpty ? "" : "\n" + profile.rules) + (profile.help.rules.isEmpty ? "" : "\n" + profile.help.rules)
            lock.withLock { loop?.cancel(); threadID = id; tools = specs.filter { !profile.help.without.contains(($0["function"] as? JSON)?["name"] as? String ?? "") } + [answer]; steers = []; history = [["role": "system", "content": sys]] }
            return ["thread": ["id": id]]
        case "turn/start":
            let turn = UUID().uuidString, input = p["input"] as? [JSON] ?? []
            let text = input.compactMap { $0["text"] as? String }.joined(separator: "\n"), img = input.compactMap { $0["url"] as? String }.first
            let old = lock.withLock { () -> Task<Void, Never>? in defer { loop = nil }; return loop }
            old?.cancel(); await old?.value
            lock.withLock { if let p = primer, !p.image.isEmpty, p.image != img { p.task.cancel() }; primer = nil } // reading an outdated picture would only hold this up
            request = text.components(separatedBy: "\n\n[").first ?? text; lastTyped = nil; reviewed = []
            lock.withLock {
                history.append(Self.user(toModel(profile.help.dictation ? Self.dictationHint(text) : text), img, pictureFirst: profile.pictureFirst))
                loop = Task { await self.run(turn) }
            }
            return ["turn": ["id": turn]]
        case "turn/prime": // the start of the next request, so that the server has read it by the time the rest is known
            let img = p["url"] as? String, id = p["threadId"] as? String
            guard let (h, t) = lock.withLock({ () -> ([JSON], [JSON])? in
                guard loop == nil, id == threadID else { return nil }
                return (Self.trimmed(history + [Self.user("", profile.pictureFirst ? img : nil, pictureFirst: true)], keep: profile.keep, limit: profile.limit(for: size())), tools)
            }), let body = try? payload(h, t, ["max_tokens": 1]) else { return [:] }
            var r = URLRequest(url: url.appendingPathComponent("chat/completions"), timeoutInterval: 60)
            r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = body
            let job = Task { _ = try? await URLSession.shared.data(for: r) }
            lock.withLock { primer?.task.cancel(); primer = (img ?? "", job) }
            return [:]
        case "turn/steer":
            let t = (p["input"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            try lock.withLock { if loop == nil { throw CodexError(message: "no active turn") }; steers.append(t); asking?.cancel() } // the reply being made knows nothing of this
            return [:]
        case "turn/interrupt": lock.withLock { loop?.cancel() }; return [:]
        default: throw CodexError(message: "unsupported \(method)")
        }
    }

    /// One simple tool per action; the nested batch format Terra uses makes small models write invalid JSON.
    static func flatTools(pixels: Bool = false, sessions: Bool = false, memory: Bool = false, quotes: Bool = false) -> [JSON] {
        func t(_ name: String, _ desc: String, _ req: [String: String], _ opt: [String: String] = [:], risk: Bool = true) -> JSON {
            var props: JSON = !risk ? [:] : ["risk": ["type": "string", "description": "Only if this sends, posts, buys, deletes or changes an account: say which"]]
            if risk, quotes { props["asked"] = ["type": "string", "description": Tools.askedField] }
            for (k, v) in req.merging(opt, uniquingKeysWith: { a, _ in a }) {
                props[k] = v == "coord" ? (pixels ? ["type": "integer", "minimum": 0] : ["type": "integer", "minimum": 0, "maximum": 1000]) as JSON : v == "list" ? ["type": "array", "items": ["type": "string"]] as JSON : ["type": v] as JSON
            }
            return ["type": "function", "function": ["name": name, "description": desc, "parameters": ["type": "object", "properties": props, "required": req.keys.sorted()] as JSON] as JSON]
        }
        let xy = ["x": "coord", "y": "coord"]
        return [
            t("click", "Click at a point", xy, ["button": "string", "count": "integer"]),
            t("drag", "Drag from one point to another, to move or resize something. Not for selecting text: text you can read on screen is typed where it should go, not copied", xy.merging(["to_x": "coord", "to_y": "coord"]) { a, _ in a }),
            t("scroll", "Scroll at a point. Positive dy scrolls down, in pixels", xy.merging(["dy": "integer"]) { a, _ in a }),
            t("type", "Type these characters into the focused field, exactly as given. Only for text: a key or shortcut such as return or cmd+t goes through press_key", ["text": "string"]),
            t("clear_typed", "Empty everything typed in the focused input, in any app, terminal or agent chat. The way to clear, delete or scratch what is typed, and what \"clear the chat\" or \"clear the prompt\" means in a terminal", [:], risk: false),
            t("press_key", "Press a keyboard key or shortcut, such as return, escape, down or cmd+t. After typing, do not press return unless the user asked to send, run or search", ["keys": "string"]),
            t("open_app", "Open or switch to an app by name", ["text": "string"]),
            t("open_url", "Open a web address", ["text": "string"]),
            t("clipboard_set", "Copy: put this text on the clipboard, exactly as you read it on screen. Paste it later with press_key cmd+v", ["text": "string"]),
            t("screenshot", "Take a screenshot: copies a picture to the clipboard, to paste with press_key cmd+v. With no arguments it is the whole screen, which is the usual way; with x, y, width and height, that area; with op window, only the front window", [:], ["x": "coord", "y": "coord", "width": "coord", "height": "coord", "op": "string"], risk: false),
            t("save_screenshot", "Save a picture of the whole screen as a file, only when the user says to save it or asks for a file. Otherwise use screenshot", [:], risk: false),
            t("menu", "Choose a menu bar item in the front app, such as [\"File\", \"New Window\"]", ["path": "list"]),
            t("press_control", "Press a button or other control in the window, by the id read_ui listed for it. Only after read_ui", ["element": "string"]),
            t("set_value", "Fill a field by its id from read_ui", ["element": "string", "text": "string"]),
            t("open_path", "Open a file or folder of the user, such as ~/Downloads", ["text": "string"]),
            t("media", "Control what is playing, whichever app is in front: playpause, next, previous, or mute to turn the sound off or on", ["op": "string"]),
            t("set_volume", "Set the sound volume, 0 to 100", ["value": "number"]),
            t("clipboard_get", "Read what is on the clipboard", [:], risk: false),
            t("window", "Arrange the front window: left, right, maximize, center, minimize, close or fullscreen", ["op": "string"]),
            t("highlight", "Point something out to the user on screen", xy, ["text": "string"]),
            t("say", "Tell the user something while you keep working", ["text": "string"]),
            t("wait", "Wait some seconds", ["value": "number"]),
        ] + (sessions ? [t("session", "Show one of the user's terminal sessions, by its name in the list of sessions, and type text there if given. Use this instead of looking for a session on screen", ["element": "string"], ["text": "string"])] : [])
          + (memory ? [t("reopen", "Go back to something in the list of what the user had open before, by its id there, such as m12. Goes to its open tab or window, or opens it again if it was closed. Works from any app: do not open the app or look for the tab first", ["element": "string"], risk: false)] : [])
    }
    /// llama.cpp sometimes hands back Inkling's tool call as plain text: name<|content_invoke_tool_json|>{"name":…,"args":{…}}
    static func leaked(_ s: String) -> (JSON, String)? {
        guard let r = s.range(of: "<|content_invoke_tool_json|>") else { return nil }
        var depth = 0, quoted = false, skip = false, end: String.Index?
        for i in s[r.upperBound...].indices {
            let c = s[i]
            if skip { skip = false } else if c == "\\" { skip = true } else if c == "\"" { quoted.toggle() }
            else if !quoted, c == "{" { depth += 1 } else if !quoted, c == "}" { depth -= 1; if depth == 0 { end = i; break } }
        }
        guard let end, let o = (try? JSONSerialization.jsonObject(with: Data(s[r.upperBound...end].utf8))) as? JSON, let name = o["name"] as? String,
              let a = try? JSONSerialization.data(withJSONObject: o["args"] ?? o["arguments"] ?? [:] as JSON) else { return nil }
        return (["id": "leaked\(abs(s.hashValue))", "type": "function", "function": ["name": name, "arguments": String(decoding: a, as: UTF8.self)]], "")
    }
    /// What to tell the user if the model ends without a word after something was refused.
    static func problem(_ out: String) -> String? {
        guard let l = out.split(separator: "\n").last(where: { $0.contains("DECLINED") || $0.contains("BLOCKED") || $0.contains("FAILED") }) else { return nil }
        return "I could not finish: " + l.replacing(#/^\d+\. (\w+ )?(FAILED: )?/#, with: "").replacing(#/ (Remaining actions skipped|Stop and report)\.?/#, with: "")
    }
    /// The names local models see say what a tool is for: with "press" and "key" they reached for press when they meant a key.
    static let flatNames = ["press_key": "key", "press_control": "press", "clear_typed": "clear", "save_screenshot": "screenshot"]
    static let numbers: Set<String> = ["x", "y", "to_x", "to_y", "dx", "dy", "width", "height", "value", "count"]
    /// Runs of plain actions become one batch for the agent; look and read_ui stay separate.
    static func grouped(_ calls: [(id: String, name: String, args: JSON)]) -> [(ids: [String], tool: String, args: JSON)] {
        var out: [(ids: [String], tool: String, args: JSON)] = []
        for c in calls {
            let name = flatNames[c.name] ?? c.name
            guard Action.Kind(rawValue: name) != nil else { out.append(([c.id], c.name, c.args)); continue }
            var a = c.args; a["type"] = name; if c.name == "save_screenshot" { a["op"] = "file" }
            if let l = out.last, l.tool == "act", l.ids.count < 20 {
                out[out.count - 1] = (l.ids + [c.id], "act", ["actions": (l.args["actions"] as! [JSON]) + [a]])
            } else { out.append(([c.id], "act", ["actions": [a]])) }
        }
        return out
    }

    static func user(_ text: String, _ image: String?, pictureFirst: Bool = false) -> JSON {
        guard let image else { return ["role": "user", "content": text] }
        return ["role": "user", "content": [["type": "text", "text": (pictureFirst ? "" : text + "\n") + "<observation>\n"], ["type": "image_url", "image_url": ["url": image]], ["type": "text", "text": "\n</observation>" + (pictureFirst ? "\n" + text : "")]]]
    }
    /// Most open models work in 0-1000; the rest of Freehand works in screenshot pixels.
    /// A region to zoom into, kept inside the screen. One that covers nearly all of it is just a fresh screenshot.
    /// With a zoom goes a note saying which part of the screen the picture shows: without it a model clicks where things are in the zoomed picture.
    static func fitted(_ a: JSON, in s: CGSize, pixels: Bool) -> (JSON, String?) {
        func n(_ k: String) -> Double? { (a[k] as? NSNumber)?.doubleValue }
        guard let x = n("x"), let y = n("y"), let w0 = n("width"), let h0 = n("height"), w0 > 4, h0 > 4 else { return ([:], nil) }
        let w = min(w0, s.width), h = min(h0, s.height)
        if w >= s.width * 0.8, h >= s.height * 0.8 { return ([:], nil) }
        let l = max(0, min(x, s.width - w)), t = max(0, min(y, s.height - h))
        func m(_ v: Double, _ full: Double) -> Int { Int((pixels ? v : v * 1000 / full).rounded()) }
        let note = "This picture is only the part of the screen from x \(m(l, s.width)) to \(m(l + w, s.width)) and y \(m(t, s.height)) to \(m(t + h, s.height)). It is for reading. Coordinates in your actions are still those of the full screenshot, never positions in this picture."
        return (["x": l, "y": t, "width": w, "height": h], note)
    }
    func toPixels(_ v: Any) -> Any {
        if profile.pixels { return v }
        let s = size()
        if let a = v as? [Any] { return a.map(toPixels) }
        guard var d = v as? JSON else { return v }
        for (k, x) in d {
            if let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                if ["x", "to_x", "width"].contains(k) { d[k] = n.doubleValue * s.width / 1000 }
                if ["y", "to_y", "height"].contains(k) { d[k] = n.doubleValue * s.height / 1000 }
            } else if k == "actions" { d[k] = toPixels(x) }
        }
        return d
    }
    func toModel(_ t: String) -> String {
        if profile.pixels { return t }
        let s = size()
        return t.replacing(#/ at (\d+),(\d+)/#) { m in " at \(Int((Double(m.1)! / s.width * 1000).rounded())),\(Int((Double(m.2)! / s.height * 1000).rounded()))" }
            .replacing(#/Screenshot is \d+x\d+\. /#, with: "")
    }
    /// What the conversation weighs with as many screenshots as it may hold, so that the count does not swing with how many happen to be in it now.
    static func weight(_ use: JSON, _ messages: [JSON], limit: Int, size: CGSize) -> Int {
        let pictures = messages.filter { ($0["content"] as? [JSON])?.contains { $0["type"] as? String == "image_url" } == true }.count
        return ((use["prompt_tokens"] as? NSNumber)?.intValue ?? 0) + max(0, limit - pictures) * Int(size.width * size.height / 1024)
    }
    /// Screenshots are dropped oldest first and several at a time, so that the start of the conversation stays the same between calls.
    static func trimmed(_ h: [JSON], keep: Int = 2, limit: Int = 3) -> [JSON] {
        let n = h.filter { ($0["content"] as? [JSON])?.contains { $0["type"] as? String == "image_url" } == true }.count
        let step = max(1, limit - keep + 1), drop = n <= limit ? 0 : (n - limit + step - 1) / step * step
        var left = n - drop
        return Array(h.reversed().map { m -> JSON in
            guard let c = m["content"] as? [JSON], c.contains(where: { $0["type"] as? String == "image_url" }) else { return m }
            if left > 0 { left -= 1; return m }
            var m = m; m["content"] = c.compactMap { $0["text"] as? String }.joined(separator: "[screenshot evicted]"); return m
        }.reversed())
    }

    private func finish(_ turn: String, _ text: String?, error: String? = nil) {
        let id = lock.withLock { () -> String in loop = nil; return threadID }
        if let text { onNotification?("item/completed", ["threadId": id, "item": ["type": "agentMessage", "text": text]]) }
        onNotification?("turn/completed", ["threadId": id, "turn": ["id": turn, "status": error == nil ? "completed" : "failed", "error": ["message": error ?? ""]] as JSON])
    }

    /// One small extra question, outside the conversation.
    func ask(_ messages: [JSON], _ tools: [JSON]) async -> JSON? {
        var r = URLRequest(url: url.appendingPathComponent("chat/completions"), timeoutInterval: 20); r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: JSON = ["model": model, "messages": messages, "tools": tools, "tool_choice": "required", "max_tokens": 120, "temperature": 0, "chat_template_kwargs": ["enable_thinking": false]]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        guard let (d, _) = try? await URLSession.shared.data(for: r), let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON else { return nil }
        return (j["choices"] as? [JSON])?.first?["message"] as? JSON
    }

    private func payload(_ messages: [JSON], _ tools: [JSON], _ set: JSON = [:]) throws -> Data {
        let extra = (try? JSONSerialization.jsonObject(with: Data(profile.body.utf8))) as? JSON ?? [:]
        let base: JSON = ["model": model, "messages": messages, "tools": tools, "tool_choice": "required", "max_tokens": 2048,
                          "temperature": 0, "chat_template_kwargs": ["enable_thinking": false], "parallel_tool_calls": true]
        return try JSONSerialization.data(withJSONObject: base.merging(extra) { _, b in b }.merging(set) { _, b in b }, options: .sortedKeys)
    }

    /// Cut short when the user says something new, so that they do not wait for an answer to their old words.
    private func fetch(_ r: URLRequest) async throws -> (Data, URLResponse) {
        let t = Task { try await URLSession.shared.data(for: r) }
        lock.withLock { asking = t; if !steers.isEmpty { t.cancel() } }
        defer { lock.withLock { asking = nil } }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }
    /// More of the text came and is not typed yet, and this would only press return.
    static func sendsTooEarly(_ args: JSON, _ unmet: [String]) -> Bool {
        let a = args["actions"] as? [JSON] ?? []
        return unmet.contains { $0.contains("(The user went on after a pause.") && !Gate.isSend(spoken($0)) } && !a.contains { ["type", "set_value", "session"].contains($0["type"] as? String ?? "") }
            && a.contains { $0["type"] as? String == "key" && ["return", "enter"].contains(($0["keys"] as? String ?? "").lowercased()) }
    }
    static func spoken(_ steer: String) -> String { String(steer.prefix { !$0.isNewline }) }

    /// Repair can await further model and AX calls. Check again at dispatch,
    /// including the intermediate steps used to open menus during repair.
    func dispatch(_ tool: String, _ args: JSON, thread: String, turn: String) async -> JSON {
        guard !Task.isCancelled, lock.withLock({ steers.isEmpty && thread == threadID }) else {
            return Agent.result("NOT RUN: the request changed", ok: false)
        }
        guard let onToolCall else { return Agent.result("Desktop unavailable", ok: false) }
        return await withCheckedContinuation { k in
            onToolCall(["threadId": thread, "turnId": turn, "tool": tool, "arguments": args]) { k.resume(returning: $0) }
        }
    }

    private func run(_ turn: String) async {
        do {
            var lastCall = "", repeats = 0, idle = 0, emptied = 0, problem: String?
            var dead: String? // the step that has just changed nothing: running it again would change nothing again
            var steps = 0, checked = false, before: String?, stuck = 0, finished = false, typedAny = false, filled: Set<String> = [], used: [String: Int] = [:], told = 0
            if profile.help.notice || profile.help.controls > 0 { before = lock.withLock { Self.image(history.last) } }
            if profile.help.controls > 0 { let c = await controlList(turn); lock.withLock { if let l = history.popLast() { history.append(Self.adding(c, to: l)) } } }
            var unmet: [String] = [], reminded = false, heldBack = false // said while this ran, with nothing done since
            var rounds = 0, waits = 0 // waiting for something to finish is not a step towards the limit
            while rounds < 40, waits < 60 {
                let (msgs, t, id) = lock.withLock { () -> ([JSON], [JSON], String) in
                    for s in steers { history.append(["role": "user", "content": joined(s, typed: typedAny) ?? "The user just said, while you were working: \(s)"]) }
                    unmet += steers.filter { !$0.contains("(Probably a question or remark") }; if !steers.isEmpty { reminded = false; heldBack = false }
                    steers = []; let h = Self.trimmed(history, keep: profile.keep, limit: profile.limit(for: size()))
                    return (profile.help.controls > 0 ? Self.latestControls(h) : h, tools, threadID)
                }
                var r = URLRequest(url: url.appendingPathComponent("chat/completions"), timeoutInterval: 90)
                r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = try payload(msgs, finished ? t.filter { ($0["function"] as? JSON)?["name"] as? String == "answer" } : t,
                                      repeats > 0 && profile.help.retryTemperature > 0 ? ["temperature": profile.help.retryTemperature] : [:])
                let began = Date()
                let d: Data, x: URLResponse
                do { (d, x) = try await fetch(r) } catch let e as URLError where e.code == .networkConnectionLost { (d, x) = try await fetch(r) } // an idle connection was closed under us
                catch where !Task.isCancelled && lock.withLock({ !steers.isEmpty }) { continue } // the user said more: ask again with that
                try Task.checkCancellation()
                guard (x as? HTTPURLResponse)?.statusCode == 200, let j = try JSONSerialization.jsonObject(with: d) as? JSON,
                      let m = (j["choices"] as? [JSON])?.first?["message"] as? JSON else { throw CodexError(message: "Local model: \(String(decoding: d.prefix(300), as: UTF8.self))") }
                let use = j["usage"] as? JSON ?? [:], cached = (use["prompt_tokens_details"] as? JSON)?["cached_tokens"] ?? 0
                onNotification?("thread/tokenUsage/updated", ["threadId": id, "tokenUsage": ["last": ["conversationTokens": Self.weight(use, msgs, limit: profile.limit(for: size()), size: size()), "inputTokens": use["prompt_tokens"] ?? 0, "cachedInputTokens": cached, "outputTokens": use["completion_tokens"] ?? 0] as JSON] as JSON])
                onCall?(["seconds": Date().timeIntervalSince(began), "usage": use, "timings": j["timings"] ?? [:] as JSON, "message": m])
                var calls = m["tool_calls"] as? [JSON] ?? [], said = m["content"] as? String ?? ""
                if calls.isEmpty, let (c, rest) = Self.leaked(said) { calls = [c]; said = rest }
                var keep: JSON = ["role": "assistant", "content": said]; if !calls.isEmpty { keep["tool_calls"] = calls }
                // A correction arrived while the server was planning. Never commit
                // the old reply or dispatch its tools against the revised request.
                guard lock.withLock({
                    guard steers.isEmpty else { return false }
                    history.append(keep); return true
                }) else { continue }
                if calls.isEmpty {
                    if lock.withLock({ !steers.isEmpty }) { continue }
                    if said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, emptied < 2 { emptied += 1; lock.withLock { history.append(["role": "user", "content": "[Freehand, not the user] That reply was empty. Carry on, or call answer with one short sentence for the user."]) }; continue }
                    return finish(turn, said)
                }
                var shot: String?, final: String?, missed = false // missed: a step in this reply did not work
                let parsed = calls.map { c -> (id: String, name: String, args: JSON) in
                    let f = c["function"] as? JSON ?? [:]
                    var args = (try? JSONSerialization.jsonObject(with: Data((f["arguments"] as? String ?? "{}").utf8))) as? JSON ?? [:]
                    for (k, v) in args where Self.numbers.contains(k) { if let s = v as? String, let n = Double(s) { args[k] = n } } // some models quote their numbers
                    if let r = args["risk"] as? String, ["", "low", "no", "none", "no risk", "low risk", "safe", "n/a", "false"].contains(r.lowercased()) { args["risk"] = nil } // "no risk" is not a reason to ask; Safety still checks every action
                    return (c["id"] as? String ?? "", f["name"] as? String ?? "", args)
                }
                let sig = calls.map { "\(($0["function"] as? JSON)?["name"] ?? "")\(($0["function"] as? JSON)?["arguments"] ?? "")" }.joined()
                let resting = !parsed.isEmpty && parsed.allSatisfy { $0.name == "wait" }
                if resting { waits += 1 } else { rounds += 1 }
                repeats = sig == lastCall && !resting ? repeats + 1 : 0; lastCall = sig
                if repeats >= 3 { return finish(turn, nil, error: "The local model kept repeating the same step") }
                for g in Self.grouped(parsed) {
                    var out = "ok", map: String?
                    if missed {
                        out = "NOT RUN: an earlier step failed. Replan from the new screenshot."
                    } else if lock.withLock({ !steers.isEmpty }) {
                        out = "NOT RUN: the user changed the request."
                    } else if Self.sendsTooEarly(g.args, unmet), !heldBack {
                        heldBack = true; missed = true
                        out = "NOT RUN: the user went on with the text, and this is not typed yet: \(unmet.map { "\"\(Self.spoken($0))\"" }.joined(separator: " ")) Type that first, then do this step if it is still wanted."
                    } else if g.tool == "answer" {
                        let text = (g.args["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if text.isEmpty, !said.isEmpty { final = said } else if text.isEmpty, let problem { final = problem } else if text.isEmpty, emptied < 2 { emptied += 1; out = "The answer was empty. Finish anything still undone, then call answer with one short sentence for the user: what you did, or what they asked to know." } else { final = text }
                        // The request may have begun on the first half of a sentence. It is not over until the user has finished it.
                        if final != nil {
                            _ = await dispatch("settle", [:], thread: id, turn: turn)
                            if lock.withLock({ !steers.isEmpty }) { final = nil; out = "NOT RUN: the user had not finished speaking. The rest of what they said follows." }
                        }
                        // It may answer for what it had just finished and pass over what was said meanwhile.
                        if let f = final, !unmet.isEmpty, !reminded, !f.hasSuffix("?") {
                            reminded = true; final = nil
                            out = "Not finished yet. While you were working the user also said: \(unmet.map { "\"\(Self.spoken($0))\"" }.joined(separator: " ")) Nothing has been done since. If that asks for something, do it now. If it asks for nothing more, call answer again."
                        }
                        // Work done over and over: put the true number before the model once, or it stops early and says it did them all.
                        if final != nil, let n = Self.tally(used, request.components(separatedBy: "The user's request now:\n").last!), n.times != told {
                            told = n.times; final = nil; out = n.text
                        }
                        if final != nil, profile.help.verify > 0, steps >= profile.help.verify, !checked {
                            checked = true; final = nil
                            out = "Not finished yet. Compare the last screenshot with each thing the user asked for: the right item, every name, day, time and option, and whether it was saved. If something is missing or wrong, fix it now. If all of it is done, call answer again with the same text."
                        }
                    } else {
                        var scaled = toPixels(g.args) as? JSON ?? [:]
                        var zoom: String?
                        if g.tool == "look" { (scaled, zoom) = Self.fitted(scaled, in: size(), pixels: profile.pixels) }
                        var note: String?, early: [String] = []
                        if profile.help.lenient { (scaled, note, early) = await repaired(scaled, turn) }
                        steps += 1
                        if (scaled["actions"] as? [JSON])?.contains(where: { ["type", "set_value"].contains($0["type"] as? String ?? "") }) == true { typedAny = true }
                        let call = g.tool + ((try? JSONSerialization.data(withJSONObject: scaled, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "")
                        let waiting = (scaled["actions"] as? [JSON])?.allSatisfy { $0["type"] as? String == "wait" } == true
                        let blocked = g.tool == "act" && dead == call && !waiting
                        let res = blocked ? Agent.result("NOT RUN: you did exactly this a moment ago and nothing on screen changed. Do not repeat it: aim again from the screenshot, use read_ui and press, or try another way.", ok: false)
                                          : await dispatch(g.tool, scaled, thread: id, turn: turn)
                        let items = res["contentItems"] as? [JSON] ?? []
                        map = res["map"] as? String
                        if res["success"] as? Bool == false { missed = true; final = nil } else if g.tool == "act", !waiting { unmet = [] }
                        if profile.help.endOnDecline, let t = items.first?["text"] as? String, (early + [t]).contains(where: { $0.contains("The user DECLINED") }) { return finish(turn, "Not done: you said no.") }
                        out = toModel(items.compactMap { $0["text"] as? String }.joined(separator: "\n")); problem = Self.problem(out); shot = items.compactMap { $0["imageUrl"] as? String }.last ?? shot
                        if !early.isEmpty { out = toModel(early.joined(separator: "\n")) + "\n" + out }
                        if let note { out += "\n" + note }
                        if let zoom { out += "\n" + zoom }
                        if profile.help.nearby, g.tool == "act", let n = await nearest(scaled, out, turn) { out += "\n" + n }
                        if profile.help.notice, g.tool == "act" { out = Self.counted(out, &used) }
                        if profile.help.notice, waiting, let shot {
                            if res["unchanged"] as? Bool ?? before.map({ Self.same($0, shot) }) ?? false { out += "\nNothing has changed yet. If you are waiting for something to finish, wait again. Otherwise go on." }
                            before = shot
                        } else if profile.help.notice, g.tool == "act", !blocked, let shot {
                            let copied = out.split(separator: "\n").last?.contains("screenshot: ") == true // a copied picture changes nothing on screen, and has still worked
                            let still = !copied && (res["unchanged"] as? Bool ?? before.map { Self.same($0, shot) } ?? false)
                            dead = still ? call : nil
                            stuck = still ? stuck + 1 : 0
                            let next = Self.leadsOn(out) // a focused field or a selected row usually needs a next step
                            finished = still && (stuck > 3 || repeats > (next ? 1 : 0))
                            if let w = Self.misplaced(out, filled: &filled) { out += "\n" + w }
                            if still { out += "\n" + (finished ? "Nothing changes any more. Call answer: say in a few words what is done, or what you could not do." : Self.notice(scaled, out, again: stuck > 1)) } else { repeats = 0 } // the same step again is not repeating when it did something: scrolling on, or a list that moves up
                            before = shot
                        }
                    }
                    if let map { out += "\n\n" + map }
                    lock.withLock { for (n, cid) in g.ids.enumerated() { history.append(["role": "tool", "tool_call_id": cid, "content": n == 0 ? out : "see the first result"]) } }
                }
                try Task.checkCancellation()
                if let final, lock.withLock({ steers.isEmpty }) { return finish(turn, final) }
                let passive = parsed.allSatisfy { ["look", "read_ui", "wait", "scroll"].contains($0.name) }; idle = resting ? idle : passive ? idle + 1 : 0
                if idle >= 4, !resting { lock.withLock { history.append(["role": "user", "content": "[Freehand, not the user] You have looked \(idle) times in a row. Act now, or call answer and say what you could not find."]) } }
                if let shot {
                    var m = Self.user("Screen after that step:", shot)
                    if profile.help.controls > 0 { m = Self.adding(await controlList(turn), to: m) }
                    lock.withLock { history.append(m) }
                }
            }
            finish(turn, nil, error: "The local model took too many steps")
        } catch {
            if Task.isCancelled { lock.withLock { loop = nil } } else { finish(turn, nil, error: error.localizedDescription) }
        }
    }
}
