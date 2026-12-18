import Foundation

public enum Heard: String, Sendable, CaseIterable { case act, chat, wait, ignore, stop }

/// Decides whether something said near an open microphone is meant for Freehand. Runs on this Mac.
public struct Gate: Sendable {
    public var url: URL, model: String
    public init(url: URL = URL(string: "http://127.0.0.1:11435")!, model: String = "llama3.2:3b") { self.url = url; self.model = model }

    /// For a finished phrase.
    static let system = """
    You gate a live voice assistant that controls the user's Mac. You see what the user just said aloud (speech to text, may contain errors). Pick one label:
    act = a complete request to do something on the computer, a correction of what it is doing now, or an answer to a question the assistant just asked
    chat = a complete question or remark addressed to the assistant that needs a written answer, not computer control
    wait = the sentence is unfinished; more words are coming
    ignore = not for the assistant: talking to someone else, thinking aloud, background speech, filler
    stop = wants the assistant to stop or cancel right now
    Reply with JSON only.
    """
    /// For a phrase still being spoken: far fewer early and false starts on half sentences, but too hesitant on whole ones.
    static let partial = """
    You gate a live voice assistant that controls the user's Mac. You see what the user has said so far, often cut off mid-sentence (speech to text, may contain errors). Pick one label:
    act = tells the computer to do something, and it is already clear what to do and to which thing; or corrects what the assistant is doing now
    chat = a complete question for the assistant that needs a written answer, not computer control
    wait = cut off before it is clear what to do or to which thing
    ignore = not for the assistant: talking to or about other people, physical things in the room, thinking aloud, background speech, filler
    stop = wants the assistant to stop or cancel right now
    Examples:
    "open the" -> wait
    "open notes" -> act
    "can you" -> wait
    "scroll down" -> act
    "go to" -> wait
    "move the window to the" -> wait
    "I think he" -> ignore
    "I opened the" -> ignore
    "can you bring me" -> ignore
    "put the plates" -> ignore
    "why is this page so slow" -> chat
    "make the text" -> wait
    "make the text bigger" -> act
    "turn the brightness" -> wait
    "turn the brightness up" -> act
    Reply with JSON only.
    """
    /// A request cannot end on one of these, so the model is not even asked.
    static let hanging = Set("a an the my your this that these those to in on at of for from with into onto by and or then so but if i you we he she it's is are was can could would will please okay ok first next now just also open close go switch click press move make turn put set play start launch show find bring take get hide change scroll drag select pick choose use want need let like called named all some other".split(separator: " ").map(String.init))
    /// What follows these is content, so wait for the pause instead of acting on half of it.
    static let openEnded: Set<String> = ["type", "write", "say", "message", "reply", "text", "email", "search", "dictate", "note", "remind", "rename", "enter", "add", "post", "comment", "ask", "tell", "google", "send", "delete", "buy", "pay"]
    static func needsMore(_ s: String) -> Bool {
        let w = plain(s).split(separator: " ").map(String.init)
        if w.count < 4, ["make", "turn", "put", "set", "move"].contains(w.first ?? "") { return true } // "make this window", "turn the volume"
        return w.last.map(hanging.contains) ?? true || w.contains(where: openEnded.contains)
    }
    static func isDictation(_ s: String) -> Bool {
        let verbs: Set<String> = ["type", "write", "say", "saying", "dictate", "prompt", "message", "reply", "text", "email", "tell", "ask", "note", "comment", "post"]
        return plain(s).split(separator: " ").contains { verbs.contains(String($0)) }
    }
    /// Said about the text rather than as part of it.
    static func endsDictation(_ s: String) -> Bool {
        let p = plain(s)
        return p.split(separator: " ").count <= 6 && ["send it", "send that", "send this", "send the message", "press enter", "press return", "hit enter", "hit return", "submit", "run it", "that's it", "that's all", "i'm done", "delete that", "undo that", "clear that"].contains { (" " + p + " ").contains(" " + $0 + " ") }
    }
    /// A spoken answer to "Freehand needs your OK": only "yes", or "cancel" or "no", alone or with a word like "please". Never left to a model: nil is not an answer.
    public static func reply(_ text: String) -> Bool? {
        let polite: Set<String> = ["please", "thanks", "thank", "you", "freehand"]
        switch Set(plain(text).split(separator: " ").map(String.init)).subtracting(polite) {
        case ["yes"]: return true
        case ["cancel"], ["no"]: return false
        default: return nil
        }
    }
    static func isPadding(_ s: String) -> Bool { plain(s).split(separator: " ").allSatisfy { ["please", "for", "me", "now", "thanks", "thank", "you", "yeah", "okay", "ok", "um", "uh"].contains($0) } }
    static let stops: Set<String> = ["stop", "stop it", "stop that", "stop stop", "cancel", "cancel that", "wait stop", "no stop", "hold on", "wait wait", "wait wait hold on",
                                     "never mind", "nevermind", "don't", "no don't", "no don't do that", "freehand stop", "abort"]
    static let fillers: Set<String> = ["", "uh", "um", "hmm", "mm", "mhm", "okay", "ok", "yeah", "so", "ah", "oh", "hm", "uh huh", "right", "you", "thank you"]

