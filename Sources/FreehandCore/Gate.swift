import Foundation

public enum Heard: String, Sendable, CaseIterable { case act, chat, prompt, note, wait, ignore, stop }
/// What a phrase is when it comes while the user is dictating text or drafting a prompt.
public enum Follow: String, Sendable, CaseIterable { case more, change, command, done, ignore }

/// Decides whether something said near an open microphone is meant for Freehand. Runs on this Mac.
public struct Gate: Sendable {
    public var url: URL, model: String
    public init(url: URL = URL(string: "http://127.0.0.1:11435")!, model: String = "llama3.2:3b") { self.url = url; self.model = model }

    /// For a finished phrase.
    static let system = """
    You gate a live voice assistant that controls the user's Mac. You see what the user just said aloud (speech to text, may contain errors). Pick one label:
    act = a complete request to do something on the computer, a correction of what it is doing now, or an answer to a question the assistant just asked
    chat = a complete question or remark addressed to the assistant that needs a written answer, not computer control
    prompt = the user wants a prompt written for another AI model or coding agent: they announce it ("start writing this prompt", "write the following prompt", "prompt it with", "draft a prompt that") and usually say what it should ask or tell. Only writing it, nothing else first.
    note = the user describes or explains a problem, an observation or an idea in their own work, and asks for nothing yet; they may say next what to do with it. Anything about what the assistant did, is doing or should do is act, never note.
    wait = the sentence is unfinished; more words are coming
    ignore = not for the assistant: talking to someone else, thinking aloud, background speech, filler
    stop = wants the assistant to stop or cancel right now
    Examples:
    "start writing this prompt and ask it why the page is slow" -> prompt
    "okay write the following prompt, tell the model to tidy the readme" -> prompt
    "draft a prompt asking it to list the open bugs" -> prompt
    "start typing this prompt" -> prompt
    "type hello world in the search box" -> act
    "open the terminal and run the tests" -> act
    "what does this error mean?" -> chat
    "the login page is broken, nothing happens when I click submit" -> note
    "I think the cache is never cleared after a deploy" -> note
    "send that to the model" -> act
    "tell the session about that" -> act
    "you are clicking the wrong spot, click the blue box" -> act
    "not that one, the second tab" -> act
    Reply with JSON only.
    """
    /// For a phrase still being spoken: far fewer early and false starts on half sentences, but too hesitant on whole ones.
    static let partial = """
    You gate a live voice assistant that controls the user's Mac. You see what the user has said so far, often cut off mid-sentence (speech to text, may contain errors). Pick one label:
    act = tells the computer to do something, and it is already clear what to do and to which thing; or corrects what the assistant is doing now
    chat = a complete question for the assistant that needs a written answer, not computer control
    prompt = announces a prompt to be written for another AI model or coding agent ("start writing this prompt and", "write the following prompt"); the rest is still coming
    note = describes or explains something about their work and asks for nothing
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
    "the export gives me an empty file" -> note
    "start writing this prompt and ask it" -> prompt
    "make the text" -> wait
    "make the text bigger" -> act
    "turn the brightness" -> wait
    "turn the brightness up" -> act
    Reply with JSON only.
    """
    /// For a phrase said while text is being dictated. Whether it belongs to the text is a judgement, so no list of words decides it.
    static let following = """
    You help a live voice assistant that controls the user's Mac. The assistant is typing text that the user dictates aloud. You see what is being dictated, the last words dictated, and what the user said next (speech to text, may contain errors). Decide what the new words are. Pick one label:
    more = more words of the same text: they carry on what is being dictated and should be typed too. In a prompt for another AI model, further instructions for that model ("tell it to", "ask it", "it should") are more.
    change = the user wants what was already dictated changed: a correction, a replacement, or removing part of it
    command = a new request to the assistant itself, not text to type: opening or switching to something, clicking, scrolling, sending or submitting the text, or a different task somewhere else on the computer (another app, an event, an email, a setting, a website), or a question about something else
    done = the user says the text is finished and asks for nothing else
    ignore = said to another person or about people and things in the room, thinking aloud, background speech. A remark about what he, she or they did or said, with no link to the text, is ignore.
    Ask yourself: would these words make sense written inside that text? Then it is more. Do they change the text? Then change. Are they about anything else on the computer? Then command.
    Examples:
    dictating a message to Sam, last "see you at six", now "and bring the charger" -> more
    dictating a message to Sam, last "see you at six", now "no, make it seven" -> change
    dictating a message to Sam, last "see you at six", now "send it" -> command
    dictating a message to Sam, last "see you at six", now "open the calendar" -> command
    dictating a message to Sam, last "see you at six", now "now set a reminder for Monday morning" -> command
    dictating a prompt for another AI model, last "ask it to check the logs", now "and tell it to be brief" -> more
    dictating a prompt for another AI model, last "ask it to check the logs", now "it should answer in one paragraph" -> more
    dictating a prompt for another AI model, last "ask it to check the logs", now "turn the volume down" -> command
    dictating a prompt for another AI model, last "ask it to check the logs", now "remove the last part" -> change
    dictating a note, last "buy eggs", now "archive the email from the bank" -> command
    dictating a note, last "buy eggs", now "okay that's everything" -> done
    dictating a note, last "buy eggs", now "did you feed the cat?" -> ignore
    dictating a note, last "buy eggs", now "she said she would call back later" -> ignore
    dictating a prompt for another AI model, last "ask it to check the logs", now "no he left an hour ago" -> ignore
    dictating a message to Sam, last "see you at six", now "can you pass me the water?" -> ignore
    Reply with JSON only.
    """
    /// For a sentence that stops the work under way: "stop that and open the terminal" is also a request.
    static let after = """
    The user told a voice assistant to stop what it is doing. You see their whole sentence (speech to text, may contain errors). Does the same sentence also ask for something to be done next? Pick one label:
    more = besides stopping, it asks for something else: opening, going to, clicking, writing, sending, searching, reading, playing or changing something
    nothing = it only stops or cancels, perhaps with a reason or a complaint
    Examples:
    "stop and open the notes" -> more
    "stop what you're doing, go to the second tab" -> more
    "no stop, I want the other window" -> more
    "cancel that and tell me the time" -> more
    "stop what you're doing" -> nothing
    "stop pressing that button" -> nothing
    "no stop, this is the wrong page" -> nothing
    "stop, I will do it" -> nothing
    "never mind, leave it" -> nothing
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
    /// Only an instruction to send what was written, and nothing else: "so now go ahead and send it". Never part of the text itself.
    static func isSend(_ s: String) -> Bool {
        plain(s).range(of: #"^(?:(?:uh|um|so|and|then|now|okay|ok|yes|yeah|alright|please|just|you can|can you|i want you to) )*(?:go ahead and (?:then )?)?(?:(?:send|submit) (?:it|that|this|the (?:prompt|message))|send|submit|(?:press|hit) (?:enter|return|send))(?: (?:now|please|off|then|for me|to (?:him|her|them)))*$"#, options: .regularExpression) != nil
    }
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
        if !partial, doing != nil, Self.isSend(text) { return .act }
        var user = "Assistant is currently: \(doing ?? "idle")\n"
        if asked, let a = assistantSaid { user += "Assistant just asked: \"\(a.suffix(200))\"\n" }
        user += "User said: \"\(text)\""
        return await ask(partial ? Self.partial : Self.system, user) ?? .ignore // if the classifier is down, do nothing rather than guess with an open microphone
    }
    /// dictating: what the text is ("a prompt for another AI model", or the request that began it). last: the words dictated just before.
    public func follow(_ text: String, dictating: String, last: String) async -> Follow {
        // If the classifier is down, the words are typed, as they were before it was asked.
        await ask(Self.following, "The user is dictating: \(dictating.prefix(200))\nLast dictated: \"\(last.suffix(200))\"\nUser now said: \"\(text)\"") ?? .more
    }
    /// Whether a sentence that says stop also asks for something else. If the classifier is down, only the stop counts.
    public func asksMore(_ text: String) async -> Bool {
        let a: After? = await ask(Self.after, "User said: \"\(text)\"")
        return a == .more
    }
    enum After: String, CaseIterable { case more, nothing }
    private func ask<L: RawRepresentable & CaseIterable>(_ system: String, _ user: String) async -> L? where L.RawValue == String {
        let body: [String: Any] = [
            "model": model, "stream": false, "think": false, "keep_alive": "30m",
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "format": ["type": "object", "properties": ["label": ["type": "string", "enum": L.allCases.map(\.rawValue)]], "required": ["label"]] as [String: Any],
            "options": ["temperature": 0, "num_predict": 20, "num_ctx": 2048],
        ]
        var r = URLRequest(url: url.appendingPathComponent("api/chat"), timeoutInterval: 6)
        r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (d, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let c = (j["message"] as? [String: Any])?["content"] as? String,
              let l = (try? JSONSerialization.jsonObject(with: Data(c.utf8))) as? [String: Any], let s = l["label"] as? String else { return nil }
        return L(rawValue: s)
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
    mutating func touch(now: Date = Date()) { since = now }
    func joined(with s: String) -> String { var u = self; u.add(s); return u.text }
}
