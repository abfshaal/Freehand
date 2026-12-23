import Foundation

public enum Cue: Equatable, Sendable {
    case caption(String)
    /// text is new; whole is the sentence so far. more: the user is still talking.
    case request(String, whole: String, first: Bool, more: Bool)
    /// More of what was already under way, after a pause or in one very long breath.
    case more(String, dictation: Bool)
    case draft(String, continuing: Bool)
    /// The user wants the text they dictated, or the prompt being drafted, changed.
    case change(String, draft: Bool)
    case chat(String), unfinished(String), ignored, stop
    /// Something the user described without asking for anything. It is kept for the request that follows.
    case noted(String)
    /// The user said yes or no to the question on screen.
    case answer(Bool)
    /// Someone else is talking, or it cannot be told who. Their words go nowhere. over: they paused.
    case stranger(unclear: Bool, over: Bool)
    /// The user wants what is waiting to be done now.
    case goOn
}

/// Follows speech while it is being spoken and hands over each request as soon as it is clear, without waiting for a pause.
/// Everything here runs on this Mac; only a request or question cue ever reaches the paid model.
public final class Conversation: @unchecked Sendable {
    public var onCue: ((Cue) async -> Void)?
    public var status: () async -> (doing: String?, said: String?) = { (nil, nil) }
    /// The question waiting for an OK on screen, if it was already there when this phrase began.
    public var question: () async -> String? = { nil }
    /// Whether requests are waiting behind a question or a failure.
    public var waiting: () async -> Bool = { false }
    /// Whether someone is talking now.
    public var talking: () async -> Bool = { false }
    /// Words that were heard while a task ran and taken as not meant for Freehand.
    public var onDropped: ((String) async -> Void)?
    /// Finds the owner's part of what was heard, when Freehand listens to one person only.
    public var pick: (([Float], _ final: Bool) async -> Picked)?
    private let transcribe: ([Float]) async -> String, classify: (String, String?, String?, Bool) async -> Heard
    private let follow: (String, String, String) async -> Follow // the phrase, what is being dictated, the words before it
    private let asksMore: (String) async -> Bool // whether a sentence that says stop also asks for something else
    private let lock = NSLock()
    private var pending = 0, chain: Task<Void, Never>?
    // Touched only from the chain, one step at a time.
    private var carry = Utterance(), last: [String] = [], asked = 0, sent = 0, halted = false
    private var glued = false // the last piece was cut off mid-speech, so this one belongs to it
    private var mine: [Float] = [] // the owner's part of this phrase, as last found
    private var used = 0 // samples at the start of this phrase that were dealt with, while someone else talks on
    private var drafting = false // a prompt for another model is being composed
    private var dictating = false, openUntil = Date.distantPast, continuing: Bool? // continuing is decided when a phrase begins
    private var topic = "", lastText = "" // what is being dictated, and its latest words
    private var noted: [(text: String, at: Date)] = []
    static let window = 20.0, promptTopic = "a prompt for another AI model"

    public init(transcribe: @escaping ([Float]) async -> String, classify: @escaping (String, String?, String?, Bool) async -> Heard, follow: @escaping (String, String, String) async -> Follow = { _, _, _ in .more }, asksMore: @escaping (String) async -> Bool = { _ in false }) {
        self.transcribe = transcribe; self.classify = classify; self.follow = follow; self.asksMore = asksMore
    }

