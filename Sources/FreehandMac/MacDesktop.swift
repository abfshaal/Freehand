import AppKit
import Carbon.HIToolbox
import FreehandCore

public final class MacDesktop: Desktop, @unchecked Sendable {
    public let screen = Screen()
    public var onHighlight: ((CGRect, String?) -> Void)?
    public var onSay: ((String) -> Void)?
    /// Moves Freehand's own pointer, drawn on screen: where (top-left origin), what it is doing, travel time, and whether it clicks on arrival.
    public var onPoint: ((CGPoint, String, Double, Bool) -> Void)?
    private var pointer: CGPoint?
    private let lock = NSLock()
    private var elements: [String: AXNode] = [:], woken = Set<pid_t>()
    public init() {}

    public func settle(brief: Bool) async {
        await (brief ? screen.settle(quiet: 0.09, limit: 0.5) : screen.settle())    }
    public func screenshot(region: CGRect?) async throws -> Data { try await screen.jpeg(region: region) }

    private var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    private func element(_ id: String?) -> AXNode? { id.flatMap { i in lock.withLock { elements[i] } } }
    private func frontWindow() -> AXNode? {
        guard let f = front else { return nil }
        let a = AXNode.app(f.processIdentifier)
        return a.node(kAXFocusedWindowAttribute) ?? a.node(kAXMainWindowAttribute) ?? a.nodes(kAXWindowsAttribute).first
    }

    public func situation() async -> String {
        wake()
        let m = screen.map, title = frontWindow()?.string(kAXTitleAttribute) ?? ""
        let c = CGEvent(source: nil)?.location ?? .zero, p = m.toImage(CGRect(origin: c, size: .zero)).origin
        return "Front app: \(front?.localizedName ?? "none"). Window: \(title.prefix(120)). Cursor at \(Int(p.x)),\(Int(p.y)). Screenshot is \(Int(m.image.width))x\(Int(m.image.height)). Local time: \(Date().formatted(date: .complete, time: .shortened))"
    }

    /// Chromium and Electron apps expose their controls only when asked.
    private func wake() {
        guard let f = front, lock.withLock({ woken.insert(f.processIdentifier).inserted }) else { return }
        let a = AXNode.app(f.processIdentifier)
        a.set("AXManualAccessibility", kCFBooleanTrue)
        if ["com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"].contains(f.bundleIdentifier) { a.set("AXEnhancedUserInterface", kCFBooleanTrue) }
    }

    // MARK: Safety context

    public func context(for a: Action) async -> SafetyContext {
        var c = SafetyContext(bundleID: front?.bundleIdentifier ?? "", appName: front?.localizedName ?? "")
        var target: AXNode?
        switch a.kind {
        case .click, .drag: target = AXNode.at(screen.map.toScreen(a.toX ?? a.x!, a.toY ?? a.y!))?.control
        case .press, .setValue: target = element(a.element)
        case .type, .key: target = front.flatMap { AXNode.app($0.processIdentifier).node(kAXFocusedUIElementAttribute) }
        default: break
        }
        if let t = target {
            if let app = NSRunningApplication(processIdentifier: t.pid) { c.bundleID = app.bundleIdentifier ?? ""; c.appName = app.localizedName ?? "" }
            c.targetLabel = t.label; c.targetRole = t.role; c.secureField = t.isSecure
        }
        // Terminals turn on secure input while asking for a password.
        if [.type, .key].contains(a.kind), IsSecureEventInputEnabled(), a.kind == .type { c.secureField = true }
        return c
    }

    // MARK: Controls

