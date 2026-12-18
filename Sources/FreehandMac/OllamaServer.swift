import FreehandCore
import Foundation

/// Runs a private Ollama on its own port, so the user's own Ollama app is left alone.
public final class OllamaServer: @unchecked Sendable {
    private var proc: Process?
    public init() {}
    /// Homebrew, the official installer, or the Ollama app downloaded from ollama.com.
    public static func binary() -> String? {
        ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama", "/Applications/Ollama.app/Contents/Resources/ollama", "\(NSHomeDirectory())/Applications/Ollama.app/Contents/Resources/ollama"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    public func ensure(_ gate: Gate) async throws {
        if await gate.reachable() { return }
        guard let bin = Self.binary() else { throw CodexError(message: "Ollama is not installed") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: bin); p.arguments = ["serve"]
        p.environment = ProcessInfo.processInfo.environment.merging(["OLLAMA_HOST": "127.0.0.1:\(gate.url.port ?? 11435)", "OLLAMA_FLASH_ATTENTION": "1"]) { $1 }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); proc = p
        for _ in 0..<50 { if await gate.reachable() { return }; try await Task.sleep(for: .milliseconds(100)) }
        throw CodexError(message: "Ollama did not start")
    }
    public func terminate() { proc?.terminate(); proc = nil }
}
