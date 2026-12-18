import AppKit
import AVFoundation
import FreehandCore
import Foundation

/// Reads and asks for what Freehand needs from macOS and from the tools around it.
public enum SystemCheck {
    public enum Permission: String, CaseIterable, Sendable { case microphone, accessibility, screenRecording }

    public static func granted(_ p: Permission) -> Bool {
        switch p {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }
    /// Shows the system prompt where macOS has one, then the right page of System Settings.
    @MainActor public static func request(_ p: Permission) {
        switch p {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } } else { openSettings(p) }
        case .accessibility:
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary); openSettings(p)
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings(p) }
        }
    }
    @MainActor public static func openSettings(_ p: Permission) {
        let pane = ["microphone": "Privacy_Microphone", "accessibility": "Privacy_Accessibility", "screenRecording": "Privacy_ScreenCapture"][p.rawValue]!
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    /// Whether the Codex CLI is installed and signed in.
    public static func codexSignedIn() async -> Bool {
        guard let bin = CodexClient.locate() else { return false }
        return await run(bin, ["login", "status"]) == 0
    }
    /// Starts `codex login`, which opens the browser and returns once the user has signed in.
    public static func codexLogin() async -> Bool {
        guard let bin = CodexClient.locate() else { return false }
        return await run(bin, ["login"], timeout: 600) == 0
    }
    /// A quick answer from an OpenAI-compatible server: nil when it works, otherwise what went wrong.
    public static func testServer(_ base: URL) async -> String? {
        var r = URLRequest(url: base.appendingPathComponent("models"), timeoutInterval: 5); r.httpMethod = "GET"
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return "The server answered with status \((resp as? HTTPURLResponse)?.statusCode ?? 0)" }
            let ids = (((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            return ids.isEmpty ? "The server lists no models" : nil
        } catch { return error.localizedDescription }
    }

    public static func run(_ bin: String, _ args: [String], timeout: Double = 10) async -> Int32 {
        await withCheckedContinuation { c in
            let p = Process(); p.executableURL = URL(fileURLWithPath: bin); p.arguments = args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { c.resume(returning: -1); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }
}