    public func readUI(query: String?) async -> String {
        wake()
        guard let f = front, let w = frontWindow() else { return "No window is open in front." }
        let m = screen.map, deadline = Date().addingTimeInterval(1.2), q = query?.lowercased() ?? ""
        var queue = [w], i = 0, lines: [String] = [], found: [String: AXNode] = [:], cut = false
        while i < queue.count {
            if Date() > deadline || i > 4000 || lines.count >= 150 { cut = true; break }
            let n = queue[i]; i += 1
            let role = n.role
            if AXNode.actionable.contains(role), let r = n.frame, r.width > 2, r.height > 2, r.intersects(m.display) {
                let label = n.label, value = n.isSecure ? "(hidden)" : ((n.get(kAXValueAttribute) as? NSObject).map { "\($0)" } ?? "")
                if q.isEmpty || (label + " " + value + " " + role).lowercased().contains(q) {
                    let id = "e\(lines.count + 1)", p = m.toImage(r); found[id] = n
                    let off = (n.get(kAXEnabledAttribute) as? Bool) == false ? " disabled" : ""
                    lines.append("\(id) \(role.dropFirst(2)) \"\(label.prefix(70))\"\(value.isEmpty ? "" : " = \(value.prefix(60))") at \(Int(p.midX)),\(Int(p.midY))\(off)")
                }
            }
            queue += n.nodes(kAXChildrenAttribute)
        }
        lock.withLock { elements = found }
        if lines.isEmpty { return "No matching controls in \(f.localizedName ?? "the app"). Use the screenshot instead." }
        return lines.joined(separator: "\n") + (cut ? "\n(list cut short; pass a query)" : "")
    }

    // MARK: Actions

    /// Show the pointer going there and wait for it to arrive. Short enough not to slow the work much.
    private func show(_ p: CGPoint, _ label: String, click: Bool = false, _ stop: StopFlag) throws {
        let from = pointer ?? CGEvent(source: nil)?.location ?? p, d = hypot(p.x - from.x, p.y - from.y)
        let time = d < 4 ? 0 : min(0.32, 0.14 + d / 6000)
        pointer = p; onPoint?(p, label, time, click)
        let end = Date().addingTimeInterval(time)
        while Date() < end { if stop.isSet { throw Stopped() }; usleep(8000) }
    }
    private func show(_ n: AXNode?, _ label: String, click: Bool = false, _ stop: StopFlag) throws {
        let f = n?.frame.flatMap { $0.width > 0 && $0.width < 1200 && $0.height < 400 ? CGPoint(x: $0.midX, y: $0.midY) : nil }
        guard let p = f ?? pointer ?? frontWindow()?.frame.map({ CGPoint(x: $0.midX, y: $0.midY) }) else { return }
        try show(p, label, click: click, stop)
    }

    public func perform(_ a: Action, stop: StopFlag) async throws -> String {
        let dismisses = a.kind == .click || (a.kind == .key && ["return", "escape", "space"].contains(KeyMap.parse(a.keys ?? "")?.name ?? ""))
        let menuWasOpen = dismisses && Screen.menuIsOpen()
        let result = try await run(a, stop: stop)
        if menuWasOpen { await Screen.waitForMenuToClose() }
        return result
    }

