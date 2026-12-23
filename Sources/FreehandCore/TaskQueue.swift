import Foundation

/// What the user asked for while something else was being done. Each waits its turn and then runs as a request of its own, with a fresh look at the screen.
public struct TaskQueue: Sendable {
    public struct Item: Equatable, Sendable {
        /// The user's words, one entry for each phrase. A phrase that is still being spoken is replaced as it grows.
        public var parts: [String]
        public var draft: Bool, open: Bool // open: the user had not finished saying it
        public var words: String { parts.joined(separator: " ") }
    }
    public private(set) var items: [Item] = []
    /// Set while a question or a failure holds the rest up.
    public private(set) var pausedAt: Date?
    private var added = Date.distantPast
    public init() {}

    public var isEmpty: Bool { items.isEmpty }
    public var isPaused: Bool { pausedAt != nil }
    public mutating func add(_ words: String, draft: Bool = false, open: Bool = false, now: Date = Date()) { items.append(Item(parts: [words], draft: draft, open: open)); added = now }
    /// More of the request that was added last: a further phrase, or the same one now that more of it is known.
    public mutating func extend(_ words: String, replacing: Bool = false, open: Bool = false, now: Date = Date()) {
        guard !items.isEmpty else { return }
        let i = items.count - 1
        if replacing { items[i].parts[items[i].parts.count - 1] = words } else { items[i].parts.append(words) }
        items[i].open = open; added = now
    }
    /// People correct themselves at once. Later, "no, the other one" is about what they see being done.
    public func isFresh(now: Date = Date()) -> Bool { !items.isEmpty && now.timeIntervalSince(added) < 5 }
    public mutating func clear() { items = []; pausedAt = nil }

    /// What was running has ended. The next one starts, unless the user has to say something first, or it may rest on a step that did not work.
    public mutating func next(after reply: String, failed: Bool = false, now: Date = Date()) -> Item? {
        guard let first = items.first else { pausedAt = nil; return nil }
        let asks = reply.trimmingCharacters(in: .whitespaces).hasSuffix("?")
        if failed || Self.wentWrong(reply) || (asks && !(Self.offers(reply) && Self.answers(first.words))) { pausedAt = now; return nil }
        return resume()
    }
    /// Something else runs first; what waits comes after it.
    public mutating func release() { pausedAt = nil }
    /// The user said to go on.
    public mutating func resume() -> Item? { pausedAt = nil; return items.isEmpty ? nil : items.removeFirst() }

    /// "Go ahead and send it" said early still answers "Should I send it?".
    static func answers(_ words: String) -> Bool {
        Intent.isYes(words) || Gate.plain(words).range(of: #"^(?:uh |um |so |and |then |yes |yeah |okay |ok |please )*(?:go ahead|send|run|do) (?:and |it|that|this)"#, options: .regularExpression) != nil
    }
    private static func offers(_ reply: String) -> Bool { reply.range(of: #"\b(?:should I|shall I|do you want|want me|ready to)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
    static func wentWrong(_ reply: String) -> Bool {
        Gate.plain(reply).range(of: #"\b(?:couldn't|could not|can't|cannot|not sure|don't see|do not see|don't know|didn't work|not done|left it (?:to|for) you|there is no|there's no|no matches|no \w+ (?:matches|called|named)|still there|failed|could not finish)\b"#, options: .regularExpression) != nil
    }
}

/// Whether something said while a task runs can wait for its turn. Only words that plainly ask for a next step do. Everything else reaches the task at once,
/// as a correction must. The small model on this Mac called every phrase a correction, so this goes by how the phrase begins.
public enum Turn {
    static let verbs = Set("do open go got switch click press hit search find send sent tell ask inform close take copy paste write type start scroll refresh reload show play create delete remove add move make turn set put reply read run install download check look log sign select choose complete finish call message email swap clear".split(separator: " ").map(String.init))
    private static func has(_ s: String, _ r: String) -> Bool { s.range(of: r, options: .regularExpression) != nil }

    /// "Send the following prompt." What comes next is the prompt, whatever it asks for. "Send that prompt" points back at one that is there already.
    public static func awaitsText(_ s: String) -> Bool {
        let q = Gate.plain(s)
        return !has(q, #"\b(?:that|the|my|your|our) (?:prompt|message)$"#) && has(q, #"(?:the following(?: \w+)?|this (?:prompt|message)|saying|inform (?:him|her|them)|prompt|message)$"#)
    }
    /// after: what the user said before this.
    public static func isNext(_ text: String, after: String) -> Bool {
        let p = Gate.plain(text)
        if has(p, #"^(?:(?:uh|um|hm|so|and) )*(?:no|nope|not|wait|actually|sorry|just|don't|do not|i said|i mean|i meant|do you|did you|are you)\b"#) { return false }
        if has(p, #"\b(?:instead|i said|i meant|stop|cancel|undo)\b"#) || has(text.lowercased(), #", not (?:a|an|the)\b"#) { return false }
        if awaitsText(after) { return false }
        if has(p, #"^(?:(?:uh|um|so|and|then|also) )*(?:after|once|when) (?:you|it|that|this)\b.*\b(?:i want|please|open|go to|send|tell|push|close|switch)\b"#) { return true }
        let words = p.split(separator: " ").map(String.init)
        if let i = words.indices.first(where: { $0 >= 2 && $0 + 1 < words.count && $0 <= 11 && words[$0] == "to" && ["you", "us"].contains(words[$0 - 1]) && words[$0 - 2] == "want" }), verbs.contains(words[i + 1]) { return true }
        let filler: Set<String> = ["uh", "um", "so", "and", "then", "now", "okay", "ok", "yeah", "yes", "alright", "also", "please", "hm", "mm", "let's", "can", "could", "you"]
        let rest = Array(words.drop(while: filler.contains))
        guard let first = rest.first, verbs.contains(first) else { return false }
        if first == "go", rest.count > 1, !["to", "back", "ahead", "into", "down", "up", "there"].contains(rest[1]) { return false }
        return rest.count > 1 || ["refresh", "reload", "scroll"].contains(first)
    }
}
