import Foundation

/// What differs between open models: how they give coordinates, how many screenshots they handle, and request settings.
public struct LocalProfile: Sendable {
    public var pixels = false          // coordinates in screenshot pixels instead of 0-1000
    public var keep = 2, limit = 8     // at `limit` screenshots, drop back to `keep`. Dropping rarely keeps the server's prompt cache useful.
    public var body = "{}"             // merged into each request, as JSON
    public init() {}
    /// Settings found by testing on 17 December 2026. Anything else gets the defaults.
    public static func named(_ model: String) -> LocalProfile {
        var p = LocalProfile(); let m = model.lowercased(), env = ProcessInfo.processInfo.environment
        if m.contains("holo") { p.keep = 2; p.limit = 3 }
        if m.contains("inkling") { p.pixels = true; p.body = #"{"tool_choice":"auto","chat_template_kwargs":{"reasoning_effort":"none"}}"# }
        if let c = env["FREEHAND_LOCAL_COORDS"] { p.pixels = c == "pixels" }
        if let b = env["FREEHAND_LOCAL_BODY"] { p.body = b }
        return p
    }
}

/// Runs an open model behind any OpenAI-compatible server (llama.cpp, vLLM), using the same tools as Terra. Nothing leaves your own machines.
public final class LocalClient: Backend, @unchecked Sendable {
    public typealias JSON = [String: Any]
    public var onNotification: ((String, JSON) -> Void)?, onToolCall: ((JSON, @escaping (JSON) -> Void) -> Void)?, onExit: ((String) -> Void)?
    private let url: URL, size: @Sendable () -> CGSize
    private var model = "", profile = LocalProfile()
    /// Server timings of each call, for measurements.
    public var onCall: ((JSON) -> Void)?
    private let lock = NSLock()
    private var history: [JSON] = [], tools: [JSON] = [], threadID = "", steers: [String] = [], loop: Task<Void, Never>?

    public init(url: URL, profile: LocalProfile? = nil, imageSize: @escaping @Sendable () -> CGSize) {
        self.url = url; size = imageSize; if let profile { self.profile = profile }
    }
    public func start(cwd: URL) async throws {
        var r = URLRequest(url: url.appendingPathComponent("models"), timeoutInterval: 5); r.httpMethod = "GET"
        guard let (d, x) = try? await URLSession.shared.data(for: r), (x as? HTTPURLResponse)?.statusCode == 200 else { throw CodexError(message: "The local model is not reachable at \(url.absoluteString)") }
        model = (((try? JSONSerialization.jsonObject(with: d)) as? JSON)?["data"] as? [JSON])?.first?["id"] as? String ?? "local"
        profile = .named(model)
    }
    public func terminate() { lock.withLock { loop?.cancel(); loop = nil } }

