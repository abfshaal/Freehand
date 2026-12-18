import AppKit
import FreehandCore

/// Reads and drives TUIOS, a terminal window manager, through its own command line. Takes about 10 ms per call, where finding a session on a screenshot takes seconds.
final class Tuios: Sendable {
    struct Pane: Sendable { var id: String, title: String, agent: String, state: String, command: String, focused: Bool }
    private let bin: String?
    init() {
        bin = ["\(NSHomeDirectory())/bin/tuios", "\(NSHomeDirectory())/.local/bin/tuios", "/opt/homebrew/bin/tuios", "/usr/local/bin/tuios"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult private func run(_ args: [String], as name: String? = nil) throws -> Data {
        guard let bin else { throw CodexError(message: "TUIOS is not installed") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: name ?? bin); p.arguments = args
        // Freehand acts for the person, not for a pane it may have been started from.
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("TUIOS_") && !$0.key.hasPrefix("HERDR_") }
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CodexError(message: "TUIOS: \(String(decoding: e.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))") }
        return d
    }
    private func json(_ args: [String]) -> Any? { (try? run(args)).flatMap { try? JSONSerialization.jsonObject(with: $0) } }
    private var socketFolder: String { "/tmp/tuios-\(getuid())" }

    func sessions() -> [TerminalSession] {
        guard bin != nil, FileManager.default.fileExists(atPath: socketFolder + "/tuios.sock") else { return [] } // never start its server
        return (json(["ls", "--json"]) as? [[String: Any]] ?? []).compactMap { s in
            guard let n = s["name"] as? String, s["saved"] as? Bool != true else { return nil }
            return TerminalSession(name: n, folder: s["dir"] as? String ?? "", shown: s["attached"] as? Bool == true)
        }
    }
    /// The pane a prompt belongs in: the one running an agent if there is just one, else the one with the focus.
    func pane(_ session: String) throws -> Pane {
        let all = ((json(["list-windows", "-s", session, "--json"]) as? [String: Any])?["windows"] as? [[String: Any]] ?? []).filter { $0["scratch"] as? Bool != true && $0["minimized"] as? Bool != true }.map {
            Pane(id: $0["window_id"] as? String ?? "", title: $0["title"] as? String ?? "", agent: $0["agent_harness"] as? String ?? "", state: $0["agent_state"] as? String ?? "none", command: $0["foreground_cmd"] as? String ?? "", focused: $0["focused"] as? Bool ?? false)
        }
        let agents = all.filter { $0.state != "none" && !$0.state.isEmpty }
        guard let p = agents.count == 1 ? agents[0] : all.first(where: \.focused) ?? all.first else { throw CodexError(message: "session \(session) has no pane") }
        return p
    }
    /// Brings a session onto the screen, in the window where TUIOS is already open.
    func show(_ session: String) throws {
        guard let list = ((try? JSONSerialization.jsonObject(with: run(["workspace", "list"], as: socketFolder + "/herdr/bin/herdr"))) as? [String: Any])?["result"] as? [String: Any],
              let id = (list["workspaces"] as? [[String: Any]])?.first(where: { $0["label"] as? String == session })?["workspace_id"] as? String else { throw CodexError(message: "no session called \(session)") }
        try run(["workspace", "focus", id], as: socketFolder + "/herdr/bin/herdr")
    }
    func focus(_ p: Pane, in session: String) throws { if !p.focused { try run(["focus-window", "-s", session, p.id]) } }
    func type(_ text: String, into p: Pane, in session: String) throws { try run(["send-text", "-s", session, "-w", p.id, "--", text]) }

    /// The app whose window shows TUIOS.
    func host() -> NSRunningApplication? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0], size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return nil }
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32); size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &list, &size, nil, 0) == 0 else { return nil }
        var parent: [pid_t: pid_t] = [:], clients: [pid_t] = []
        for p in list.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            parent[p.kp_proc.p_pid] = p.kp_eproc.e_ppid
            let name = withUnsafeBytes(of: p.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name == "tuios", p.kp_eproc.e_tdev != -1 { clients.append(p.kp_proc.p_pid) } // the client has a terminal, the server has none
        }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        for var pid in clients { for _ in 0..<8 { if let a = apps.first(where: { $0.processIdentifier == pid }) { return a }; guard let up = parent[pid], up > 1 else { break }; pid = up } }
        return nil
    }
}