    /// Partial audio is dropped when the previous piece is still being worked on; a finished phrase never is.
    /// cut: the speaker has not paused; the next piece carries straight on.
    public func feed(_ samples: [Float], final: Bool, cut: Bool = false) {
        lock.withLock {
            if !final, pending > 0 { return }
            enqueue { await self.hear(samples, final: final, cut: cut) }
        }
    }
    /// How long to wait for the rest of a message that broke off.
    var patience = 3.0
    public func reset() { lock.withLock { enqueue { self.carry.clear(); self.next(); self.glued = false; self.mine = []; self.used = 0; self.dictating = false; self.drafting = false } } }
    /// A task just ended. People read what was typed before they go on, so the dictation window starts again here.
    public func worked() { lock.withLock { enqueue { self.openUntil = max(self.openUntil, Date().addingTimeInterval(Self.window)) } } }
    public func finish() async { await lock.withLock { chain }?.value }
    private func enqueue(_ work: @escaping () async -> Void) {
        pending += 1; let before = chain
        chain = Task { await before?.value; await work(); self.lock.withLock { self.pending -= 1 } }
    }
    private func hear(_ samples: [Float], final: Bool, cut: Bool) async {
        guard let pick else { return await take(await transcribe(samples), final: final, cut: cut) }
        let from = min(used, samples.count), s = from > 0 ? Array(samples[from...]) : samples
        if final { used = 0 }
        guard s.count >= 9_600 || (final && from == 0) else { if final { mine = []; next() }; return }
        let p = await pick(s, final)
        if p.whose == .mine {
            mine = p.sound
            // The owner is done, though someone else talks on: do not wait for them.
            let over = !final && p.ended != nil
            await take(await transcribe(p.sound), final: final || over, cut: cut && p.ended == nil)
            if final || over { mine = [] }
            if over, let e = p.ended { used = from + e; await emit(.stranger(unclear: false, over: false)) }
            return
        }
        if final, !mine.isEmpty { let m = mine; mine = []; return await take(await transcribe(m), final: true) } // it was the owner a moment ago, and part of it may be under way
        // Anyone may stop a task: refusing the owner's "stop" would be worse. Only something that short is turned into text.
        if !halted, s.count <= 40_000, await status().doing != nil, Gate.rule(await transcribe(s), working: true, asked: false) == .stop {
            halted = true; await emit(.stop)
        } else if final || (p.whose == .other && s.count >= 32_000) { // a wrong guess early in a phrase must not end the wait for the owner's words
            await emit(.stranger(unclear: p.whose == .unclear, over: final))
        }
        if final { next(); glued = false }
    }
    private func next() { last = []; asked = 0; sent = 0; halted = false; continuing = nil }
    private func emit(_ c: Cue) async { await onCue?(c) }
    /// The user announced a prompt for another model. All their words go on: which of them are the announcement is for the model that writes it to say.
    private func compose(_ words: String) async { drafting = true; dictating = false; lastText = words; await emit(.draft(words, continuing: false)) }
    /// What the user described just before without asking for anything. It goes along with the request that follows, which often speaks of "that".
    private func withNotes(_ s: String, _ now: Date) -> String {
        let recent = noted.filter { now.timeIntervalSince($0.at) < 120 }.map(\.text); noted = []
        return recent.isEmpty ? s : s + "\n(Just before this the user said, without asking for anything yet: \"\(recent.joined(separator: " "))\". \"That\", \"this\" or \"it\" in the request most likely means those words.)"
    }
    /// "Send the following message. We moved": the speech model ends a finished sentence with a mark, so without one more is coming, and half a message must not be sent.
    static func breaksOff(_ s: String) -> Bool { Gate.isDictation(s) && s.last.map { $0.isLetter || $0.isNumber || $0 == "," } ?? false }
    private func hold(_ text: String) {
        Task {
            try? await Task.sleep(for: .seconds(patience))
            // Still speaking, or it ended a moment ago and is not in words yet: the rest may be on its way.
            var quiet = 0
            while quiet < 10 {
                quiet = await talking() ? 0 : quiet + 1
                lock.withLock { enqueue { if self.carry.text == text { self.carry.touch() } } }
                try? await Task.sleep(for: .milliseconds(100))
            }
            lock.withLock { enqueue {
                guard self.carry.text == text else { return } // the rest came, or it was called off
                self.carry.clear(); await self.take(text, final: true, held: true); self.next()
            } }
        }
    }
    private func begun(_ text: String) { dictating = Gate.isDictation(text); topic = text; lastText = "" }

