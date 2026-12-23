import XCTest
@testable import FreehandCore

final class CodexClientTests: XCTestCase {
    /// A helper that Freehand closes itself must not leave its pipes being read for ever: that kept two processor cores busy.
    func testClosingCodexLeavesNothingRunning() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("codex")
        try "#!/bin/sh\nread line\necho '{\"id\":1,\"result\":{}}'\nexec cat >/dev/null\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let old = ProcessInfo.processInfo.environment["FREEHAND_CODEX"]
        setenv("FREEHAND_CODEX", fake.path, 1)
        defer { if let old { setenv("FREEHAND_CODEX", old, 1) } else { unsetenv("FREEHAND_CODEX") } }
        XCTAssertEqual(CodexClient.locate(), fake.path)
        let client = CodexClient()
        try await client.start(cwd: dir)
        client.terminate()
        try await Task.sleep(for: .milliseconds(500))
        let before = Self.processorSeconds()
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(Self.processorSeconds() - before, 0.3)
        withExtendedLifetime(client) {}
    }
    private static func processorSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
}
