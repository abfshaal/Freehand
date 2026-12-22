import Foundation

/// A named terminal session with its panes, such as one in TUIOS.
public struct TerminalSession: Equatable, Sendable {
    public var name: String, folder: String, shown: Bool
    public init(name: String, folder: String = "", shown: Bool = false) { self.name = name; self.folder = folder; self.shown = shown }
}

/// What Quick needs to know about the Mac. Cheap to collect: no screenshot.
public struct Scene: Sendable {
    public var app = "", bundleID = "", browser = false, terminal = false // terminal: the app that shows the sessions is in front
    public var centre = CGPoint.zero                                      // of the front window, in screenshot pixels
    public var sessions: [TerminalSession] = []
    public var apps: Set<String> = []                                     // names of the installed apps, in lower case
    public init() {}
    public var shown: TerminalSession? { sessions.first { $0.shown } }
}

/// Everyday requests with only one possible meaning, done at once without asking a model.
/// Anything with the slightest doubt returns nil and goes to the model as before. Safety rules apply to these steps like any others.
public enum Quick {
    public struct Plan: Equatable, Sendable {
        public var actions: [Action], reply: String
        public var session: String? // the terminal session that now has the user's attention
        init(_ a: [Action], _ reply: String, session: String? = nil) { actions = a; self.reply = reply; self.session = session }
    }
    static func act(_ k: Action.Kind, _ set: (inout Action) -> Void) -> Action { var a = Action(k); set(&a); return a }
    static func key(_ k: String) -> Action { act(.key) { $0.keys = k } }
    static func session(_ name: String, _ text: String? = nil) -> Action { act(.session) { $0.element = name; $0.text = text } }

    // MARK: Names as people say them

