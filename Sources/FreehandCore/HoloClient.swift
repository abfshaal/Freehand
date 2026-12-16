import Foundation

/// Runs Holo4 (open weights) behind any OpenAI-compatible server such as vLLM, using the same tools as Terra.
public final class HoloClient: Backend, @unchecked Sendable {
    public typealias JSON = [String: Any]
    public var onNotification: ((String, JSON) -> Void)?, onToolCall: ((JSON, @escaping (JSON) -> Void) -> Void)?, onExit: ((String) -> Void)?
    private let url: URL, model: String, think: Bool, size: @Sendable () -> CGSize
    private let lock = NSLock()
    private var history: [JSON] = [], tools: [JSON] = [], threadID = "", steers: [String] = [], loop: Task<Void, Never>?

    public init(url: URL, model: String = "holo4-35b-a3b", think: Bool = false, imageSize: @escaping @Sendable () -> CGSize) {
        self.url = url; self.model = model; self.think = think; size = imageSize
    }
    public func start(cwd: URL) async throws {
        var r = URLRequest(url: url.appendingPathComponent("models"), timeoutInterval: 5); r.httpMethod = "GET"
        guard let (_, x) = try? await URLSession.shared.data(for: r), (x as? HTTPURLResponse)?.statusCode == 200 else { throw CodexError(message: "Holo4 is not reachable at \(url.absoluteString)") }
    }
    public func terminate() { lock.withLock { loop?.cancel(); loop = nil } }

