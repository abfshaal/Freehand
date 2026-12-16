import AVFoundation
import FluidAudio
import Foundation

/// Open microphone: finds speech with a local detector, hands over the phrase so far while it is spoken, and the whole of it at a pause.
public final class Listener: @unchecked Sendable {
    public var onSpeech: ((Bool) -> Void)?, onPhrase: (([Float], _ cut: Bool) -> Void)?, onPartial: (([Float]) -> Void)?, onLevel: ((Float) -> Void)?
    private var engine: AVAudioEngine?, vad: VadManager?, task: Task<Void, Never>?
    public init() {}

    public func load() async throws { if vad == nil { vad = try await VadManager(config: VadConfig(defaultThreshold: 0.7)) } }

    public func start() async throws {
        try await load(); stop()
        let e = AVAudioEngine(), node = e.inputNode
        // Apple's echo cancellation keeps music and videos playing on this Mac out of the microphone.
        do {
            try node.setVoiceProcessingEnabled(true)
            node.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        } catch { NSLog("Freehand: no echo cancellation: %@", "\(error)") }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NSError(domain: "Freehand", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone available"]) }
        let (stream, feed) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .bufferingNewest(400))
        let rate = format.sampleRate
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { b, _ in
            guard let ch = b.floatChannelData?[0] else { return } // channel 0 is the cleaned signal
            feed.yield(Array(UnsafeBufferPointer(start: ch, count: Int(b.frameLength))))
        }
        e.prepare(); try e.start(); engine = e
        task = Task.detached { [weak self] in await self?.run(stream, rate) ; feed.finish() }
    }
    /// Runs a recording through the same path as the microphone.
    public func replay(_ samples: [Float]) async throws {
        try await load()
        let (s, f) = AsyncStream.makeStream(of: [Float].self)
        for i in stride(from: 0, to: samples.count, by: 1600) { f.yield(Array(samples[i..<min(i + 1600, samples.count)])) }
        f.finish(); await run(s, 16000, paced: true)
    }
    public func stop() { task?.cancel(); task = nil; engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil }

    private static func power(_ s: [Float]) -> Float { (s.reduce(0) { $0 + $1 * $1 } / Float(max(1, s.count))).squareRoot() }

    private func run(_ stream: AsyncStream<[Float]>, _ rate: Double, paced: Bool = false) async {
        guard let vad else { return }
        let conv = AudioConverter(), n = VadManager.chunkSize
        var seg = VadSegmentationConfig.default; seg.minSpeechDuration = 0.2; seg.minSilenceDuration = 0.4
        var state = await vad.makeStreamState(), pending: [Float] = [], raw: [Float] = [], before: [Float] = [], phrase: [Float] = [], talking = false
        for await part in stream {
            if Task.isCancelled { break }
            if paced { try? await Task.sleep(for: .seconds(Double(part.count) / rate)) } // as if spoken live
            raw += part
            guard Double(raw.count) >= rate * 0.1 else { continue } // resample in 0.1 s pieces
            guard let s = try? conv.resample(raw, from: rate) else { raw = []; continue }
            raw = []; pending += s
            onLevel?(min(1, (s.reduce(0) { $0 + $1 * $1 } / Float(max(1, s.count))).squareRoot() * 12))
            while pending.count >= n {
                let chunk = Array(pending.prefix(n)); pending.removeFirst(n)
                guard let r = try? await vad.processStreamingChunk(chunk, state: state, config: seg, returnSeconds: true, timeResolution: 2) else { continue }
                state = r.state
                if talking { phrase += chunk }
                if r.event?.kind == .speechStart, !talking { talking = true; phrase = before + chunk; onSpeech?(true) }
                if talking, r.event?.kind == .speechEnd {
                    talking = false; onSpeech?(false); onPhrase?(phrase, false); phrase = []
                } else if talking, phrase.count > 20 * 16000 || (phrase.count > 12 * 16000 && Self.power(chunk) < 0.3 * Self.power(phrase)) {
                    // Someone talking without a pause: hand over this much, between words if possible, and keep listening.
                    onPhrase?(phrase, true); phrase = []
                }
                if talking, phrase.count >= 9600 { onPartial?(phrase) }
                before = chunk
            }
        }
    }
}
