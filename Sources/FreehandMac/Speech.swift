import AVFoundation
import FluidAudio
import Foundation

/// Local speech to text: Parakeet (open weights) on the Neural Engine. Audio never leaves the Mac.
public actor Transcriber {
    private var manager: AsrManager?, layers = 2
    public init() {}
    public static let version = AsrModelVersion.ultra
    /// Whether the speech model is already on this Mac, so the first conversation does not wait for a download.
    public static var isDownloaded: Bool { AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version) }

    public func load(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard manager == nil else { return }
        let models = try await AsrModels.downloadAndLoad(version: Self.version, progressHandler: { p in progress?(p.fractionCompleted) })
        let m = AsrManager(config: .default)
        try await m.loadModels(models)
        layers = await m.decoderLayerCount
        manager = m
    }
    public func transcribe(_ samples: [Float]) async throws -> String {
        try await load()
        guard samples.count >= 4800 else { return "" }
        // Parakeet wants at least a second of audio; pad short commands with silence.
        let padded = samples.count < 20000 ? samples + [Float](repeating: 0, count: 20000 - samples.count) : samples
        var state = TdtDecoderState.make(decoderLayers: layers)
        return try await manager!.transcribe(padded, decoderState: &state).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public func transcribe(file: URL) async throws -> String {
        try await transcribe(try AudioConverter().resampleAudioFile(file))
    }
}

public enum AudioFile { public static func samples(_ u: URL) throws -> [Float] { try AudioConverter().resampleAudioFile(u) } }
