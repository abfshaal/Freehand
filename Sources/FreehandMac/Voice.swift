import FluidAudio
import Foundation
import FreehandCore

/// Tells the owner's voice from others, on the Neural Engine of this Mac.
public actor VoiceGuard {
    private var manager: DiarizerManager?, filter: VoiceFilter?
    public init() {}
    /// nil listens to everyone.
    public func use(_ p: VoicePrint?) { filter = p.map { VoiceFilter($0) } }
    public func load(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard manager == nil else { return }
        let models = try await DiarizerModels.download(progressHandler: { p in progress?(p.fractionCompleted) })
        let m = DiarizerManager(); m.initialize(models: models); manager = m
    }
    /// 16 kHz sound as the numbers of a voice. The model takes ten seconds at most.
    public func embed(_ samples: [Float]) async throws -> [Float] {
        try await load()
        return try manager!.extractSpeakerEmbedding(from: Array(samples.prefix(160_000)))
    }
    /// Finds the owner in what was heard, also when others talk before, after or over them.
    public func pick(_ samples: [Float], final: Bool) async -> Picked {
        guard let owner = filter?.print else { return Picked(.mine, samples) }
        // A finished phrase ends with the pause that finished it, which says nothing about the voice.
        let s = final && samples.count > 12_800 ? Array(samples.dropLast(5_600)) : samples
        if !final, Double(s.count) / 16_000 < VoiceFilter.enough { return Picked(.unclear) }
        do {
            guard s.count >= 19_200 else { // too short to hold two people
                let w = judge(owner.likeness(try await embed(s)), s.count)
                return Picked(w, w == .mine ? samples : [])
            }
            var parts: [Range<Int>] = [], best = Whose.other
            for start in stride(from: 0, to: s.count, by: 160_000) where s.count - start >= 6_400 {
                let piece = Array(s[start..<min(s.count, start + 160_000)])
                let (w, found) = try await find(owner, piece)
                parts += found.map { $0.lowerBound + start..<$0.upperBound + start }
                if w == .mine || (w == .unclear && best == .other) { best = w }
            }
            guard best == .mine, let first = parts.first, let last = parts.last else { return Picked(best == .mine ? .unclear : best) }
            var sound = [Float](repeating: 0, count: last.upperBound - first.lowerBound) // others become silence
            for p in parts { for i in p { sound[i - first.lowerBound] = s[i] } }
            return Picked(.mine, sound, ended: s.count - last.upperBound > 12_800 ? last.upperBound : nil)
        } catch { return Picked(.unclear) }
    }
    private func judge(_ likeness: Float, _ samples: Int) -> Whose {
        guard var f = filter else { return .mine } // turned off meanwhile
        defer { filter = f }
        return f.judge(likeness, seconds: Double(samples) / 16_000)
    }
    /// At most ten seconds. One model marks who talks when, the other says which of them is the owner.
    private func find(_ owner: VoicePrint, _ s: [Float]) async throws -> (Whose, [Range<Int>]) {
        try await load()
        guard let m = manager, let model = m.segmentationModel else { return (.unclear, []) }
        let padded = s + [Float](repeating: 0, count: 160_000 - s.count)
        guard let frames = try m.segmentationProcessor.getSegments(audioChunk: padded[...], segmentationModel: model).segments.first, let voices = frames.first?.count else { return (.unclear, []) }
        let hop = 160_000 / Double(frames.count)
        func at(_ f: Int) -> Int { max(0, min(s.count, Int(Double(f) * hop))) }
        var whose = Whose.other, on = [Bool](repeating: false, count: frames.count)
        for v in 0..<voices {
            let all = frames.map { $0[v] > 0 }, alone = frames.map { $0[v] > 0 && $0.reduce(0, +) < 2 } // where nobody talks over them says most
            var cut: [Float] = []
            for (f, yes) in (alone.filter { $0 }.count >= 30 ? alone : all).enumerated() where yes { cut += s[at(f)..<at(f + 1)] }
            guard cut.count > 6_400 else { continue }
            let w = judge(owner.likeness(try await embed(cut)) + 0.05, cut.count) // cut-out speech is a little less like its owner
            if w == .mine { whose = .mine; for f in on.indices where all[f] { on[f] = true } } else if w == .unclear, whose == .other { whose = .unclear }
        }
        guard whose == .mine else { return (whose, []) }
        // With a little around each stretch, so that no word loses its edges.
        var ranges: [Range<Int>] = []
        for f in on.indices where on[f] {
            let r = at(f - 9)..<at(f + 10)
            if let l = ranges.last, r.lowerBound <= l.upperBound { ranges[ranges.count - 1] = l.lowerBound..<max(l.upperBound, r.upperBound) } else if !r.isEmpty { ranges.append(r) }
        }
        var kept: [Range<Int>] = []
        for r in ranges { kept += try await split(owner, s, r) }
        return (kept.isEmpty ? .unclear : .mine, kept)
    }
    /// Two people who take turns quickly are often marked as one. So at each short dip: is the voice before it another than the one after?
    private func split(_ owner: VoicePrint, _ s: [Float], _ r: Range<Int>) async throws -> [Range<Int>] {
        let step = 320, n = r.count / step
        guard n > 60 else { return [r] }
        let loud = (0..<n).map { i in s[r.lowerBound + i * step..<r.lowerBound + (i + 1) * step].reduce(Float(0)) { $0 + $1 * $1 } / Float(step) }.map { $0.squareRoot() }
        let low = loud.sorted()[n / 2] * 0.2
        var dips: [(at: Int, long: Int)] = [], from: Int?
        for i in 0..<n {
            if loud[i] < low { from = from ?? i } else if let f = from { if i - f >= 3, f > 25, i < n - 25 { dips.append((r.lowerBound + (f + i) / 2 * step, i - f)) }; from = nil }
        }
        var cuts = [r.lowerBound]
        for d in dips.sorted(by: { $0.long > $1.long }).prefix(6).sorted(by: { $0.at < $1.at }) {
            let before = owner.likeness(try await embed(Array(s[max(cuts.last!, d.at - 24_000)..<d.at]))), after = owner.likeness(try await embed(Array(s[d.at..<min(r.upperBound, d.at + 24_000)])))
            if abs(before - after) > 0.25, min(before, after) < 0.4 { cuts.append(d.at) }
        }
        guard cuts.count > 1 else { return [r] }
        var out: [Range<Int>] = []
        for (a, b) in zip(cuts, cuts.dropFirst() + [r.upperBound]) where owner.likeness(try await embed(Array(s[a..<b]))) >= 0.4 { out.append(a..<b) }
        return out
    }
    /// A voice from one recording of a person reading aloud.
    public func learn(_ samples: [Float]) async throws -> VoicePrint? {
        var parts: [[Float]] = []
        for i in stride(from: 0, through: samples.count - 32_000, by: 32_000) { parts.append(try await embed(Array(samples[i..<i + 32_000]))) }
        return VoicePrint(stretches: parts)
    }
}