    static let digits = ["zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10"]
    static func squeeze(_ words: [String]) -> String { words.map { digits[$0] ?? $0 }.joined().filter { $0.isLetter || $0.isNumber } }
    static func words(_ s: String) -> [String] { Gate.plain(s).split(separator: " ").map(String.init) }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b); var row = Array(0...b.count)
        for i in 0..<a.count {
            var last = row[0]; row[0] = i + 1
            for j in 0..<b.count { let up = row[j + 1]; row[j + 1] = min(up + 1, row[j] + 1, last + (a[i] == b[j] ? 0 : 1)); last = up }
        }
        return row[b.count]
    }
    /// The consonants, which speech to text gets right more often than the vowels.
    static func sound(_ s: String) -> String {
        s.replacingOccurrences(of: "ph", with: "f").reduce(into: "") { out, c in
            if "aeiouyhw".contains(c), !out.isEmpty { return }
            let k: Character = c == "c" || c == "q" ? "k" : c == "z" ? "s" : c
            if out.last != k { out.append(k) }
        }
    }
    static func score(_ said: String, _ name: String) -> Double {
        if said.isEmpty || name.isEmpty { return 0 }
        if said == name { return 1 }
        if said.count >= 4, name.hasPrefix(said) || name.hasSuffix(said) { return 0.9 }
        if min(said.count, name.count) < 4 { return 0 } // short names must be exact
        let a = sound(said), b = sound(name)
        if a.count >= 3, a == b { return 0.86 } // "new SOD" for newsseed
        return 1 - Double(distance(said, name)) / Double(max(said.count, name.count))
    }
    /// The one session that was named. nil if none is close, or if two are about as close.
    public static func find(_ spoken: [String], in all: [TerminalSession]) -> (session: TerminalSession, score: Double)? {
        let said = squeeze(spoken)
        let ranked = all.map { s -> (TerminalSession, Double) in
            let folder = squeeze(words((s.folder as NSString).lastPathComponent))
            return (s, max(score(said, squeeze(words(s.name))), 0.97 * score(said, folder)))
        }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= 0.78, ranked.count < 2 || ranked[1].1 <= best.1 - 0.1 || (best.1 == 1 && ranked[1].1 < 1) else { return nil }
        return (best.0, best.1)
    }

    // MARK: Plans

    static let opening = #"^(?:(?:please|now|okay|ok|hey|so|and|then|freehand|can you|could you|would you|i want you to|i want to|let's|let’s)[,.]?\s+)*"#
    static let nav = #"(?:(?:go|switch|jump|move|get|take me|bring me)(?:\s+(?:back|over))?\s+to|open(?:\s+up)?|show(?:\s+me)?|bring up|select|pick|focus(?:\s+on)?)"#
    static let ending = #"[,.]?\s*(?:and\s+|then\s+)*(?:send it|submit it|(?:press|hit) (?:enter|return))[.!]?$"#
    static let sends: Set<String> = ["send it", "send", "send that", "send this", "submit", "submit it", "press enter", "press return", "hit enter", "hit return", "yes send it", "okay send it", "ok send it"]
    static let articles: Set<String> = ["my", "the", "a", "an"]
    static let about: Set<String> = ["session", "sessions", "ghostty", "ghosty", "ghostie", "ghost", "tty", "terminal", "terminals", "tuios", "claude", "cloud", "code", "project", "agent"]
    static let filler: Set<String> = articles.union(about).union(["window", "tab", "called", "named", "one", "in", "on", "for"])
    /// While dictating, a piece that starts like this may be about the text, not part of it. The model decides.
    static let edits: Set<String> = ["delete", "remove", "undo", "change", "replace", "scroll", "open", "go", "switch", "click", "press", "stop", "clear", "erase", "select", "copy", "paste", "close", "no", "wait", "actually", "scratch", "sorry", "cancel", "move", "make", "fix", "correct", "send", "submit", "hit", "show", "capitalize", "put", "insert", "add", "start", "never"]

    static func match(_ pattern: String, _ s: String) -> [String]? {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]), let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// Naming one of the user's sessions is never small talk, so the gate need not be asked. nil: ask it.
    /// partial: the user is still talking, so "go to my ghost…" and "open the new…" have to wait for the rest of the name.
    public static func judge(_ heard: String, _ scene: Scene, partial: Bool) -> Heard? {
        guard !scene.sessions.isEmpty else { return nil }
        if !partial { return plan(heard, scene)?.actions.first?.kind == .session ? .act : nil }
        guard let m = match(opening + nav + #"\s+(.+)$"#, heard) else { return nil }
        let place = words(m[1]), bare = place.filter { !filler.contains($0) }, said = squeeze(bare)
        if !bare.isEmpty, let hit = find(bare, in: scene.sessions), hit.score >= 0.97, plan(heard, scene) != nil { return .act }
        if !about.isDisjoint(with: place) { return .wait }
        return !said.isEmpty && scene.sessions.contains { squeeze(words($0.name)).hasPrefix(said) } ? .wait : nil
    }

    /// "… but do not send it yet" is about the text, not part of it; "slash resume" means /resume. Both are for the model.
    static let notText = #"\b(?:do not|don't|don’t|dont|without)\s+(?:send|sending|run|running|submit|press|hit|enter)\b|^slash\s"#
    /// continuing: more of a text being dictated. typedInto: the session that the last text went to.
    public static func plan(_ heard: String, _ scene: Scene, continuing: Bool = false, typedInto: String? = nil) -> Plan? {
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines), w = words(text)
        guard !w.isEmpty, w.count < 400 else { return nil }
        let here = scene.terminal ? scene.shown : nil
        if let here, here.name == typedInto {
            if sends.contains(w.joined(separator: " ")) { return Plan([key("return")], "Sent", session: here.name) }
            if continuing { return edits.contains(w[0]) || text.range(of: notText, options: [.regularExpression, .caseInsensitive]) != nil ? nil : Plan([session(here.name, " " + text)], "Typed in \(here.name)", session: here.name) }
        }
        if continuing { return nil }
        return terminal(text, scene, here) ?? browser(w, scene) ?? address(text) ?? app(text, scene)
    }

    private static func terminal(_ text: String, _ scene: Scene, _ here: TerminalSession?) -> Plan? {
        guard !scene.sessions.isEmpty else { return nil }
        func typed(_ name: String, _ raw: String) -> Plan? {
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines), then: [Action] = []
            // "write a prompt asking …" describes the text; wording it is for the model.
            if t.range(of: #"^(?:(?:a|an|the|this|that|another|following|new)\s+)+(?:prompt|message|question|reply)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
            // "with the following and send it. …", "and send the following prompt. …": the words that ask are still in front of the prompt. Taking them off is for the model.
            if t.range(of: #"^(?:\S+\s+){0,6}?(?:the\s+)?following\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
            // "… but do not send it yet" is about the text, not part of it; "slash resume" means /resume.
            if t.range(of: notText, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
            if let m = match(ending, t), m[0].count < t.count { t = String(t.dropLast(m[0].count)); then = [key("return")] }
            t = t.split(whereSeparator: \.isNewline).joined(separator: " ")
            return t.isEmpty ? nil : Plan([session(name, t)] + then, then.isEmpty ? "Typed in \(name)" : "Sent to \(name)", session: name)
        }
        // "type …" with a terminal in front goes to the session on screen.
        if let here, let m = match(opening + #"(?:type(?:\s+in(?=[,:]))?|dictate|(?:prompt|tell|ask) (?:it|claude)(?:\s+(?:to|that)\b)?|prompt)[,:]?\s+(.+)$"#, text) {
            // "prompt freefall to …" names a session first; that is handled below.
            if words(m[1]).count > 0, named(m[1], scene.sessions) == nil { return typed(here.name, m[1]) }
        }
        // "tell freefall to …", "ask the freefall session why …"
        if let m = match(opening + #"(?:tell|ask|prompt)\s+(.+)$"#, text), let (s, rest) = named(m[1], scene.sessions) {
            return typed(s.name, rest.replacingOccurrences(of: #"^[,:]?\s*(?:to|that)\s+"#, with: "", options: [.regularExpression, .caseInsensitive]))
        }
        // "go to the freefall session", "open freefall and type …", "in freefall, type …"
        let parts = match(opening + "(" + nav + #"|in|on)\s+(.+?)(?:[,.]?\s+(?:and\s+|then\s+)*(?:(?:type|write)(?:\s+in(?=[,:]))?|dictate|(?:prompt|tell|ask) (?:it|claude)(?:\s+(?:to|that)\b)?|prompt|say)[,:]?\s+(.+))?(?:[,.]?\s+please)?[.!?]?$"#, text)
        guard let p = parts else { return nil }
        let place = words(p[2]), dictated = p[3]
        if ["in", "on"].contains(p[1].lowercased()), dictated.isEmpty { return nil }
        let explicit = !about.isDisjoint(with: place), bare = place.filter { !filler.contains($0) }
        // "the session one session" is session-1: try the name without the words that only say it is a session.
        let named = Array(place.filter { !articles.contains($0) }.reversed().drop { about.contains($0) }.reversed())
        let hit = find(place.filter { !articles.contains($0) }, in: scene.sessions) ?? (named.isEmpty ? nil : find(named, in: scene.sessions)) ?? (bare.isEmpty ? nil : find(bare, in: scene.sessions))
        if hit == nil, bare.isEmpty, place.contains(where: { digits[$0] != nil || Int($0) != nil }) { return nil } // a numbered session that was not found is not "the one in front"
        if let hit {
            // Without a word like "session" only a name said exactly will do, also in the terminal: "the Dashboard tab" is not the session dashboardseed.
            guard explicit || hit.score >= 0.97 else { return nil }
            return dictated.isEmpty ? Plan([session(hit.session.name)], hit.session.name, session: hit.session.name) : typed(hit.session.name, dictated)
        }
        if bare.isEmpty, explicit, place != ["claude"], let now = scene.shown { // "go to my terminal"
            return dictated.isEmpty ? Plan([session(now.name)], now.name, session: now.name) : typed(now.name, dictated)
        }
        return nil
    }
    /// A session name at the start of what follows "tell" or "ask". Exact names only: these sentences are otherwise for people.
    private static func named(_ s: String, _ all: [TerminalSession]) -> (TerminalSession, String)? {
        let raw = s.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let skip = raw.first.map { articles.contains(Gate.plain($0)) } == true ? 1 : 0
        for n in stride(from: min(4, raw.count - skip - 1), through: 1, by: -1) {
            guard let hit = find(raw[skip..<skip + n].flatMap { words($0) }, in: all), hit.score >= 0.97 else { continue }
            var rest = Array(raw[(skip + n)...])
            while let f = rest.first, ["session", "agent", "project"].contains(Gate.plain(f)) { rest.removeFirst() }
            return rest.isEmpty ? nil : (hit.session, rest.joined(separator: " "))
        }
        return nil
    }

    static let browserKeys: [(Set<String>, String, String)] = [
        (["new tab", "open new tab", "open a new tab"], "cmd+t", "New tab"),
        (["close tab", "close this tab", "close the tab"], "cmd+w", "Closed the tab"),
        (["reopen tab", "reopen the tab", "reopen closed tab", "reopen the last tab", "reopen the closed tab"], "cmd+shift+t", "Reopened"),
        (["next tab", "go to the next tab", "go to next tab"], "ctrl+tab", "Next tab"),
        (["previous tab", "go to the previous tab", "go to previous tab"], "ctrl+shift+tab", "Previous tab"),
        (["go back", "back", "go back a page", "previous page"], "cmd+[", "Back"),
        (["go forward", "forward"], "cmd+]", "Forward"),
        (["reload", "refresh", "reload the page", "refresh the page", "reload this page", "refresh this page", "refresh page", "reload page"], "cmd+r", "Reloading"),
        (["scroll to the top", "scroll to top", "go to the top", "scroll all the way up"], "cmd+up", "Top"),
        (["scroll to the bottom", "scroll to bottom", "go to the bottom", "scroll all the way down"], "cmd+down", "Bottom"),
    ]
    private static func browser(_ w: [String], _ scene: Scene) -> Plan? {
        let polite: Set<String> = ["please", "now", "okay", "ok", "freehand"]
        let p = w.filter { !polite.contains($0) }.joined(separator: " ")
        if scene.browser, let k = browserKeys.first(where: { $0.0.contains(p) }) { return Plan([key(k.1)], k.2) }
        let far: Double? = ["scroll down": 700, "scroll down more": 700, "scroll down a bit": 260, "scroll down a little": 260, "scroll up": -700, "scroll up more": -700, "scroll up a bit": -260, "scroll up a little": -260][p]
        if let far, scene.centre != .zero { return Plan([act(.scroll) { $0.x = scene.centre.x; $0.y = scene.centre.y; $0.dy = far }], "") }
        return nil
    }
    private static func app(_ text: String, _ scene: Scene) -> Plan? {
        // On a web page, "go to messages" is more likely a link there.
        guard let m = match(opening + #"(open(?: up)?|launch|start|switch to|go to)\s+(?:the\s+|my\s+)?(.+?)(?:\s+app)?(?:\s+please)?[.!]?$"#, text), !(scene.browser && m[1].lowercased() == "go to") else { return nil }
        let name = m[2].lowercased()
        guard scene.apps.contains(name), name != "terminal" || scene.sessions.isEmpty, (find(words(name), in: scene.sessions)?.score ?? 0) < 0.9 else { return nil }
        return Plan([act(.openApp) { $0.text = name }], "")
    }
    private static func address(_ text: String) -> Plan? {
        if let m = match(opening + #"(?:google|search google for|search the web for|search on google for)\s+(.+?)[.?!]?$"#, text), words(m[1]).count <= 20,
           let q = m[1].addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            return Plan([act(.openURL) { $0.text = "https://www.google.com/search?q=\(q)" }], "Searching")
        }
        guard let m = match(opening + #"(?:go to|open(?: up)?|visit|browse to)\s+(?:the\s+)?(?:website\s+|site\s+)?(.+?)[.!]?$"#, text) else { return nil }
        let site = m[1].lowercased().replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: .regularExpression)
        guard site.range(of: #"^(?:[a-z0-9-]+\.)+(?:com|org|net|io|ai|dev|co|ae|app|gov|edu|me|uk|sa|tv)$"#, options: .regularExpression) != nil else { return nil }
        return Plan([act(.openURL) { $0.text = "https://" + site }], "Opening \(site)")
    }

    /// "click Sign in": the words after click, if the request is only that.
    public static func clickTarget(_ heard: String) -> String? {
        guard let m = match(opening + #"(?:click|tap)(?:\s+on)?\s+(?:the\s+)?(.+?)(?:\s+(?:button|link|tab))?(?:\s+please)?[.!]?$"#, heard.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let w = words(m[1]); return (1...6).contains(w.count) && !["it", "that", "this", "here", "there"].contains(w[0]) ? w.joined(separator: " ") : nil
    }
    /// The only control on screen with exactly this name.
    public static func control(_ name: String, in list: String) -> Action? {
        if list.contains("(list cut short") { return nil }
        let hits = LocalClient.controls(list).filter { Gate.plain($0.label) == name }
        guard let h = hits.first, hits.allSatisfy({ abs($0.x - h.x) < 12 && abs($0.y - h.y) < 12 }), !h.line.hasSuffix(" disabled") else { return nil }
        return act(.click) { $0.x = h.x; $0.y = h.y }
    }
}