    public func request(_ method: String, _ p: JSON) async throws -> JSON {
        switch method {
        case "thread/start":
            let id = UUID().uuidString
            let specs = Self.flatTools(pixels: profile.pixels) + (p["dynamicTools"] as? [JSON] ?? []).filter { $0["name"] as? String != "act" }.map { t -> JSON in
                ["type": "function", "function": ["name": t["name"]!, "description": t["description"]!, "parameters": t["inputSchema"]!] as JSON]
            }
            let answer: JSON = ["type": "function", "function": ["name": "answer", "description": "Finish the task, or reply to the user, in one short sentence.",
                "parameters": ["type": "object", "properties": ["content": ["type": "string"]], "required": ["content"]] as JSON] as JSON]
            let sys = (p["baseInstructions"] as? String ?? "") + "\n- Use one tool call per action. Every reply costs the user seconds, so put all the steps you can already see into one reply; they run in order and you then get one new screenshot. For a form that means click, type, click, type and the final click in the same reply. Stop and look only when the next place to click is not on the screen yet.\n- All x, y, width and height values are integers \(profile.pixels ? "in pixels of the full screenshot, which is \(Int(size().width)) wide and \(Int(size().height)) high" : "from 0 to 1000, relative to the full screenshot").\n- Type dictated text in full: keep every word, including the first ones such as please.\n- If what the user names is not there after one good look, do not keep searching: call answer and say so.\n- One wait is enough. If the screen still looks the same, the action may already have worked: carry on.\n- Typing is not sending. In a terminal, chat or message box, press return only if the user asked to send or run it.\n- Always end with an answer that has text in it; if the user asked a question, the answer is in there.\n- Keep thinking very short. For a password, do the other steps, leave that field, and tell the user to type it.\n- When finished, call answer."
            lock.withLock { loop?.cancel(); threadID = id; tools = specs + [answer]; steers = []; history = [["role": "system", "content": sys]] }
            return ["thread": ["id": id]]
        case "turn/start":
            let turn = UUID().uuidString, input = p["input"] as? [JSON] ?? []
            let text = input.compactMap { $0["text"] as? String }.joined(separator: "\n"), img = input.compactMap { $0["url"] as? String }.first
            let old = lock.withLock { () -> Task<Void, Never>? in defer { loop = nil }; return loop }
            old?.cancel(); await old?.value
            lock.withLock {
                history.append(Self.user(toModel(text), img))
                loop = Task { await self.run(turn) }
            }
            return ["turn": ["id": turn]]
        case "turn/steer":
            let t = (p["input"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            try lock.withLock { if loop == nil { throw CodexError(message: "no active turn") }; steers.append(t) }
            return [:]
        case "turn/interrupt": lock.withLock { loop?.cancel() }; return [:]
        default: throw CodexError(message: "unsupported \(method)")
        }
    }

    /// One simple tool per action; the nested batch format Terra uses makes small models write invalid JSON.
    static func flatTools(pixels: Bool = false) -> [JSON] {
        func t(_ name: String, _ desc: String, _ req: [String: String], _ opt: [String: String] = [:]) -> JSON {
            var props: JSON = ["risk": ["type": "string", "description": "Only if this sends, posts, buys, deletes or changes an account: say which"]]
            for (k, v) in req.merging(opt, uniquingKeysWith: { a, _ in a }) {
                props[k] = v == "coord" ? (pixels ? ["type": "integer", "minimum": 0] : ["type": "integer", "minimum": 0, "maximum": 1000]) as JSON : v == "list" ? ["type": "array", "items": ["type": "string"]] as JSON : ["type": v] as JSON
            }
            return ["type": "function", "function": ["name": name, "description": desc, "parameters": ["type": "object", "properties": props, "required": req.keys.sorted()] as JSON] as JSON]
        }
        let xy = ["x": "coord", "y": "coord"]
        return [
            t("click", "Click at a point", xy, ["button": "string", "count": "integer"]),
            t("drag", "Drag from one point to another", xy.merging(["to_x": "coord", "to_y": "coord"]) { a, _ in a }),
            t("scroll", "Scroll at a point. Positive dy scrolls down, in pixels", xy.merging(["dy": "integer"]) { a, _ in a }),
            t("type", "Type text into the focused field", ["text": "string"]),
            t("key", "Press a key or shortcut, such as return, down or cmd+t. After typing, do not press return unless the user asked to send, run or search", ["keys": "string"]),
            t("open_app", "Open or switch to an app by name", ["text": "string"]),
            t("open_url", "Open a web address", ["text": "string"]),
            t("menu", "Choose a menu bar item in the front app, such as [\"File\", \"New Window\"]", ["path": "list"]),
            t("press", "Press a control by its id from read_ui", ["element": "string"]),
            t("set_value", "Fill a field by its id from read_ui", ["element": "string", "text": "string"]),
            t("window", "Arrange the front window: left, right, maximize, center, minimize, close or fullscreen", ["op": "string"]),
            t("highlight", "Point something out to the user on screen", xy, ["text": "string"]),
            t("say", "Tell the user something while you keep working", ["text": "string"]),
            t("wait", "Wait some seconds", ["value": "number"]),
        ]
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
    static let numbers: Set<String> = ["x", "y", "to_x", "to_y", "dx", "dy", "width", "height", "value", "count"]
    /// Runs of plain actions become one batch for the agent; look and read_ui stay separate.
    static func grouped(_ calls: [(id: String, name: String, args: JSON)]) -> [(ids: [String], tool: String, args: JSON)] {
        var out: [(ids: [String], tool: String, args: JSON)] = []
        for c in calls {
            guard Action.Kind(rawValue: c.name) != nil else { out.append(([c.id], c.name, c.args)); continue }
            var a = c.args; a["type"] = c.name
            if let l = out.last, l.tool == "act", l.ids.count < 20 {
                out[out.count - 1] = (l.ids + [c.id], "act", ["actions": (l.args["actions"] as! [JSON]) + [a]])
            } else { out.append(([c.id], "act", ["actions": [a]])) }
        }
        return out
    }

    static func user(_ text: String, _ image: String?) -> JSON {
        guard let image else { return ["role": "user", "content": text] }
        return ["role": "user", "content": [["type": "text", "text": text + "\n<observation>\n"], ["type": "image_url", "image_url": ["url": image]], ["type": "text", "text": "\n</observation>"]]]
    }
    /// Most open models work in 0-1000; the rest of Freehand works in screenshot pixels.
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

    private func run(_ turn: String) async {
        do {
            var lastCall = "", repeats = 0, idle = 0, emptied = 0, problem: String?
            for _ in 0..<40 {
                let (msgs, t, id) = lock.withLock { () -> ([JSON], [JSON], String) in
                    for s in steers { history.append(["role": "user", "content": "The user just said, while you were working: \(s)"]) }
                    steers = []; return (Self.trimmed(history, keep: profile.keep, limit: profile.limit), tools, threadID)
                }
                var r = URLRequest(url: url.appendingPathComponent("chat/completions"), timeoutInterval: 90)
                r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let extra = (try? JSONSerialization.jsonObject(with: Data(profile.body.utf8))) as? JSON ?? [:]
                let base: JSON = ["model": model, "messages": msgs, "tools": t, "tool_choice": "required", "max_tokens": 2048,
                                  "temperature": 0, "chat_template_kwargs": ["enable_thinking": false], "parallel_tool_calls": true]
                r.httpBody = try JSONSerialization.data(withJSONObject: base.merging(extra) { _, b in b }, options: .sortedKeys)
                let began = Date()
                let d: Data, x: URLResponse
                do { (d, x) = try await URLSession.shared.data(for: r) } catch let e as URLError where e.code == .networkConnectionLost { (d, x) = try await URLSession.shared.data(for: r) } // an idle connection was closed under us
                try Task.checkCancellation()
                guard (x as? HTTPURLResponse)?.statusCode == 200, let j = try JSONSerialization.jsonObject(with: d) as? JSON,
                      let m = (j["choices"] as? [JSON])?.first?["message"] as? JSON else { throw CodexError(message: "Local model: \(String(decoding: d.prefix(300), as: UTF8.self))") }
                let use = j["usage"] as? JSON ?? [:], cached = (use["prompt_tokens_details"] as? JSON)?["cached_tokens"] ?? 0
                onNotification?("thread/tokenUsage/updated", ["threadId": id, "tokenUsage": ["last": ["inputTokens": use["prompt_tokens"] ?? 0, "cachedInputTokens": cached, "outputTokens": use["completion_tokens"] ?? 0] as JSON] as JSON])
                onCall?(["seconds": Date().timeIntervalSince(began), "usage": use, "timings": j["timings"] ?? [:] as JSON, "message": m])
                var calls = m["tool_calls"] as? [JSON] ?? [], said = m["content"] as? String ?? ""
                if calls.isEmpty, let (c, rest) = Self.leaked(said) { calls = [c]; said = rest }
                var keep: JSON = ["role": "assistant", "content": said]; if !calls.isEmpty { keep["tool_calls"] = calls }
                lock.withLock { history.append(keep) }
                if calls.isEmpty {
                    if lock.withLock({ !steers.isEmpty }) { continue }
                    if said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, emptied < 2 { emptied += 1; lock.withLock { history.append(["role": "user", "content": "[Freehand, not the user] That reply was empty. Carry on, or call answer with one short sentence for the user."]) }; continue }
                    return finish(turn, said)
                }
                var shot: String?, final: String?
                let parsed = calls.map { c -> (id: String, name: String, args: JSON) in
                    let f = c["function"] as? JSON ?? [:]
                    var args = (try? JSONSerialization.jsonObject(with: Data((f["arguments"] as? String ?? "{}").utf8))) as? JSON ?? [:]
                    for (k, v) in args where Self.numbers.contains(k) { if let s = v as? String, let n = Double(s) { args[k] = n } } // some models quote their numbers
                    if let r = args["risk"] as? String, ["", "low", "no", "none", "no risk", "low risk", "safe", "n/a", "false"].contains(r.lowercased()) { args["risk"] = nil } // "no risk" is not a reason to ask; Safety still checks every action
                    return (c["id"] as? String ?? "", f["name"] as? String ?? "", args)
                }
                let sig = calls.map { "\(($0["function"] as? JSON)?["name"] ?? "")\(($0["function"] as? JSON)?["arguments"] ?? "")" }.joined()
                repeats = sig == lastCall ? repeats + 1 : 0; lastCall = sig
                if repeats >= 3 { return finish(turn, nil, error: "The local model kept repeating the same step") }
                for g in Self.grouped(parsed) {
                    var out = "ok"
                    if g.tool == "answer" {
                        let text = (g.args["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if text.isEmpty, !said.isEmpty { final = said } else if text.isEmpty, let problem { final = problem } else if text.isEmpty, emptied < 2 { emptied += 1; out = "The answer was empty. Finish anything still undone, then call answer with one short sentence for the user: what you did, or what they asked to know." } else { final = text }
                    } else {
                        let scaled = toPixels(g.args) as? JSON ?? [:]
                        let res: JSON = await withCheckedContinuation { k in
                            if let h = onToolCall { h(["threadId": id, "turnId": turn, "tool": g.tool, "arguments": scaled]) { k.resume(returning: $0) } } else { k.resume(returning: [:]) }
                        }
                        let items = res["contentItems"] as? [JSON] ?? []
                        out = toModel(items.compactMap { $0["text"] as? String }.joined(separator: "\n")); problem = Self.problem(out); shot = items.compactMap { $0["imageUrl"] as? String }.last ?? shot
                    }
                    lock.withLock { for (n, cid) in g.ids.enumerated() { history.append(["role": "tool", "tool_call_id": cid, "content": n == 0 ? out : "see the first result"]) } }
                }
                try Task.checkCancellation()
                if let final, lock.withLock({ steers.isEmpty }) { return finish(turn, final) }
                let passive = parsed.allSatisfy { ["look", "read_ui", "wait", "scroll"].contains($0.name) }; idle = passive ? idle + 1 : 0
                if idle >= 4 { lock.withLock { history.append(["role": "user", "content": "[Freehand, not the user] You have looked \(idle) times in a row. Act now, or call answer and say what you could not find."]) } }
                if let shot { lock.withLock { history.append(Self.user("Screen after that step:", shot)) } }
            }
            finish(turn, nil, error: "The local model took too many steps")
        } catch {
            if Task.isCancelled { lock.withLock { loop = nil } } else { finish(turn, nil, error: error.localizedDescription) }
        }
    }
}
