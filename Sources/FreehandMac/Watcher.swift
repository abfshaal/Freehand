import AppKit
import FreehandCore

/// Tells the memory what the user has in front, once it has stayed there a moment. Only the window's title and address are read, never what is in it.
public final class Watcher: @unchecked Sendable {
    private let desktop: MacDesktop, memory: Memory
    private var job: Task<Void, Never>?
    public init(desktop: MacDesktop, memory: Memory) { self.desktop = desktop; self.memory = memory }

    public func start() {
        job?.cancel()
        job = Task.detached(priority: .utility) { [desktop, memory] in
            var last = "", noted = false, turn = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2)); turn += 1
                guard memory.isOn, let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular else { continue }
                if Safety.terminals.contains(app.bundleIdentifier ?? ""), turn % 3 != 0 { continue } // naming a session starts a program
                let p = await desktop.place(), key = Memory.key(p)
                if key != last { last = key; noted = false } else if !noted { memory.saw(p); noted = true }
            }
        }
    }
    public func stop() { job?.cancel(); job = nil }
}
