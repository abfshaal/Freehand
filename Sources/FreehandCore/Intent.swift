import Foundation

/// When Freehand holds a step up for a yes: a choice made in the setup window, in Settings, or at launch with FREEHAND_ASK.
public enum Approval: Sendable {
    case ask, infer, setting
    var asks: Bool { switch self { case .ask: true; case .infer: false; case .setting: AppSettings.asksFirst() } }
}

/// Reads from the user's own words whether they asked for something consequential, so that nothing has to be confirmed.
/// Nothing on the screen counts, only what the user said.
enum Intent {
    /// What a step does, and the words that can only mean the user wants it. Words that are also names of things ("message", "order", "post") are not here: for those the model has to quote the user.
    private static let kinds: [(name: String, step: String, said: String)] = [
        ("send", "send|submit|post|publish", "send|sending|submit|submitting|publish|publishing|(?:press|hit|pressing|hitting) (?:enter|return)"),
        ("run", "run this command|run this in", "run|running|execute|executing|send|sending|submit|submitting|(?:press|hit|pressing|hitting) (?:enter|return)"),
        ("delete", "delete|erase|remove|trash|discard|don't save", "delete|deleting|erase|erasing|remove|removing|discard|discarding|get rid of|throw away|trash (?:it|this|that|them)"),
        ("buy", "buy|pay|purchase|order|checkout|check out", "buy|buying|purchase|purchasing|place the order"),
        ("subscribe", "subscribe", "subscribe|subscribing"), ("unsubscribe", "unsubscribe", "unsubscribe|unsubscribing"),
        ("install", "install", "install|installing"), ("uninstall", "uninstall", "uninstall|uninstalling"),
        ("sign out", "sign out|log out", "sign out|log out|sign me out|log me out"),
        ("shut down", "shut down", "shut down|shutting down"), ("restart", "restart", "restart|restarting|reboot|rebooting"),
    ]
    private static func has(_ s: String, _ words: String) -> Bool { s.range(of: "\\b(?:\(words))\\b", options: .regularExpression) != nil }

    /// Stands for the step when the user is asked about it and answers "yes": the same kind of step may then go ahead by another way.
    static func kind(_ why: String) -> String {
        let k = found(why).map(\.name)
        return k.isEmpty ? why : k.joined(separator: "+")
    }
    private static func found(_ why: String) -> [(name: String, step: String, said: String)] {
        // Only the first line says what the step is. The rest is the text or the script.
        let line = why.prefix { $0 != "\n" }.lowercased().replacingOccurrences(of: "’", with: "'")
        return kinds.filter { has(line, $0.step) }
    }

    /// The user's own words, without the notes Freehand adds to a request for the model.
    static func words(_ said: String) -> String {
        said.split(separator: "\n").compactMap { l -> Substring? in
            if l.hasPrefix("(") || l.hasPrefix(Agent.draftHeader) { return nil }
            for p in ["Spoken ideas: ", "The change: "] where l.hasPrefix(p) { return l.dropFirst(p.count) }
            return l
        }.joined(separator: "\n")
    }
    static func isYes(_ said: String) -> Bool {
        let w = Gate.plain(words(said)).split(separator: " ").map(String.init).filter { !["please", "thanks", "freehand", "now"].contains($0) }.joined(separator: " ")
        return ["yes", "yeah", "yep", "yes yes", "sure", "ok", "okay", "go ahead", "yes go ahead", "do it", "yes do it", "go for it", "confirm", "confirmed", "please do"].contains(w)
    }

    /// said: everything the user said in this task, oldest first. quote: the user's words that the model says ask for the step.
    /// quoteOnly: the words are also the text of a prompt ("tell it to send the report"), so finding a word in them proves nothing.
    static func asked(_ said: [String], for why: String, quote: String?, quoteOnly: Bool) -> Bool {
        let all = found(why), quoted = quote.map(Gate.plain) ?? ""
        let script = why.lowercased().contains("do shell script")
        for phrase in said.reversed().map(words) { // the latest word on it counts: "don't send it yet", then "okay, send it"
            // A mark ends a clause, so "not that one, send the other" is not a no.
            let clauses = phrase.components(separatedBy: CharacterSet(charactersIn: ",.;:!?\n")).map(Gate.plain)
            let no = all.contains { k in clauses.contains { c in
                has(c.replacingOccurrences(of: "\\b(?:don't|do not|dont) forget\\b", with: "", options: .regularExpression),
                    "(?:(?:don't|do not|dont|never|without|no need to|before|until)(?: \\S+){0,2}|not|not to) (?:\(k.said))")
            } }
            if no { return false }
            let plain = Gate.plain(phrase)
            if script, !has(plain, "script|shell|command|terminal") { continue } // a script that can do anything needs more than a quote
            if !quoted.isEmpty, " \(plain) ".contains(" \(quoted) ") { return true }
            if !quoteOnly, !all.isEmpty, all.allSatisfy({ has(plain, $0.said) }) { return true }
        }
        return false
    }
}
