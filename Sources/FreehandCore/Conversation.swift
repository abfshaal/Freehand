import Foundation

public enum Cue: Equatable, Sendable {
    case caption(String)
    /// text is new; whole is the sentence so far. more: the user is still talking.
    case request(String, whole: String, first: Bool, more: Bool)
    /// More of what was already under way, after a pause or in one very long breath.
    case more(String, dictation: Bool)
    case chat(String), unfinished(String), ignored, stop
    /// The user said yes or no to the question on screen.
    case answer(Bool)
}

/// Follows speech while it is being spoken and hands over each request as soon as it is clear, without waiting for a pause.
/// Everything here runs on this Mac; only a request or question cue ever reaches the paid model.
public final class Conversation: @unchecked Sendable {
    public var onCue: ((Cue) async -> Void)?
    public var status: () async -> (doing: String?, said: String?) = { (nil, nil) }
    /// The question waiting for an OK on screen, if it was already there when this phrase began.
    public var question: () async -> String? = { nil }
    private let transcribe: ([Float]) async -> String, classify: (String, String?, String?, Bool) async -> Heard
    private let lock = NSLock()
    private var pending = 0, chain: Task<Void, Never>?
    // Touched only from the chain, one step at a time.
    private var carry = Utterance(), last: [String] = [], asked = 0, sent = 0, halted = false
    private var glued = false // the last piece was cut off mid-speech, so this one belongs to it
    private var dictating = false, openUntil = Date.distantPast, continuing: Bool? // continuing is decided when a phrase begins
    static let window = 20.0

    public init(transcribe: @escaping ([Float]) async -> String, classify: @escaping (String, String?, String?, Bool) async -> Heard) { self.transcribe = transcribe; self.classify = classify }

    /// Partial audio is dropped when the previous piece is still being worked on; a finished phrase never is.
    /// cut: the speaker has not paused; the next piece carries straight on.
    public func feed(_ samples: [Float], final: Bool, cut: Bool = false) {
        lock.withLock {
            if !final, pending > 0 { return }
            enqueue { await self.take(await self.transcribe(samples), final: final, cut: cut) }
        }
    }
    public func reset() { lock.withLock { enqueue { self.carry.clear(); self.next(); self.glued = false; self.dictating = false } } }
    /// A task just ended. People read what was typed before they go on, so the dictation window starts again here.
    public func worked() { lock.withLock { enqueue { self.openUntil = max(self.openUntil, Date().addingTimeInterval(Self.window)) } } }
    public func finish() async { await lock.withLock { chain }?.value }
    private func enqueue(_ work: @escaping () async -> Void) {
        pending += 1; let before = chain
        chain = Task { await before?.value; await work(); self.lock.withLock { self.pending -= 1 } }
    }
    private func next() { last = []; asked = 0; sent = 0; halted = false; continuing = nil }
    private func emit(_ c: Cue) async { await onCue?(c) }
    private func begun(_ text: String) { dictating = Gate.isDictation(text) }

    func take(_ heard: String, final: Bool, cut: Bool = false, now: Date = Date()) async {
        // The speech model ends every piece with a full stop, also one cut in mid-sentence.
        let text = cut ? heard.trimmingCharacters(in: CharacterSet(charactersIn: " .…")) : heard
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init), s = await status()
        let goesOn = continuing ?? (glued || (dictating && (s.doing != nil || now < openUntil)))
        if !words.isEmpty { continuing = goesOn }
        if final {
            let wasGlued = glued
            defer { next(); openUntil = now.addingTimeInterval(Self.window) }
            glued = false
            guard !words.isEmpty else { return }
            if !cut, !wasGlued, await question() != nil, let yes = Gate.reply(text) {
                carry.clear(); if yes { dictating = false }
                return await emit(.answer(yes))
            }
            if goesOn {
                switch Gate.rule(text, working: s.doing != nil, asked: false) {
                case .stop: dictating = false; return await emit(.stop)
                case .ignore: glued = cut && wasGlued; return
                default: break
                }
                glued = cut
                if !wasGlued, Gate.endsDictation(text) { dictating = false; return await emit(.request(text, whole: text, first: true, more: cut)) }
                return await emit(.more(text, dictation: dictating))
            }
            dictating = false // the window closed; only a new request can open it again
            if sent > 0 {
                let tail = Self.trim(words.dropFirst(sent))
                if Gate.rule(tail, working: true, asked: false) == .stop { return await emit(.stop) }
                // The rest of a sentence already under way: it may change the meaning, so it is always passed on.
                glued = cut; begun(text)
                if !Gate.isPadding(tail) { await emit(.request(tail, whole: text, first: false, more: cut)) }
                return
            }
            carry.add(text)
            let full = carry.text, label = await classify(full, s.doing, s.said, false)
            if label != .wait { carry.clear() }
            if [.act, .chat].contains(label) { glued = cut; begun(full) }
            switch label {
            case .act: await emit(.request(full, whole: full, first: true, more: cut))
            case .chat: await emit(.chat(full))
            case .wait: await emit(.unfinished(full))
            case .ignore: await emit(.ignored)
            case .stop: await emit(.stop)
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
        await emit(.request(full, whole: first ? full : whole, first: first, more: true))
    }

    static func trim(_ w: ArraySlice<String>) -> String {
        let joins: Set<String> = ["and", "then", "so", "also", "okay", "ok", "um", "uh", ""]
        var w = w
        while let f = w.first, joins.contains(Gate.plain(f)) { w.removeFirst() }
        while let l = w.last, joins.contains(Gate.plain(l)) { w.removeLast() }
        return w.joined(separator: " ")
    }
}
