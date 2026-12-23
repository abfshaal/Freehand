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

/// Which model is at work, in words for the menu and the Settings window.
public struct RunningModel: Equatable, Sendable {
    public enum Server: Equatable, Sendable { case asking, serves(String), silent }
    public let name: String, detail: String, works: Bool

    public init(_ brain: Brain, server: Server = .asking) {
        switch brain {
        case .terra(let model, let effort):
            name = model.split(separator: "-").enumerated().map { $0 == 0 ? $1.uppercased() : $0 == 1 ? "-\($1)" : " \($1.capitalized)" }.joined()
            detail = "Through your ChatGPT account, \(effort) effort"; works = true
        case .server(let url):
            let at = (url.host ?? url.absoluteString) + (url.port.map { ":\($0)" } ?? "")
            switch server {
            case .asking: name = "Asking the model server…"; detail = "Your model server at \(at)"; works = true
            case .serves(let n): name = n; detail = "Your model server at \(at)"; works = true
            case .silent: name = "Model server not answering"; detail = "Nothing answers at \(at)"; works = false
            }
        }
    }
    /// What the next ordinary start uses, when launch variables chose something else for this one.
    public static func usual(_ d: UserDefaults = .standard, env: [String: String] = ProcessInfo.processInfo.environment) -> Brain? {
        let usual = Preferences.load(d, env: [:]).brain
        return Preferences.load(d, env: env).brain == usual ? nil : usual
    }
}

/// Where Freehand keeps the tools it downloads for the user.
public enum Paths {
    public static var support: URL {
        if let s = ProcessInfo.processInfo.environment["FREEHAND_SUPPORT"] { return URL(fileURLWithPath: s) } // for trying installs without touching the real folder
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Freehand")
    }
}

/// Everyday settings from the Settings window.
public enum AppSettings {
    public static let quietChoices = [5, 10, 20, 30]
    /// Minutes without a request before the microphone turns itself off.
    public static func quietMinutes(_ d: UserDefaults = .standard) -> Int { let v = d.integer(forKey: "quietMinutes"); return v > 0 ? v : 10 }
    public static func setQuietMinutes(_ m: Int, _ d: UserDefaults = .standard) { d.set(m, forKey: "quietMinutes") }
    /// Whether Freehand stops for a yes before it sends, deletes, buys or runs something. Off: the user's own words decide. FREEHAND_ASK=1 or 0 sets it for one launch.
    public static func asksFirst(_ d: UserDefaults = .standard, env: [String: String] = ProcessInfo.processInfo.environment) -> Bool { env["FREEHAND_ASK"].map { $0 == "1" } ?? d.bool(forKey: "askFirst") }
    public static func setAsksFirst(_ on: Bool, _ d: UserDefaults = .standard) { d.set(on, forKey: "askFirst") }
    public static func checksUpdates(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: "checkUpdates") as? Bool ?? true }
    public static func setChecksUpdates(_ on: Bool, _ d: UserDefaults = .standard) { d.set(on, forKey: "checkUpdates") }
    /// Whether only the owner's voice counts. It needs a voice to compare with, so it is off until one is recorded.
    public static func onlyMyVoice(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: "onlyMyVoice") }
    public static func setOnlyMyVoice(_ on: Bool, _ d: UserDefaults = .standard) { d.set(on, forKey: "onlyMyVoice") }
    /// Whether Freehand remembers what the user opens. With a server of their own it does unless they say no; the list would go to a cloud model with every request, so there it waits for a yes.
    public static func remembers(_ brain: Brain, _ d: UserDefaults = .standard) -> Bool {
        if case .server = brain { return d.object(forKey: "remember") as? Bool ?? true }
        return d.bool(forKey: "rememberInCloud")
    }
    public static func setRemembers(_ on: Bool, _ brain: Brain, _ d: UserDefaults = .standard) {
        if case .server = brain { d.set(on, forKey: "remember") } else { d.set(on, forKey: "rememberInCloud") }
    }
}

/// A published release of Freehand, from GitHub's "latest release" reply.
public struct Release: Equatable, Sendable {
    public var version: String, page: URL
    public static func parse(_ data: Data) -> Release? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let tag = o["tag_name"] as? String,
              let page = (o["html_url"] as? String).flatMap(URL.init(string:)), o["draft"] as? Bool != true, o["prerelease"] as? Bool != true else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page)
    }
    /// "0.2.0" is newer than "0.1.9"; anything after "-" or "+" is ignored, so a local build of 0.1.0 is not offered 0.1.0 again.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            let core = (s.hasPrefix("v") ? String(s.dropFirst()) : s).split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? ""
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) { let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0; if l != r { return l > r } }
        return false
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
