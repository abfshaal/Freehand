import Foundation

public struct CodexError: Error, LocalizedError, CustomStringConvertible {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
    public var description: String { message }
}

/// The model side of the agent. Codex (Terra) and local models both speak this small thread/turn protocol.
public protocol Backend: AnyObject, Sendable {
    var onNotification: ((String, [String: Any]) -> Void)? { get set }
    var onToolCall: (([String: Any], @escaping ([String: Any]) -> Void) -> Void)? { get set }
    var onExit: ((String) -> Void)? { get set }
    func start(cwd: URL) async throws
    func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any]
    func terminate()
    /// The model runs on the user's own server and can read a screenshot ahead of the request.
    var primes: Bool { get }
    /// How large a conversation may grow before the next request starts a new one, when the backend knows its own room.
    var contextLimit: Int? { get }
}
extension Backend { public var primes: Bool { false }; public var contextLimit: Int? { nil } }

/// Talks to the official codex binary over its app-server protocol (JSON lines on stdio).
/// Codex owns the ChatGPT sign-in. Freehand never reads or stores the token.
public final class CodexClient: Backend, @unchecked Sendable {
    public typealias JSON = [String: Any]
    public var onNotification: ((String, JSON) -> Void)?
    /// Handle item/tool/call; call reply exactly once.
    public var onToolCall: ((JSON, @escaping (JSON) -> Void) -> Void)?
    public var onExit: ((String) -> Void)?

    private let proc = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock(), writer = DispatchQueue(label: "codex.write")
    private var nextID = 0, waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var buffer = Data(), errorTail = "", dead = false

    public init() {}

    public static func locate() -> String? {
        let home = NSHomeDirectory()
        let own = Paths.support.appendingPathComponent("codex/bin/codex").path // downloaded by the setup window
        let paths = [ProcessInfo.processInfo.environment["FREEHAND_CODEX"], own, "\(home)/.local/bin/codex", "\(home)/.codex/packages/standalone/current/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        return paths.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Codex features a screen agent does not need. Turning them off halves the tokens per step.
    /// code_mode_host must stay on: custom tools fail without it.
    static let disabled = ["apps", "plugins", "browser_use", "browser_use_external", "computer_use", "image_generation", "multi_agent",
                           "shell_tool", "unified_exec", "goals", "hooks", "in_app_browser", "tool_suggest", "view_image", "sleep_tool",
                           "remote_plugin", "skill_mcp_dependency_install", "workspace_dependencies", "collaboration_modes"]

    public static func arguments(config: String) -> [String] {
        var a = ["app-server"] + disabled.flatMap { ["--disable", $0] }
        var seen = Set<String>()
        for line in config.split(whereSeparator: \.isNewline) {
            guard let m = line.wholeMatch(of: #/\s*\[mcp_servers\.([A-Za-z0-9_-]+)(\..*)?\]\s*/#) else { continue }
            if seen.insert(String(m.1)).inserted { a += ["-c", "mcp_servers.\(m.1).enabled=false"] }
        }
        return a + ["-c", "web_search=\"disabled\"", "-c", "project_doc_max_bytes=0"]
    }

    public func start(cwd: URL) async throws {
        guard let bin = Self.locate() else { throw CodexError(message: "Freehand is not connected to ChatGPT yet. Open Settings, then Setup, and press Set up.") }
        let config = (try? String(contentsOfFile: NSHomeDirectory() + "/.codex/config.toml", encoding: .utf8)) ?? ""
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = Self.arguments(config: config)
        proc.currentDirectoryURL = cwd
        proc.standardInput = input; proc.standardOutput = output; proc.standardError = errors
        // Nothing to read means the other end closed. Unless reading stops then, both pipes call back without end, also after terminate().
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self?.receive(d) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            guard let self, let s = String(data: d, encoding: .utf8) else { return }
            self.lock.withLock { self.errorTail = String((self.errorTail + s).suffix(1500)) }
        }
        proc.terminationHandler = { [weak self] _ in self?.died() }
        signal(SIGPIPE, SIG_IGN)
        try proc.run()
        _ = try await request("initialize", ["clientInfo": ["name": "freehand", "title": "Freehand", "version": "0.1.0"],
                                             "capabilities": ["experimentalApi": true, "requestAttestation": false]])
        send(["method": "initialized"])
    }

    public func terminate() { proc.terminationHandler = nil; if proc.isRunning { proc.terminate() } }

    private func died() {
        output.fileHandleForReading.readabilityHandler = nil; errors.fileHandleForReading.readabilityHandler = nil
        let (pending, tail) = lock.withLock { () -> ([CheckedContinuation<JSON, Error>], String) in
            dead = true; defer { waiting = [:] }; return (Array(waiting.values), errorTail)
        }
        pending.forEach { $0.resume(throwing: CodexError(message: "codex stopped. \(tail)")) }
        onExit?(tail)
    }

    private func send(_ o: JSON) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(10)
        writer.async { [input] in try? input.fileHandleForWriting.write(contentsOf: d) }
    }

    public func request(_ method: String, _ params: JSON) async throws -> JSON {
        try await withCheckedThrowingContinuation { c in
            let id: Int? = lock.withLock { if dead { return nil }; nextID += 1; waiting[nextID] = c; return nextID }
            guard let id else { return c.resume(throwing: CodexError(message: "codex is not running")) }
            send(["id": id, "method": method, "params": params])
        }
    }

    private func receive(_ d: Data) {
        guard !d.isEmpty else { return }
        buffer.append(d)
        while let i = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<i]; buffer = Data(buffer[(i + 1)...])
            if let m = (try? JSONSerialization.jsonObject(with: line)) as? JSON { handle(m) }
        }
    }

    /// Images inside a tool result reach the model as raw text: unreadable, and some 28,000 tokens each (codex-cli 0.178.0).
    /// Added to the turn as an image instead, a screenshot is visible and costs about 1,300.
    private func reply(_ id: Any, _ call: JSON, _ result: JSON) async {
        let (items, images) = Self.split(result)
        var r = result; r["contentItems"] = items
        if !images.isEmpty, let thread = call["threadId"], let turn = call["turnId"] {
            let note: JSON = ["type": "text", "text": "[Screen after your last tool call. Sent by Freehand, not by the user.]", "text_elements": [Any]()]
            let input = [note] + images.map { ["type": "image", "url": $0] as JSON }
            if (try? await request("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": input])) == nil {
                r["contentItems"] = items + [["type": "inputText", "text": "(No screenshot this time. Call look.)"]]
            }
        }
        send(["id": id, "result": r])
    }
    static func split(_ result: JSON) -> (items: [JSON], images: [String]) {
        let all = result["contentItems"] as? [JSON] ?? []
        return (all.filter { $0["imageUrl"] == nil }, all.compactMap { $0["imageUrl"] as? String })
    }

    private func handle(_ m: JSON) {
        let params = m["params"] as? JSON ?? [:]
        if let method = m["method"] as? String {
            guard let id = m["id"] else { onNotification?(method, params); return }
            if method == "item/tool/call", let h = onToolCall {
                h(params) { [weak self] r in Task { await self?.reply(id, params, r) } }
            } else { // Freehand grants nothing else: no shell, no file edits, no permission requests.
                send(["id": id, "error": ["code": -32601, "message": "not supported by Freehand"]])
            }
        } else if let id = m["id"] as? Int, let c = lock.withLock({ waiting.removeValue(forKey: id) }) {
            if let e = m["error"] as? JSON { c.resume(throwing: CodexError(message: e["message"] as? String ?? "codex error")) }
            else { c.resume(returning: m["result"] as? JSON ?? [:]) }
        }
    }
}
