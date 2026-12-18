import FreehandCore
import Foundation

/// Downloads the official builds of the tools Freehand needs into its own folder, so nobody has to use Terminal or Homebrew.
/// Nothing is installed system-wide and no administrator password is asked for.
public enum Installer {
    public struct Tool: Sendable {
        public let name: String, url: URL, folder: String, binary: String
    }
    /// The engine that runs the small request detection model.
    public static let ollama = Tool(name: "Ollama", url: URL(string: "https://github.com/ollama/ollama/releases/latest/download/ollama-darwin.tgz")!, folder: "ollama", binary: "ollama")
    /// OpenAI's Codex, which signs in to ChatGPT and talks to GPT-6.1 Terra. The package includes the helpers its custom tools need.
    public static let codex = Tool(name: "Codex", url: URL(string: "https://github.com/openai/codex/releases/latest/download/codex-package-aarch64-apple-darwin.tar.gz")!, folder: "codex", binary: "bin/codex")

    public static func path(_ t: Tool) -> String { Paths.support.appendingPathComponent(t.folder).appendingPathComponent(t.binary).path }

    /// Downloads, unpacks next to the old copy, and only then replaces it, so a failed download never leaves a broken tool behind.
    public static func install(_ t: Tool, progress: @escaping @Sendable (Double) -> Void) async throws {
        let archive = try await download(t.url, progress: progress)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: archive) }
        try fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        let stage = Paths.support.appendingPathComponent(".\(t.folder)-new"), final = Paths.support.appendingPathComponent(t.folder)
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        guard await SystemCheck.run("/usr/bin/tar", ["-xzf", archive.path, "-C", stage.path], timeout: 600) == 0,
              fm.isExecutableFile(atPath: stage.appendingPathComponent(t.binary).path) else {
            try? fm.removeItem(at: stage); throw CodexError(message: "The \(t.name) download could not be unpacked. Try again.")
        }
        try? fm.removeItem(at: final)
        try fm.moveItem(at: stage, to: final)
    }

    static func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let state = DownloadState()
            let task = URLSession.shared.downloadTask(with: url) { tmp, response, error in
                state.stopWatching()
                if let error { c.resume(throwing: CodexError(message: "The download stopped: \(error.localizedDescription)")); return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let tmp, status == 200 else { c.resume(throwing: CodexError(message: "The download failed (the server answered \(status)). Try again later.")); return }
                let keep = FileManager.default.temporaryDirectory.appendingPathComponent("freehand-\(UUID().uuidString)")
                do { try FileManager.default.moveItem(at: tmp, to: keep); c.resume(returning: keep) } catch { c.resume(throwing: error) }
            }
            state.watch(task.progress) { f in progress(f) }
            task.resume()
        }
    }
}

/// Keeps the progress observation alive for the length of one download, and reports only whole percents.
private final class DownloadState: @unchecked Sendable {
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?, last = -1.0
    func watch(_ p: Progress, _ report: @escaping @Sendable (Double) -> Void) {
        let o = p.observe(\.fractionCompleted) { [weak self] p, _ in
            guard let self else { return }
            let f = p.fractionCompleted
            let send = self.lock.withLock { () -> Bool in if f - self.last >= 0.01 || f >= 1 { self.last = f; return true }; return false }
            if send { report(f) }
        }
        lock.withLock { observation = o }
    }
    func stopWatching() { lock.withLock { observation?.invalidate(); observation = nil } }
}