    func take(_ heard: String, final: Bool, cut: Bool = false, held: Bool = false, now: Date = Date()) async {
        // The speech model ends every piece with a full stop, also one cut in mid-sentence.
        let text = cut ? heard.trimmingCharacters(in: CharacterSet(charactersIn: " .…")) : heard
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init), s = await status()
        let goesOn = continuing ?? (glued || ((dictating || drafting) && (s.doing != nil || now < openUntil)))
        if !words.isEmpty { continuing = goesOn }
        if final {
            let wasGlued = glued
            defer { next(); openUntil = now.addingTimeInterval(Self.window) }
            glued = false
            guard !words.isEmpty else { return }
            if !cut, !wasGlued, await question() != nil, let yes = Gate.reply(text) {
                carry.clear(); drafting = false; if yes { dictating = false }
                return await emit(.answer(yes))
            }
            // Freehand asked something ("Ready. Should I send it?"), so a yes or no answers that and is never typed as more of the text.
            if !cut, !wasGlued, goesOn, s.doing == nil, s.said?.trimmingCharacters(in: .whitespaces).hasSuffix("?") == true, Intent.isYes(text) || Gate.reply(text) == false {
                carry.clear(); drafting = false; dictating = false
                return await emit(.request(text, whole: text, first: true, more: false))
            }
            if !goesOn { drafting = false }
            if goesOn {
                switch Gate.rule(text, working: s.doing != nil, asked: false) {
                case .stop: drafting = false; dictating = false; return await emit(.stop)
                case .ignore: glued = cut && wasGlued; return
                default: break
                }
                // Whether the words belong to the text is a judgement, so a model makes it. A piece cut off in mid-speech, or the first words of a prompt, need no asking.
                let kind: Follow = wasGlued ? .more : Gate.isSend(text) ? .command : await follow(text, drafting ? Self.promptTopic : topic, lastText)
                if kind != .command { glued = cut }
                switch kind {
                case .more:
                    lastText = text
                    if drafting { return await emit(.draft(text, continuing: true)) }
                    return await emit(.more(text, dictation: dictating))
                case .change: return await emit(.change(text, draft: drafting))
                case .ignore: if s.doing != nil { await onDropped?(text) }; return await emit(.ignored)
                case .done: drafting = false; dictating = false; return await emit(.ignored)
                case .command: drafting = false // the dictation is over; these words are judged like any others, below
                }
            }
            dictating = false // the window closed; only a new request can open it again
            if sent > 0 {
                let tail = Self.trim(words.dropFirst(sent))
                if Gate.rule(tail, working: true, asked: false) == .stop { return await emit(.stop) }
                // "… and start writing this prompt, ask it …", after the first half was already handed over
                if !Gate.isPadding(tail), await classify(tail, nil, nil, false) == .prompt { glued = cut; return await compose(tail) }
                // The rest of a sentence already under way: it may change the meaning, so it is always passed on.
                glued = cut; begun(text)
                if !Gate.isPadding(tail) { await emit(.request(tail, whole: text, first: false, more: cut)) }
                return
            }
            carry.add(text)
            let full = carry.text
            if s.doing == nil, Self.goesOn(text), await waiting() { carry.clear(); return await emit(.goOn) }
            if !cut, !held, Self.breaksOff(full), Gate.rule(full, working: true, asked: false) == nil { await emit(.unfinished(full)); return hold(full) }
            var label = await classify(full, s.doing, s.said, false)
            // While a task runs, a finished phrase that looks cut off is most often a correction ("no wait, make that medium"). The model that is working decides.
            if label == .wait, s.doing != nil { label = .act }
            // A description said while a task runs is most often about that task.
            if label == .note, s.doing != nil { label = .act }
            // "Stop" was heard at the start of this sentence and obeyed. What follows it is still for Freehand, whatever it looks like now that nothing is running.
            if halted, [.wait, .note, .ignore].contains(label) { label = .stop }
            if label != .wait { carry.clear() }
            if [.act, .chat].contains(label) { glued = cut; begun(full) }
            switch label {
            case .prompt: glued = cut; await compose(withNotes(full, now))
            case .act: await emit(.request(withNotes(full, now), whole: full, first: true, more: cut))
            case .chat: await emit(.chat(withNotes(full, now)))
            case .note: noted.append((full, now)); await emit(.noted(full))
            case .wait: await emit(.unfinished(full))
            case .ignore: if s.doing != nil { await onDropped?(full) }; await emit(.ignored)
            case .stop:
                await emit(.stop)
                // "Stop what you're doing and open the terminal": the stop comes first, then the rest is a request of its own.
                guard Gate.rule(full, working: true, asked: false) != .stop, await asksMore(full) else { break }
                glued = cut; begun(full)
                await emit(.request(full + "\n(What was running has been stopped already. Do what else this asks for.)", whole: full, first: true, more: cut))
            }
            return
        }
        guard !words.isEmpty else { return }
        await emit(.caption(text))
        if await question() != nil, Gate.reply(text) != nil { return } // first, so "cancel" answers the question instead of stopping everything; "no" may become "no, make it shorter": decided at the pause
        if s.doing != nil, !halted, sent == 0, Gate.rule(text, working: true, asked: false) == .stop { halted = true; return await emit(.stop) }
        if goesOn { return } // already known to be wanted; it goes as one piece at the pause
        // Only words that two passes in a row agree on: the newest word is often cut in half.
        var stable = 0
        while stable < min(words.count, last.count), Gate.plain(words[stable]) == Gate.plain(last[stable]) { stable += 1 }
        last = words
        guard stable > asked, stable > sent else { return }
        asked = stable
        let tail = Self.trim(words[sent..<stable]), whole = words[..<stable].joined(separator: " ")
        let full = sent == 0 ? carry.joined(with: tail) : tail
        guard tail.contains(" "), !Gate.needsMore(full) else { return }
        guard await classify(full, s.doing, s.said, true) == .act else { return }
        let first = sent == 0
        sent = stable; carry.clear()
        await emit(.request(first ? withNotes(full, now) : full, whole: first ? full : whole, first: first, more: true))
    }

    static func goesOn(_ s: String) -> Bool { ["go on", "continue", "carry on", "keep going", "next", "go on please", "please continue", "yes continue", "yes go on"].contains(Gate.plain(s)) }

    static func trim(_ w: ArraySlice<String>) -> String {
        let joins: Set<String> = ["and", "then", "so", "also", "okay", "ok", "um", "uh", ""]
        var w = w
        while let f = w.first, joins.contains(Gate.plain(f)) { w.removeFirst() }
        while let l = w.last, joins.contains(Gate.plain(l)) { w.removeLast() }
        return w.joined(separator: " ")
    }
}
