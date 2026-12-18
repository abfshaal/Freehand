import Foundation

/// Which larger model does the work: Terra through the Codex CLI, or an OpenAI-compatible server the user runs.
public enum Brain: Equatable, Sendable {
    case terra(model: String, effort: String)
    case server(URL)
}

/// What the user chose in the setup window. Launch variables still win, so development setups keep working.
public struct Preferences: Equatable, Sendable {
    public var brain: Brain
    public init(brain: Brain) { self.brain = brain }

    public static let defaultModel = "gpt-6.1-terra", defaultEffort = "low"

    public static func load(_ d: UserDefaults = .standard, env: [String: String] = ProcessInfo.processInfo.environment) -> Preferences {
        if let u = env["FREEHAND_LOCAL_URL"].flatMap(serverURL) { return Preferences(brain: .server(u)) }
        let model = env["FREEHAND_MODEL"] ?? d.string(forKey: "terraModel") ?? defaultModel
        let effort = env["FREEHAND_EFFORT"] ?? d.string(forKey: "terraEffort") ?? defaultEffort
        if d.string(forKey: "brain") == "server", let u = d.string(forKey: "serverURL").flatMap(serverURL) { return Preferences(brain: .server(u)) }
        return Preferences(brain: .terra(model: model, effort: effort))
    }
    public func save(_ d: UserDefaults = .standard) {
        switch brain {
        case .terra: d.set("terra", forKey: "brain")
        case .server(let u): d.set("server", forKey: "brain"); d.set(u.absoluteString, forKey: "serverURL")
        }
    }

    /// "127.0.0.1:8960" or "http://host:8960/v1/" become "http://…/v1": OpenAI-compatible servers answer under /v1.
    public static func serverURL(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard var c = URLComponents(string: s), ["http", "https"].contains(c.scheme?.lowercased() ?? ""), let h = c.host, !h.isEmpty else { return nil }
        if c.path.isEmpty { c.path = "/v1" }
        return c.url
    }
}

/// Everything Freehand needs before the first conversation, in the order the setup window shows it.
public enum Need: String, CaseIterable, Sendable {
    case microphone, accessibility, screenRecording, brain, speechModel, gateRuntime, gateModel
}

/// One reading of the Mac's state. The setup window opens whenever something is missing.
public struct Health: Equatable, Sendable {
    public var microphone = false, accessibility = false, screenRecording = false
    public var brainReady = false, speechModel = false, gateRuntime = false, gateModel = false
    public init() {}
    public var missing: [Need] {
        Need.allCases.filter { n in
            switch n {
            case .microphone: !microphone
            case .accessibility: !accessibility
            case .screenRecording: !screenRecording
            case .brain: !brainReady
            case .speechModel: !speechModel
            case .gateRuntime: !gateRuntime
            case .gateModel: !gateModel
            }
        }
    }
    public var complete: Bool { missing.isEmpty }
}

/// One line of Ollama's streamed /api/pull reply.
public struct PullProgress: Equatable, Sendable {
    public var status: String, fraction: Double?
    public static func parse(_ line: String) -> PullProgress? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        if let e = o["error"] as? String { return PullProgress(status: "error: " + e, fraction: nil) }
        let total = (o["total"] as? NSNumber)?.doubleValue, done = (o["completed"] as? NSNumber)?.doubleValue
        return PullProgress(status: o["status"] as? String ?? "", fraction: total.flatMap { t in t > 0 ? min(1, (done ?? 0) / t) : nil })
    }
}