    static func plain(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "’", with: "'").components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// Cases that must not depend on a model: stopping has to be instant and certain.
    public static func rule(_ text: String, working: Bool, asked: Bool) -> Heard? {
        let p = plain(text)
        if stops.contains(p) { return .stop }
        if asked, ["yes", "yeah", "no", "okay", "ok"].contains(p) { return .act }
        if fillers.contains(p) { return .ignore }
        return nil
    }

    public func classify(_ text: String, doing: String?, assistantSaid: String?, partial: Bool = false) async -> Heard {
        let asked = assistantSaid?.trimmingCharacters(in: .whitespaces).hasSuffix("?") == true
        if let r = Self.rule(text, working: doing != nil, asked: asked) { return r }
        var user = "Assistant is currently: \(doing ?? "idle")\n"
        if asked, let a = assistantSaid { user += "Assistant just asked: \"\(a.suffix(200))\"\n" }
        user += "User said: \"\(text)\""
        let body: [String: Any] = [
            "model": model, "stream": false, "think": false, "keep_alive": "30m",
            "messages": [["role": "system", "content": partial ? Self.partial : Self.system], ["role": "user", "content": user]],
            "format": ["type": "object", "properties": ["label": ["type": "string", "enum": Heard.allCases.map(\.rawValue)]], "required": ["label"]] as [String: Any],
            "options": ["temperature": 0, "num_predict": 20, "num_ctx": 2048],
        ]
        var r = URLRequest(url: url.appendingPathComponent("api/chat"), timeoutInterval: 6)
        r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        // If the classifier is down, do nothing rather than guess with an open microphone.
        guard let (d, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let c = (j["message"] as? [String: Any])?["content"] as? String,
              let l = (try? JSONSerialization.jsonObject(with: Data(c.utf8))) as? [String: Any], let s = l["label"] as? String else { return .ignore }
        return Heard(rawValue: s) ?? .ignore
    }

    /// Whether the detection model is already on this Mac.
    public func hasModel() async -> Bool {
        var r = URLRequest(url: url.appendingPathComponent("api/tags"), timeoutInterval: 2); r.httpMethod = "GET"
        guard let (d, _) = try? await URLSession.shared.data(for: r), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        let names = (o["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        return names.contains(model) || names.contains(model + ":latest")
    }
    /// Downloads the detection model, reporting progress from 0 to 1.
    public func pull(progress: @escaping @Sendable (PullProgress) -> Void) async throws {
        var r = URLRequest(url: url.appendingPathComponent("api/pull"), timeoutInterval: 3600); r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
        let (bytes, response) = try await URLSession.shared.bytes(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CodexError(message: "Ollama refused the download") }
        for try await line in bytes.lines {
            guard let p = PullProgress.parse(line) else { continue }
            if p.status.hasPrefix("error: ") { throw CodexError(message: String(p.status.dropFirst(7))) }
            progress(p)
        }
    }
    public func reachable() async -> Bool {
        var r = URLRequest(url: url.appendingPathComponent("api/version"), timeoutInterval: 1); r.httpMethod = "GET"
        return ((try? await URLSession.shared.data(for: r))?.1 as? HTTPURLResponse)?.statusCode == 200
    }
}

/// Joins pieces of a sentence that was split by a pause.
public struct Utterance: Sendable {
    public private(set) var text = "", since = Date.distantPast
    public init() {}
    public mutating func add(_ s: String, now: Date = Date()) {
        if now.timeIntervalSince(since) > 8 { text = "" }
        text = text.isEmpty ? s : text.trimmingCharacters(in: CharacterSet(charactersIn: " .…,")) + " " + s
        since = now
    }
    public mutating func clear() { text = "" }
    func joined(with s: String) -> String { var u = self; u.add(s); return u.text }
}
