import Foundation

/// Whose words these are, as far as can be told.
public enum Whose: Equatable, Sendable { case mine, unclear, other }

/// The owner's part of what the microphone heard.
public struct Picked: Sendable {
    public var whose: Whose, sound: [Float]
    /// Where the owner stopped, in samples from the start, when someone else talks on. nil while the owner may still be talking.
    public var ended: Int?
    public init(_ whose: Whose, _ sound: [Float] = [], ended: Int? = nil) { self.whose = whose; self.sound = sound; self.ended = ended }
}

/// What a voice sounds like, as numbers. No sound is kept, and it stays on this Mac.
public struct VoicePrint: Codable, Equatable, Sendable {
    /// The middle of all the samples, which is steadier than any one of them.
    public var middle: [Float]
    /// How alike speech must be to count as this voice. It comes from how much the voice differed from itself while it was recorded.
    public var limit: Float
    public var made: Date
    public init(middle: [Float], limit: Float, made: Date = Date()) { self.middle = middle; self.limit = limit; self.made = made }

    /// From several stretches of one recording. nil when they do not sound like one person: too noisy, or someone else spoke too.
    public init?(stretches s: [[Float]], made: Date = Date()) {
        guard s.count >= 4, let n = s.first?.count, n > 0, s.allSatisfy({ $0.count == n }) else { return nil }
        let own = s.indices.map { i in Self.likeness(Self.average(s.indices.filter { $0 != i }.map { s[$0] }), s[i]) }.sorted()
        guard own[own.count / 2] >= 0.5 else { return nil }
        self.init(middle: Self.average(s), limit: max(0.38, min(0.5, own[own.count / 5] - 0.2)), made: made)
    }

    /// 1 is the same voice, 0 is unrelated.
    public func likeness(_ e: [Float]) -> Float { Self.likeness(middle, e) }
    static func average(_ all: [[Float]]) -> [Float] {
        var sum = [Float](repeating: 0, count: all.first?.count ?? 0)
        for v in all { let l = max(length(v), 1e-6); for i in sum.indices { sum[i] += v[i] / l } }
        return sum
    }
    private static func length(_ v: [Float]) -> Float { v.reduce(0) { $0 + $1 * $1 }.squareRoot() }
    static func likeness(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        let l = length(a) * length(b)
        return l > 1e-6 ? zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } / l : 0
    }

    // MARK: On disk

    public static var file: URL { Paths.support.appendingPathComponent("voice.json") }
    public static func load(_ url: URL = file) -> VoicePrint? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(VoicePrint.self, from: $0) } }
    public func save(_ url: URL = file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    public static func delete(_ url: URL = file) throws { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } }
}

/// Decides whether speech is the owner's. A filter against other people in the room, not a lock: a recording of the owner passes.
public struct VoiceFilter: Sendable {
    /// Less sound than this says too little about a voice to act on before the speaker pauses.
    public static let enough = 1.0
    static let trust = 8.0
    public let print: VoicePrint
    private var heard = Date.distantPast
    public init(_ p: VoicePrint) { print = p }

    public mutating func judge(_ likeness: Float, seconds: Double, now: Date = Date()) -> Whose {
        if likeness >= print.limit { heard = now; return .mine }
        // "Yes" or "the second one" is too short to be sure about. Right after the owner spoke it only has to be possible.
        if seconds < 1.2, now.timeIntervalSince(heard) < Self.trust, likeness >= print.limit - 0.2 { return .mine }
        return likeness >= print.limit - 0.12 ? .unclear : .other
    }
}
