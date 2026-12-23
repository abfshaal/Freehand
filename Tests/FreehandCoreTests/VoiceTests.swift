import XCTest
@testable import FreehandCore

final class VoiceTests: XCTestCase {
    private let mine = VoicePrint(middle: [1, 0], limit: 0.45)

    func testAPrintNeedsOneSteadyVoice() {
        let steady: [[Float]] = [[1, 0.1], [1, 0], [0.9, 0.2], [1, -0.1], [1, 0.05]]
        let p = VoicePrint(stretches: steady)
        XCTAssertEqual(p?.limit, 0.5, "a steady voice gets the strictest limit")
        XCTAssertNil(VoicePrint(stretches: [[1, 0], [0, 1], [-1, 0], [0, -1], [1, 0]]), "several voices")
        XCTAssertNil(VoicePrint(stretches: [[1, 0], [1, 0]]), "too little speech")
        XCTAssertNil(VoicePrint(stretches: []))
    }
    func testShortWordsAreTrustedOnlyRightAfterTheOwnerSpoke() {
        var f = VoiceFilter(mine); let t = Date()
        XCTAssertEqual(f.judge(0.3, seconds: 0.6, now: t), .other)
        XCTAssertEqual(f.judge(0.7, seconds: 2, now: t), .mine)
        XCTAssertEqual(f.judge(0.3, seconds: 0.6, now: t.addingTimeInterval(5)), .mine)
        XCTAssertEqual(f.judge(0.3, seconds: 2, now: t.addingTimeInterval(5)), .other, "long enough to be sure")
        XCTAssertEqual(f.judge(0.1, seconds: 0.6, now: t.addingTimeInterval(5)), .other, "clearly someone else")
        XCTAssertEqual(f.judge(0.3, seconds: 0.6, now: t.addingTimeInterval(9)), .other)
        XCTAssertEqual(f.judge(0.4, seconds: 2, now: t), .unclear)
    }
    func testThePrintIsReadableOnlyByItsOwnerAndCanBeDeleted() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/voice.json")
        try mine.save(u)
        XCTAssertEqual(VoicePrint.load(u)?.middle, [1, 0])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int, 0o600)
        try VoicePrint.delete(u); XCTAssertNil(VoicePrint.load(u))
        try VoicePrint.delete(u) // twice is fine
    }

    /// The first sample stands for the speaker: 1 the owner, 0 someone else. Returns the cues and how often sound became text.
    private func hear(_ parts: [(who: Float, final: Bool, seconds: Double)], says text: String, doing: String? = nil) async -> (cues: [Cue], read: Int) {
        nonisolated(unsafe) var cues: [Cue] = [], read = 0
        let c = Conversation(transcribe: { _ in read += 1; return text }, classify: { _, _, _, partial in partial ? .wait : .act })
        c.status = { (doing, nil) }; c.pick = { s, _ in // 1 the owner, 0 someone else, sample by sample
            guard let a = s.firstIndex(of: 1), let b = s.lastIndex(of: 1) else { return Picked(.other) }
            return Picked(.mine, Array(s[a...b]), ended: s.count - b > 12_800 ? b + 1 : nil)
        }
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        for p in parts { c.feed([Float](repeating: p.who, count: Int(p.seconds * 16_000)), final: p.final); await c.finish(); try? await Task.sleep(for: .milliseconds(5)) }
        return (cues, read)
    }
    func testOtherPeoplesWordsAreNeverTurnedIntoText() async {
        let r = await hear([(0, false, 1.5), (0, false, 2.5), (0, true, 3)], says: "Open Safari")
        XCTAssertEqual(r.cues, [.stranger(unclear: false, over: false), .stranger(unclear: false, over: true)])
        XCTAssertEqual(r.read, 0)
    }
    func testTheOwnersWordsPass() async {
        let r = await hear([(1, true, 2)], says: "Open Safari")
        XCTAssertEqual(r.cues, [.request("Open Safari", whole: "Open Safari", first: true, more: false)])
    }
    func testAPhraseOnceRecognisedIsNotLostAtItsEnd() async {
        let r = await hear([(1, false, 1.5), (0, true, 3), (0, true, 3)], says: "Open Safari")
        XCTAssertEqual(r.cues, [.request("Open Safari", whole: "Open Safari", first: true, more: false), .stranger(unclear: false, over: true)])
    }
    func testAnyoneCanStopATask() async {
        let stop = await hear([(0, false, 1), (0, true, 1.4)], says: "Stop", doing: "clicking")
        XCTAssertEqual(stop.cues.first, .stop)
        let other = await hear([(0, true, 1.4)], says: "Open Safari", doing: "clicking")
        XCTAssertEqual(other.cues, [.stranger(unclear: false, over: true)])
        let long = await hear([(0, true, 6)], says: "Stop", doing: "clicking")
        XCTAssertEqual(long.read, 0, "only something short is read, to look for a stop")
    }
    func testTheOwnerIsHeardWhileSomeoneElseTalksOn() async {
        nonisolated(unsafe) var cues: [Cue] = [], read: [Int] = []
        let c = Conversation(transcribe: { read.append($0.count); return "Open Safari" }, classify: { _, _, _, partial in partial ? .wait : .act })
        c.pick = { s, _ in
            guard let a = s.firstIndex(of: 1), let b = s.lastIndex(of: 1) else { return Picked(.other) }
            return Picked(.mine, Array(s[a...b]), ended: s.count - b > 12_800 ? b + 1 : nil)
        }
        c.onCue = { if case .caption = $0 { return }; cues.append($0) }
        func sound(_ parts: (Float, Double)...) -> [Float] { parts.flatMap { [Float](repeating: $0.0, count: Int($0.1 * 16_000)) } }
        let request = Cue.request("Open Safari", whole: "Open Safari", first: true, more: false)
        c.feed(sound((0, 2), (1, 2), (0, 1)), final: false); await c.finish()
        XCTAssertEqual(cues, [request, .stranger(unclear: false, over: false)], "done before the other person is")
        XCTAssertEqual(read, [32_000], "only the owner's part becomes text")
        try? await Task.sleep(for: .milliseconds(5)); cues = []
        c.feed(sound((0, 2), (1, 2), (0, 4)), final: true); await c.finish()
        XCTAssertEqual(cues, [.stranger(unclear: false, over: true)], "the same words are not taken twice")
        cues = []
        c.feed(sound((1, 2)), final: true); await c.finish()
        XCTAssertEqual(cues, [request], "a new phrase starts afresh")
    }
}