    private func run(_ a: Action, stop: StopFlag) async throws -> String {
        let m = screen.map
        func at() -> CGPoint { m.toScreen(a.x!, a.y!) }
        let focused = { [self] in front.flatMap { AXNode.app($0.processIdentifier).node(kAXFocusedUIElementAttribute) } }
        switch a.kind { // every action is visible, including those that need no mouse
        case .click: try show(at(), "", click: true, stop)
        case .move: try show(at(), "", stop)
        case .drag: try show(at(), "Dragging", stop)
        case .scroll: try show(at(), "Scrolling", stop)
        case .type: try show(focused(), "Typing", stop)
        case .key: try show(nil as AXNode?, a.keys!, stop)
        case .press: try show(element(a.element), "", click: true, stop)
        case .setValue: try show(element(a.element), "Typing", stop)
        case .openApp, .openURL, .openPath: try show(nil as AXNode?, "Opening \(a.text!.prefix(40))", stop)
        default: break
        }
        switch a.kind {
        case .click: try Input.click(at(), button: a.button, count: a.count ?? 1, flags: KeyMap.flags(a.modifiers), stop: stop)
        case .move: try Input.glide(to: at(), stop: stop)
        case .drag:
            let to = m.toScreen(a.toX!, a.toY!)
            onPoint?(to, "Dragging", 0.45, false); pointer = to
            try Input.drag(from: at(), to: to, flags: KeyMap.flags(a.modifiers), stop: stop)
        case .scroll: try Input.scroll(at: at(), dx: a.dx ?? 0, dy: a.dy ?? 0, stop: stop)
        case .type:
            let role = front.flatMap { AXNode.app($0.processIdentifier).node(kAXFocusedUIElementAttribute) }?.role ?? ""
            if ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider"].contains(role) {
                throw CodexError(message: "focus is on a \(role.dropFirst(2)), not a text field. Click the field first")
            }
            try Input.type(a.text!, stop: stop)
            if !["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) { return "sent, but no text field reported focus; check that it landed" }
        case .key: Input.key(KeyMap.parse(a.keys!)!)
        case .openApp: return try await openApp(a.text!, stop)
        case .openURL:
            let s = a.text!
            guard let u = URL(string: s.contains(":") ? s : "https://" + s), NSWorkspace.shared.open(u) else { throw CodexError(message: "could not open \(s)") }
            try await pause(0.5, stop)
        case .openPath:
            let p = (a.text! as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: p), NSWorkspace.shared.open(URL(fileURLWithPath: p)) else { throw CodexError(message: "no such file: \(p)") }
            try await pause(0.4, stop)
        case .menu: return try menu(a.path, stop)
        case .press:
            guard let e = element(a.element) else { throw CodexError(message: "unknown element; call read_ui again") }
            if !e.press() { // some controls only answer to a real click
                guard let r = e.frame else { throw CodexError(message: "that control is gone; call read_ui again") }
                try Input.click(CGPoint(x: r.midX, y: r.midY), button: nil, count: 1, flags: [], stop: stop)
            }
        case .setValue:
            guard let e = element(a.element) else { throw CodexError(message: "unknown element; call read_ui again") }
            e.set(kAXFocusedAttribute, kCFBooleanTrue)
            if !e.set(kAXValueAttribute, a.text! as CFString) || e.string(kAXValueAttribute) != a.text! {
                guard let r = e.frame else { throw CodexError(message: "that control is gone; call read_ui again") }
                try Input.click(CGPoint(x: r.midX, y: r.midY), button: nil, count: 1, flags: [], stop: stop)
                Input.key(KeyMap.parse("cmd+a")!); try Input.type(a.text!, stop: stop)
            }
        case .window: try window(a.op!)
        case .media:
            guard let code = ["playpause": 16, "next": 17, "previous": 18, "mute": 7][a.op!] else { throw CodexError(message: "unknown media op") }
            Input.media(Int32(code))
        case .setVolume: _ = try await osascript("set volume output volume \(Int(max(0, min(100, a.value!))))", stop)
        case .clipboardSet: NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a.text!, forType: .string)
        case .clipboardGet: return "clipboard: \((NSPasteboard.general.string(forType: .string) ?? "(no text)").prefix(8000))"
        case .applescript: return try await osascript(a.text!, stop)
        case .highlight:
            let w = a.width ?? 60, h = a.height ?? 60
            let x = a.width == nil ? a.x! - 30 : a.x!, y = a.height == nil ? a.y! - 30 : a.y!
            let p = m.toScreen(x, y), q = m.toScreen(x + w, y + h)
            onHighlight?(CGRect(x: p.x, y: p.y, width: q.x - p.x, height: q.y - p.y), a.text)
        case .say: onSay?(a.text!)
        case .wait: try await pause(min(5, max(0, a.value ?? 0.5)), stop)
        }
        return "ok"
    }

    private func pause(_ s: Double, _ stop: StopFlag) async throws {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if stop.isSet { throw Stopped() }; try await Task.sleep(for: .milliseconds(20)) }
    }

    static func findApp(_ name: String) -> URL? {
        let fm = FileManager.default, want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let r = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == want }) { return r.bundleURL }
        var all: [URL] = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
        for d in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for u in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: nil)) ?? [] {
                if u.pathExtension == "app" { all.append(u) }
                else if u.hasDirectoryPath { all += ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" } }
            }
        }
        func n(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        return all.first { n($0) == want } ?? all.first { n($0).hasPrefix(want) } ?? all.first { n($0).contains(want) }
    }
    private func openApp(_ name: String, _ stop: StopFlag) async throws -> String {
        guard let url = Self.findApp(name) else { throw CodexError(message: "no app called \(name)") }
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        let end = Date().addingTimeInterval(6) // the next action may type, so wait until it is really in front
        while Date() < end {
            if stop.isSet { throw Stopped() }
            if front?.processIdentifier == app.processIdentifier, frontWindow() != nil { wake(); return "\(app.localizedName ?? name) is in front" }
            try await Task.sleep(for: .milliseconds(30))
        }
        if front?.processIdentifier == app.processIdentifier { return "\(name) is in front but has no window" }
        throw CodexError(message: "\(name) did not come to the front")
    }

    private func menu(_ path: [String], _ stop: StopFlag) throws -> String {
        func clean(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
        guard let f = front, var level = AXNode.app(f.processIdentifier).node(kAXMenuBarAttribute) else { throw CodexError(message: "no menu bar") }
        for (i, name) in path.enumerated() {
            let items = level.nodes(kAXChildrenAttribute)
            guard let hit = items.first(where: { clean($0.string(kAXTitleAttribute)) == clean(name) }) else {
                throw CodexError(message: "no “\(name)”. Available: \(items.map { $0.string(kAXTitleAttribute) }.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))")
            }
            if i == 0 { try show(hit, path.joined(separator: " > "), click: true, stop) }
            if i == path.count - 1 {
                if (hit.get(kAXEnabledAttribute) as? Bool) == false { throw CodexError(message: "“\(name)” is disabled right now") }
                hit.press(); return "chose \(path.joined(separator: " > "))"
            }
            guard let sub = hit.nodes(kAXChildrenAttribute).first else { throw CodexError(message: "“\(name)” has no submenu") }
            level = sub
        }
        return "ok"
    }

    private func window(_ op: String) throws {
        guard let w = frontWindow(), let r = w.frame else { throw CodexError(message: "no front window") }
        guard let s = NSScreen.screens.first(where: { $0.frame.origin == .zero }) else { return }
        let v = s.visibleFrame, area = CGRect(x: v.minX, y: s.frame.height - v.maxY, width: v.width, height: v.height)
        switch op {
        case "left": w.move(to: CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height))
        case "right": w.move(to: CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height))
        case "maximize": w.move(to: area)
        case "center": w.move(to: CGRect(x: area.midX - r.width / 2, y: area.midY - r.height / 2, width: r.width, height: r.height))
        case "minimize": w.set(kAXMinimizedAttribute, kCFBooleanTrue)
        case "fullscreen": w.set("AXFullScreen", ((w.get("AXFullScreen") as? Bool) == true ? kCFBooleanFalse : kCFBooleanTrue)!)
        case "close": w.node(kAXCloseButtonAttribute)?.press()
        default: throw CodexError(message: "unknown window op \(op)")
        }
    }

    private func osascript(_ src: String, _ stop: StopFlag) async throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", src]
        p.standardOutput = out; p.standardError = out; try p.run()
        let reader = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        let end = Date().addingTimeInterval(20)
        while p.isRunning {
            if stop.isSet || Date() > end { p.terminate(); throw CodexError(message: stop.isSet ? "stopped" : "script timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let s = String(decoding: await reader.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if p.terminationStatus != 0 { throw CodexError(message: String(s.prefix(1000))) }
        return s.isEmpty ? "ok" : String(s.prefix(8000))
    }
}