    public func request(_ method: String, _ p: JSON) async throws -> JSON {
        switch method {
        case "thread/start":
            let id = UUID().uuidString
            let specs = Self.flatTools + (p["dynamicTools"] as? [JSON] ?? []).filter { $0["name"] as? String != "act" }.map { t -> JSON in
                ["type": "function", "function": ["name": t["name"]!, "description": t["description"]!, "parameters": t["inputSchema"]!] as JSON]
            }
            let answer: JSON = ["type": "function", "function": ["name": "answer", "description": "Finish the task, or reply to the user, in one short sentence.",
                "parameters": ["type": "object", "properties": ["content": ["type": "string"]], "required": ["content"]] as JSON] as JSON]
            let sys = (p["baseInstructions"] as? String ?? "") + "\n- Use one tool call per action. Put several tool calls in one reply when you can predict them; they run in order and you then get one new screenshot.\n- All x, y, width and height values are integers from 0 to 1000, relative to the full screenshot.\n- When finished, call answer."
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

    /// Holo4 is trained on one simple tool per action; the nested batch format Terra uses makes it write invalid JSON.
    static let flatTools: [JSON] = {
        func t(_ name: String, _ desc: String, _ req: [String: String], _ opt: [String: String] = [:]) -> JSON {
            var props: JSON = ["risk": ["type": "string", "description": "Only if this sends, posts, buys, deletes or changes an account: say which"]]
            for (k, v) in req.merging(opt, uniquingKeysWith: { a, _ in a }) {
                props[k] = v == "coord" ? ["type": "integer", "minimum": 0, "maximum": 1000] as JSON : v == "list" ? ["type": "array", "items": ["type": "string"]] as JSON : ["type": v] as JSON
            }
            return ["type": "function", "function": ["name": name, "description": desc, "parameters": ["type": "object", "properties": props, "required": req.keys.sorted()] as JSON] as JSON]
        }
        let xy = ["x": "coord", "y": "coord"]
        return [
            t("click", "Click at a point", xy, ["button": "string", "count": "integer"]),
            t("drag", "Drag from one point to another", xy.merging(["to_x": "coord", "to_y": "coord"]) { a, _ in a }),
            t("scroll", "Scroll at a point. Positive dy scrolls down, in pixels", xy.merging(["dy": "integer"]) { a, _ in a }),
            t("type", "Type text into the focused field", ["text": "string"]),
            t("key", "Press a key or shortcut, such as return, down or cmd+t", ["keys": "string"]),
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
    }()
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
    /// Holo works in 0-1000; the rest of Freehand works in screenshot pixels.
    func toPixels(_ v: Any) -> Any {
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
        let s = size()
        return t.replacing(#/ at (\d+),(\d+)/#) { m in " at \(Int((Double(m.1)! / s.width * 1000).rounded())),\(Int((Double(m.2)! / s.height * 1000).rounded()))" }
            .replacing(#/Screenshot is \d+x\d+\. /#, with: "")
    }
    /// The model was trained with at most three screenshots in view.
    static func trimmed(_ h: [JSON], keep: Int = 3) -> [JSON] {
        var left = keep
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
            var lastCall = "", repeats = 0
            for _ in 0..<40 {
                let (msgs, t, id) = lock.withLock { () -> ([JSON], [JSON], String) in
                    for s in steers { history.append(["role": "user", "content": "The user just said, while you were working: \(s)"]) }
                    steers = []; return (Self.trimmed(history), tools, threadID)
                }
                var r = URLRequest(url: url.appendingPathComponent("chat/completions"), timeoutInterval: 90)
                r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": msgs, "tools": t, "tool_choice": think ? "auto" : "required", "max_tokens": 2048,
                    "temperature": think ? 0.8 : 0, "chat_template_kwargs": ["enable_thinking": think]] as JSON)
                let (d, x) = try await URLSession.shared.data(for: r)
                try Task.checkCancellation()
                guard (x as? HTTPURLResponse)?.statusCode == 200, let j = try JSONSerialization.jsonObject(with: d) as? JSON,
                      let m = (j["choices"] as? [JSON])?.first?["message"] as? JSON else { throw CodexError(message: "Holo4: \(String(decoding: d.prefix(300), as: UTF8.self))") }
                let calls = m["tool_calls"] as? [JSON] ?? [], said = m["content"] as? String ?? ""
                var keep: JSON = ["role": "assistant", "content": said]; if !calls.isEmpty { keep["tool_calls"] = calls }
                lock.withLock { history.append(keep) }
                if calls.isEmpty { if lock.withLock({ !steers.isEmpty }) { continue }; return finish(turn, said) }
                var shot: String?, final: String?
                let parsed = calls.map { c -> (id: String, name: String, args: JSON) in
                    let f = c["function"] as? JSON ?? [:]
                    let args = (try? JSONSerialization.jsonObject(with: Data((f["arguments"] as? String ?? "{}").utf8))) as? JSON ?? [:]
                    return (c["id"] as? String ?? "", f["name"] as? String ?? "", args)
                }
                let sig = calls.map { "\(($0["function"] as? JSON)?["name"] ?? "")\(($0["function"] as? JSON)?["arguments"] ?? "")" }.joined()
                repeats = sig == lastCall ? repeats + 1 : 0; lastCall = sig
                if repeats >= 3 { return finish(turn, nil, error: "Holo4 kept repeating the same step") }
                for g in Self.grouped(parsed) {
                    var out = "ok"
                    if g.tool == "answer" { final = g.args["content"] as? String ?? "" } else {
                        let scaled = toPixels(g.args) as? JSON ?? [:]
                        let res: JSON = await withCheckedContinuation { k in
                            if let h = onToolCall { h(["threadId": id, "turnId": turn, "tool": g.tool, "arguments": scaled]) { k.resume(returning: $0) } } else { k.resume(returning: [:]) }
                        }
                        let items = res["contentItems"] as? [JSON] ?? []
                        out = toModel(items.compactMap { $0["text"] as? String }.joined(separator: "\n")); shot = items.compactMap { $0["imageUrl"] as? String }.last ?? shot
                    }
                    lock.withLock { for (n, cid) in g.ids.enumerated() { history.append(["role": "tool", "tool_call_id": cid, "content": n == 0 ? out : "see the first result"]) } }
                }
                try Task.checkCancellation()
                if let final, lock.withLock({ steers.isEmpty }) { return finish(turn, final) }
                if let shot { lock.withLock { history.append(Self.user("Screen after that step:", shot)) } }
            }
            finish(turn, nil, error: "Holo4 took too many steps")
        } catch {
            if Task.isCancelled { lock.withLock { loop = nil } } else { finish(turn, nil, error: error.localizedDescription) }
        }
    }
}
