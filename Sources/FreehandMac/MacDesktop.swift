import AppKit
import Carbon.HIToolbox
import FreehandCore

/// AX identity, not titles or field contents. Two windows can have the same title.
struct DesktopFocus {
    let pid: pid_t?, window: AXNode?, field: AXNode?

    func change(to current: DesktopFocus, for kind: Action.Kind) -> String? {
        func same(_ a: AXNode?, _ b: AXNode?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return CFEqual(a.ref, b.ref)
        }
        if pid != current.pid { return "the front application changed" }
        if !same(window, current.window) { return "the focused window changed" }
        if [.key, .type].contains(kind), !same(field, current.field) { return "keyboard focus changed" }
        return nil
    }
    /// The focus to expect once the screen is quiet after an action aimed at one app.
    func settled(into now: DesktopFocus, aimedAt aimed: pid_t?) -> DesktopFocus { now.pid == aimed ? now : self }
}

public final class MacDesktop: Desktop, @unchecked Sendable {
    public let screen = Screen()
    private let tuios = Tuios()
    public var onHighlight: ((CGRect, String?) -> Void)?
    public var onSay: ((String) -> Void)?
    /// Moves Freehand's own pointer, drawn on screen: where (top-left origin), what it is doing, travel time, and whether it clicks on arrival.
    public var onPoint: ((CGPoint, String, Double, Bool) -> Void)?
    /// Large text for actions the pointer cannot show: the keys or the action, and what a shortcut does.
    public var onBadge: ((String, String) -> Void)?
    private var pointer: CGPoint?
    private var shortcuts: [pid_t: [String: String]] = [:], badges = 0
    private let lock = NSLock()
    private var elements: [String: AXNode] = [:], numbers: [CFHashCode: [String]] = [:], counter = 0, woken = Set<pid_t>()
    public init() {}

    public func settle(brief: Bool) async {
        await (brief ? screen.settle(quiet: 0.09, limit: 0.5) : screen.settle())
        // An app moves focus a moment after the click, so what was read straight after it may be the old field or window.
        // Take the new focus only inside the app the action was aimed at; anything else that came to the front is still a change.
        guard lock.withLock({ expectedPid != nil }) else { return }
        let now = focus()
        lock.withLock {
            if let aimed = expectedPid, let seen = observedFocus { observedFocus = seen.settled(into: now, aimedAt: aimed) }
            expectedPid = nil
        }
    }
    public func preview() async throws -> Data { try await screen.jpeg(region: nil, preview: true) }
    private var observedFocus: DesktopFocus?
    private var expectedPid: pid_t?? // set by an action that may move focus: the app it was aimed at
    private func focus() -> DesktopFocus {
        let pid = front?.processIdentifier, app = pid.map(AXNode.app)
        return DesktopFocus(pid: pid, window: app?.node(kAXFocusedWindowAttribute), field: app?.node(kAXFocusedUIElementAttribute))
    }
    public func screenshot(region: CGRect?) async throws -> Data {
        let before = region == nil ? focus() : nil
        let data = try await screen.jpeg(region: region)
        if let before { lock.withLock { observedFocus = before } }
        return data
    }
    public func bareView() async -> VisualSnapshot? { await screen.bare() }
    /// ctrl+e is the end of the whole text in a terminal or an agent chat, also when it wraps; the End key stops at the end of the row on screen.
    public func cursorToEnd() async { Input.key(KeyMap.parse(Safety.terminals.contains(front?.bundleIdentifier ?? "") ? "ctrl+e" : "cmd+down")!) }
    public func changeSinceScreenshot(for a: Action) async -> String? {
        if let seen = lock.withLock({ observedFocus }), let reason = seen.change(to: focus(), for: a.kind) { return reason }
        return screen.change(for: a, map: screen.map)
    }

    private var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    private func element(_ id: String?) -> AXNode? { id.flatMap { i in lock.withLock { elements[i] } } }
    private func frontWindow() -> AXNode? {
        guard let f = front else { return nil }
        let a = AXNode.app(f.processIdentifier)
        return a.node(kAXFocusedWindowAttribute) ?? a.node(kAXMainWindowAttribute) ?? a.nodes(kAXWindowsAttribute).first
    }

    public func situation() async -> String {
        wake()
        let names = tuios.sessions(), list = names.isEmpty ? "" : " Terminal sessions: \(names.map(\.name).joined(separator: ", ")). On screen: \(names.first(where: \.shown)?.name ?? "none")."
        let m = screen.map, title = frontWindow()?.string(kAXTitleAttribute) ?? ""
        let c = CGEvent(source: nil)?.location ?? .zero, p = m.toImage(CGRect(origin: c, size: .zero)).origin
        return "Front app: \(front?.localizedName ?? "none"). Window: \(title.prefix(120)). Cursor at \(Int(p.x)),\(Int(p.y)). Screenshot is \(Int(m.image.width))x\(Int(m.image.height)). Local time: \(Date().formatted(date: .complete, time: .shortened)).\(list)\(Self.browser)"
    }

    public func place() async -> Place {
        guard let f = front else { return Place() }
        let w = frontWindow(); var p = Place(app: f.localizedName ?? "", window: w?.string(kAXTitleAttribute) ?? "", bundleID: f.bundleIdentifier ?? "", address: w?.string(kAXDocumentAttribute) ?? "")
        if Safety.terminals.contains(p.bundleID) { // a terminal's address is only the folder it is in; what the user goes back to is the session
            let shown = tuios.sessions().first(where: \.shown)?.name
            p.address = shown.flatMap { tuios.host()?.processIdentifier == f.processIdentifier ? Memory.sessionMark + $0 : nil } ?? ""
        }
        return p
    }
    /// What the user had open. Set by the app; an id from it is what a reopen action carries.
    public var memory: Memory?

    /// The browser that opens links. Without it a model asked for a tab from another app guesses one.
    static var browser: String {
        guard let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return "" }
        return " Browser: \(u.deletingPathExtension().lastPathComponent)."
    }
    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.firefox"]
    public func scene() async -> Scene? {
        var s = Scene(); guard let f = front else { return nil }
        s.app = f.localizedName ?? ""; s.bundleID = f.bundleIdentifier ?? ""; s.browser = Self.browsers.contains(s.bundleID)
        s.sessions = tuios.sessions(); s.apps = Self.appNames.names
        if !s.sessions.isEmpty { s.terminal = tuios.host()?.processIdentifier == f.processIdentifier }
        if let r = frontWindow()?.frame?.intersection(CGDisplayBounds(CGMainDisplayID())), !r.isEmpty { let p = screen.map.toImage(r); s.centre = CGPoint(x: p.midX, y: p.midY) }
        return s
    }
    private final class AppNames: @unchecked Sendable {
        private let lock = NSLock(); private var all: Set<String> = [], read = Date.distantPast
        var names: Set<String> { lock.withLock { if Date().timeIntervalSince(read) > 300 { all = Set(MacDesktop.installed().map { $0.deletingPathExtension().lastPathComponent.lowercased() }); read = Date() }; return all } }
    }
    private static let appNames = AppNames()

    /// Straight to a named terminal session, without looking for it on screen.
    private func session(_ name: String, _ text: String?, _ stop: StopFlag) async throws -> String {
        let all = tuios.sessions()
        guard let s = all.first(where: { $0.name == name }) ?? Quick.find(name.split(separator: " ").map { $0.lowercased() }, in: all)?.session else {
            throw CodexError(message: "no session called \(name). There are: \(all.map(\.name).joined(separator: ", "))")
        }
        guard let host = tuios.host() else { throw CodexError(message: "TUIOS is not open in a window") }
        if !s.shown { try tuios.show(s.name) }
        let pane = try tuios.pane(s.name); try tuios.focus(pane, in: s.name)
        if front?.processIdentifier != host.processIdentifier {
            host.activate()
            let end = Date().addingTimeInterval(1.5)
            while front?.processIdentifier != host.processIdentifier { if Date() > end { throw CodexError(message: "\(host.localizedName ?? "the terminal") did not come to the front") }; try await pause(0.01, stop) }
        }
        let who = pane.agent.isEmpty ? "" : " (\(pane.agent), \(pane.state.replacingOccurrences(of: "_", with: " ")))"
        guard let text else { return "\(s.name) is on screen\(who)" }
        // What is typed now would answer the question that the agent is asking.
        if pane.state == "needs_input" { throw CodexError(message: "\(s.name) is waiting for your answer to a question, so nothing was typed") }
        if stop.isSet { throw Stopped() }
        try tuios.type(text, into: pane, in: s.name)
        return "typed in \(s.name)\(who), not sent"
    }

    /// Chromium and Electron apps expose their controls only when asked.
    private func wake() {
        guard let f = front, lock.withLock({ woken.insert(f.processIdentifier).inserted }) else { return }
        let a = AXNode.app(f.processIdentifier)
        a.set("AXManualAccessibility", kCFBooleanTrue)
        if ["com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"].contains(f.bundleIdentifier) { a.set("AXEnhancedUserInterface", kCFBooleanTrue) }
        let pid = f.processIdentifier
        Task.detached { [self] in let s = Self.readShortcuts(pid); lock.withLock { shortcuts[pid] = s } } // ready before the first shortcut is pressed
    }

    /// The app's own names for its shortcuts, from its menus.
    private static func readShortcuts(_ pid: pid_t) -> [String: String] {
        var out: [String: String] = [:]
        let end = Date().addingTimeInterval(4)
        for top in AXNode.app(pid).node(kAXMenuBarAttribute)?.nodes(kAXChildrenAttribute).dropFirst() ?? [] {
            for item in top.nodes(kAXChildrenAttribute).first?.nodes(kAXChildrenAttribute).prefix(60) ?? [] {
                if Date() > end { return out }
                let key = item.string(kAXMenuItemCmdCharAttribute).lowercased()
                guard !key.isEmpty, let m = (item.get(kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue, out["\(m)\(key)"] == nil else { continue }
                let t = item.string(kAXTitleAttribute).replacingOccurrences(of: "…", with: "")
                out["\(m)\(key)"] = ["Undo", "Redo"].first { t.hasPrefix($0) } ?? t // "Undo Typing" would go stale
            }
        }
        return out
    }
    /// What a shortcut does in the front app. nil while its menus are still being read.
    private func shortcutName(_ k: KeyChord) -> String? {
        guard !k.flags.intersection([.maskCommand, .maskControl]).isEmpty, let pid = front?.processIdentifier else { return "" }
        return shortcutName(k, pid)
    }
    private func shortcutName(_ k: KeyChord, _ pid: pid_t) -> String? {
        let m = (k.flags.contains(.maskShift) ? 1 : 0) | (k.flags.contains(.maskAlternate) ? 2 : 0) | (k.flags.contains(.maskControl) ? 4 : 0) | (k.flags.contains(.maskCommand) ? 0 : 8)
        return lock.withLock { shortcuts[pid].map { $0["\(m)\(k.name)"] ?? "" } }
    }
    private func badge(_ title: String, _ detail: String) {
        lock.withLock { badges += 1 }; onBadge?(title, detail)
    }
    private func badge(_ k: KeyChord) {
        let name = shortcutName(k), pid = front?.processIdentifier ?? 0
        badge(k.symbols, name ?? "")
        guard name == nil else { return }
        let mine = lock.withLock { badges }
        Task.detached { [self] in // the keys show at once; the name follows
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(50))
                guard lock.withLock({ badges }) == mine else { return }
                if let s = shortcutName(k, pid) { if !s.isEmpty { onBadge?(k.symbols, s) }; return }
            }
        }
    }

    // MARK: Safety context

    public func context(for a: Action) async -> SafetyContext {
        var c = SafetyContext(bundleID: front?.bundleIdentifier ?? "", appName: front?.localizedName ?? "")
        var target: AXNode?
        switch a.kind {
        case .click, .drag: target = AXNode.at(screen.map.toScreen(a.toX ?? a.x!, a.toY ?? a.y!))?.control
        case .press, .setValue: target = element(a.element)
        case .type, .key, .clear: target = front.flatMap { AXNode.app($0.processIdentifier).node(kAXFocusedUIElementAttribute) }
        case .session: if let h = tuios.host() { c.bundleID = h.bundleIdentifier ?? ""; c.appName = h.localizedName ?? "" }
        case .reopen: if let v = memory?.find(a.element ?? "") { c.bundleID = v.bundleID; c.appName = v.app; c.targetLabel = v.address.hasPrefix("file:") ? (URL(string: v.address)?.lastPathComponent ?? v.title) : v.title }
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

    /// A control keeps its number between readings, so a number from an earlier list still means the same control.
    private func number(_ n: AXNode) -> String {
        lock.withLock {
            let h = CFHash(n.ref)
            if let k = numbers[h]?.first(where: { elements[$0].map { CFEqual($0.ref, n.ref) } ?? false }) { return k }
            if elements.count > 1500 { elements = [:]; numbers = [:] }
            counter += 1; let k = "e\(counter)"; numbers[h, default: []].append(k); elements[k] = n; return k
        }
    }
    /// The words in the front window, as the app itself reports them: exact, where a model reading pixels is not.
    func screenText() -> String {
        guard let w = frontWindow() else { return "" }
        let deadline = Date().addingTimeInterval(0.4)
        var queue = [w], i = 0, text = ""
        if let f = front.flatMap({ AXNode.app($0.processIdentifier).node(kAXFocusedUIElementAttribute) }) { queue.insert(f, at: 0) }
        while i < queue.count, Date() < deadline, i < 3000, text.utf8.count < 200_000 {
            let n = queue[i]; i += 1
            if !n.isSecure { let v = n.string(kAXValueAttribute); if !v.isEmpty { text += v + "\n" } }
            queue += n.nodes(kAXChildrenAttribute)
        }
        return text
    }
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
                let id = number(n), label = n.label, value = n.isSecure ? "(hidden)" : ((n.get(kAXValueAttribute) as? NSObject).map { "\($0)" } ?? "")
                if q.isEmpty || (label + " " + value + " " + role).lowercased().contains(q) {
                    let p = m.toImage(r); found[id] = n
                    let off = (n.get(kAXEnabledAttribute) as? Bool) == false ? " disabled" : ""
                    lines.append("\(id) \(role.dropFirst(2)) \"\(label.prefix(70))\"\(value.isEmpty ? "" : " = \(value.prefix(60))") at \(Int(p.midX)),\(Int(p.midY))\(off)")
                }
            }
            queue += n.nodes(kAXChildrenAttribute)
        }
        lock.withLock { elements.merge(found) { _, n in n } }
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

    /// The browser that opens links, when it is in front.
    private var browserInFront: Bool { front?.bundleURL == NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) }
    private func showAddress(_ label: String, _ stop: StopFlag) throws {
        guard let w = frontWindow(), let r = w.frame else { return }
        var queue = [w], i = 0, hit: AXNode?
        let end = Date().addingTimeInterval(0.3)
        while i < queue.count, hit == nil, Date() < end {
            let n = queue[i], role = n.role; i += 1
            if role == "AXWebArea" { continue } // the page itself
            if ["AXTextField", "AXComboBox"].contains(role), let f = n.frame, f.width > 150, f.minY < r.minY + 160 { hit = n }
            queue += n.nodes(kAXChildrenAttribute)
        }
        let p = hit?.frame.map { CGPoint(x: $0.minX + min(120, $0.width / 2), y: $0.midY) } ?? CGPoint(x: r.midX, y: r.minY + 20)
        try show(p, label, stop)
    }

    public func perform(_ a: Action, stop: StopFlag) async throws -> String {
        let dismisses = a.kind == .click || (a.kind == .key && ["return", "escape", "space"].contains(KeyMap.parse(a.keys ?? "")?.name ?? ""))
        let menuWasOpen = dismisses && Screen.menuIsOpen()
        let under: pid_t? = [.click, .drag].contains(a.kind) ? AXNode.at(screen.map.toScreen(a.toX ?? a.x!, a.toY ?? a.y!))?.pid : nil
        let result = try await run(a, stop: stop)
        if a.canChangeFocus {
            let current = focus()
            lock.withLock { observedFocus = current; expectedPid = .some(under ?? current.pid) }
        }
        if menuWasOpen { await Screen.waitForMenuToClose() }
        return result
    }

    public func previewAction(_ a: Action, stop: StopFlag) async throws {
        func at() -> CGPoint { screen.map.toScreen(a.x!, a.y!) }
        let focused = { [self] in front.flatMap { AXNode.app($0.processIdentifier).node(kAXFocusedUIElementAttribute) } }
        switch a.kind { // every action is visible, including those that need no mouse
        case .click: try show(at(), "", click: true, stop)
        case .move: try show(at(), "", stop)
        case .drag: try show(at(), "Dragging", stop)
        case .scroll: try show(at(), "Scrolling", stop)
        case .type: try show(focused(), "Typing", stop)
        case .key:
            wake()
            badge(KeyMap.parse(a.keys!)!)
        case .press: try show(element(a.element), "", click: true, stop)
        case .setValue: try show(element(a.element), "Typing", stop)
        case .reopen: if let v = memory?.find(a.element ?? "") { badge("Back to \(v.session ?? v.title)", v.app) }
        default: if let b = a.badge { badge(b, "") }
        }
    }

    private func run(_ a: Action, stop: StopFlag) async throws -> String {
        let m = screen.map
        func at() -> CGPoint { m.toScreen(a.x!, a.y!) }
        if stop.isSet { throw Stopped() }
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
        case .key:
            let k = KeyMap.parse(a.keys!)!
            if k == KeyMap.parse("cmd+v")!, Safety.terminals.contains(front?.bundleIdentifier ?? ""), Self.onlyPicture(.general) { // coding agents take a picture with ctrl+v; cmd+v does nothing there
                Input.key(KeyMap.parse("ctrl+v")!); return "the clipboard holds a picture, so ctrl+v was pressed, which is how a terminal takes one"
            }
            Input.key(k)
        case .screenshot: return try await copyPicture(a, stop)
        case .clear: // a terminal has no select-all for its input line; ctrl+c empties it
            if Safety.terminals.contains(front?.bundleIdentifier ?? "") { Input.key(KeyMap.parse("ctrl+c")!) } else {
                Input.key(KeyMap.parse("cmd+a")!); try await pause(0.05, stop); Input.key(KeyMap.parse("delete")!)
            }
        case .openApp: return try await openApp(a.text!, stop)
        case .openURL:
            let s = a.text!
            guard let u = URL(string: s.contains(":") ? s : "https://" + s) else { throw CodexError(message: "could not open \(s)") }
            let web = ["http", "https"].contains(u.scheme?.lowercased() ?? ""), ready = browserInFront
            if web, ready { try showAddress("Opening \(a.site)", stop) } else { badge("Opening \(a.site)", "") }
            guard NSWorkspace.shared.open(u) else { throw CodexError(message: "could not open \(s)") }
            if web, !ready {
                let end = Date().addingTimeInterval(1.5)
                while Date() < end, !browserInFront { try await pause(0.03, stop) }
                if browserInFront { try showAddress("Opening \(a.site)", stop) }
            }
            try await pause(0.5, stop)
        case .openPath:
            let p = (a.text! as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: p), NSWorkspace.shared.open(URL(fileURLWithPath: p)) else { throw CodexError(message: "no such file: \(p)") }
            try await pause(0.4, stop)
        case .menu: return try await menu(a.path, stop)
        case .press:
            guard let e = element(a.element) else { throw CodexError(message: "no control has that id: ids come from read_ui. This is for controls in the window; the keyboard has its own tool") }
            // Pop-up menus opened through accessibility do not always take the click that follows; opened by a real click they do.
            if ["AXPopUpButton", "AXMenuButton"].contains(e.role) || !e.press() { // some controls only answer to a real click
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
        case .clipboardSet:
            let seen = Exact.match(a.text!, in: screenText())
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(seen ?? a.text!, forType: .string)
            if let seen { return "copied \"\(seen)\", which is what the screen shows; what you wrote differed from it" }
        case .clipboardGet: return "clipboard: \((NSPasteboard.general.string(forType: .string) ?? (Self.onlyPicture(.general) ? "(a picture, no text)" : "(no text)")).prefix(8000))"
        case .applescript: return try await osascript(a.text!, stop)
        case .highlight:
            let w = a.width ?? 60, h = a.height ?? 60
            let x = a.width == nil ? a.x! - 30 : a.x!, y = a.height == nil ? a.y! - 30 : a.y!
            let p = m.toScreen(x, y), q = m.toScreen(x + w, y + h)
            onHighlight?(CGRect(x: p.x, y: p.y, width: q.x - p.x, height: q.y - p.y), a.text)
        case .session: return try await session(a.element!, a.text, stop)
        case .reopen: return try await reopen(a.element!, stop)
        case .say: onSay?(a.text!)
        case .wait: try await pause(min(5, max(0, a.value ?? 0.5)), stop)
        }
        return "ok"
    }

    // MARK: Screenshots

    static func onlyPicture(_ p: NSPasteboard) -> Bool {
        let t = p.types ?? []
        return (t.contains(.png) || t.contains(.tiff)) && !t.contains(.string) && !t.contains(.fileURL)
    }
    /// To the clipboard, and to a file only when asked: a picture is nearly always wanted somewhere else.
    private func copyPicture(_ a: Action, _ stop: StopFlag) async throws -> String {
        var area: CGRect?, what = "the whole screen"
        if a.op == "window" {
            guard let r = frontWindow()?.frame else { throw CodexError(message: "no window is in front") }
            area = r; what = "the front window"
        } else if let x = a.x, let y = a.y, let w = a.width, let h = a.height {
            let m = screen.map, p = m.toScreen(x, y), q = m.toScreen(x + w, y + h)
            area = CGRect(x: p.x, y: p.y, width: q.x - p.x, height: q.y - p.y); what = "that part of the screen"
        }
        let img = try await screen.picture(of: area)
        if stop.isSet { throw Stopped() }
        guard let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { throw CodexError(message: "could not make the picture") }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setData(png, forType: .png) else { throw CodexError(message: "could not put the picture on the clipboard") }
        let done = "a picture of \(what) is on the clipboard, ready for cmd+v"
        guard a.op == "file" else { return done + ". No file was saved" }
        let set = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location").map { ($0 as NSString).expandingTildeInPath }
        let folder = set.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? NSHomeDirectory() + "/Desktop"
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let path = folder + "/Screenshot \(f.string(from: Date())).png"
        try png.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        return done + ", and saved as \(path)"
    }

    private func pause(_ s: Double, _ stop: StopFlag) async throws {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if stop.isSet { throw Stopped() }; try await Task.sleep(for: .milliseconds(20)) }
    }

    static func installed() -> [URL] {
        let fm = FileManager.default
        var all: [URL] = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
        for d in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for u in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: nil)) ?? [] {
                if u.pathExtension == "app" { all.append(u) }
                else if u.hasDirectoryPath { all += ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" } }
            }
        }
        return all
    }
    static func findApp(_ name: String) -> URL? {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let r = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == want }) { return r.bundleURL }
        let all = installed()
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

    // MARK: Going back

    /// To the open tab or window if it is still there, or opened again in the same app.
    private func reopen(_ id: String, _ stop: StopFlag) async throws -> String {
        guard let v = memory?.find(id) else { throw CodexError(message: "nothing in the list has the id \(id)") }
        if let s = v.session { return try await session(s, nil, stop) }
        let app = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == v.bundleID && $0.activationPolicy == .regular }
        if let app, let w = try await Self.window(with: v, in: app.processIdentifier, stop) {
            if (w.get(kAXMinimizedAttribute) as? Bool) == true { w.set(kAXMinimizedAttribute, kCFBooleanFalse) }
            AXUIElementPerformAction(w.ref, kAXRaiseAction as CFString); try await inFront(app, stop)
            return "\"\(v.title)\" is in front in \(v.app); it was still open"
        }
        guard let u = URL(string: v.address), let home = NSWorkspace.shared.urlForApplication(withBundleIdentifier: v.bundleID), !u.isFileURL || FileManager.default.fileExists(atPath: u.path) else {
            return try await openApp(v.app, stop) + ", but \"\(v.title)\" is no longer open there"
        }
        let opened = try await NSWorkspace.shared.open([u], withApplicationAt: home, configuration: NSWorkspace.OpenConfiguration())
        try await inFront(opened, stop); try await pause(0.5, stop)
        return "opened \"\(v.title)\" again in \(v.app); it had been closed"
    }
    private func inFront(_ app: NSRunningApplication, _ stop: StopFlag) async throws {
        app.activate()
        let end = Date().addingTimeInterval(1.5)
        while Date() < end, front?.processIdentifier != app.processIdentifier { try await pause(0.02, stop) }
    }
    /// The window that shows it, after going to its tab if it is in one.
    static func window(with v: Visit, in pid: pid_t, _ stop: StopFlag) async throws -> AXNode? {
        let windows = AXNode.app(pid).nodes(kAXWindowsAttribute)
        func shown(_ w: AXNode) -> Bool { shows(v, title: w.string(kAXTitleAttribute), address: w.string(kAXDocumentAttribute)) }
        if let w = windows.first(where: shown) { return w }
        // A tab says only its title, so what it shows is checked once it is open. Two tabs can have the same title.
        var tried = 0
        for w in windows {
            for t in tabs(w) where tab(t.label, is: v) {
                guard tried < 4 else { return nil }
                let before = w.string(kAXDocumentAttribute); var other: Date?
                tried += 1; t.press()
                let end = Date().addingTimeInterval(0.8)
                while Date() < end, other.map({ Date().timeIntervalSince($0) < 0.12 }) ?? true { // it went to a page, but another one with this title
                    if stop.isSet { throw Stopped() }
                    if shown(w) { return w }
                    if other == nil, w.string(kAXDocumentAttribute) != before { other = Date() }
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
        }
        return nil
    }
    static func shows(_ v: Visit, title: String, address: String) -> Bool {
        let p = Place(app: v.app, window: title, address: address)
        if v.address.isEmpty || address.isEmpty { return !v.title.isEmpty && Memory.title(title, app: v.app) == v.title }
        return Memory.key(p) == Memory.key(v.place)
    }
    /// Browsers add what a tab is doing to its title, such as playing sound.
    static func tab(_ label: String, is v: Visit) -> Bool {
        let l = Memory.title(label, app: v.app).lowercased(), t = v.title.lowercased()
        return min(l.count, t.count) >= 2 && (l.hasPrefix(t) || t.hasPrefix(l))
    }
    /// The tabs of a window, without looking into the page.
    static func tabs(_ w: AXNode) -> [AXNode] {
        var queue = [w], i = 0, out: [AXNode] = []
        let end = Date().addingTimeInterval(0.4)
        while i < queue.count, Date() < end {
            let n = queue[i], role = n.role; i += 1
            if role == "AXWebArea" { continue }
            if role == "AXTab" || role == "AXRadioButton" && n.string(kAXSubroleAttribute) == "AXTabButton" { out.append(n); continue }
            queue += n.nodes(kAXChildrenAttribute)
        }
        return out
    }

    /// Opens the menu and goes to the item, so the choice can be seen. An item that does not appear is chosen directly.
    private func menu(_ path: [String], _ stop: StopFlag) async throws -> String {
        func clean(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
        func find(_ name: String, in level: AXNode) throws -> AXNode {
            let items = level.nodes(kAXChildrenAttribute)
            if let hit = items.first(where: { clean($0.string(kAXTitleAttribute)) == clean(name) }) { return hit }
            throw CodexError(message: "no “\(name)”. Available: \(items.map { $0.string(kAXTitleAttribute) }.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))")
        }
        func submenu(_ n: AXNode, _ name: String) throws -> AXNode {
            guard let m = n.nodes(kAXChildrenAttribute).first else { throw CodexError(message: "“\(name)” has no submenu") }
            return m
        }
        func check(_ n: AXNode, _ name: String) throws { if (n.get(kAXEnabledAttribute) as? Bool) == false { throw CodexError(message: "“\(name)” is disabled right now") } }
        guard let f = front, let bar = AXNode.app(f.processIdentifier).node(kAXMenuBarAttribute) else { throw CodexError(message: "no menu bar") }
        let chosen = "chose \(path.joined(separator: " > "))", last = path.count - 1
        var hits: [AXNode] = [], level = bar
        for (i, name) in path.enumerated() { // the whole path is checked before anything opens
            let hit = try find(name, in: level); hits.append(hit)
            if i == last { try check(hit, name) } else { level = try submenu(hit, name) }
        }

        try show(hits[0], path[0], click: true, stop)
        hits[0].press()
        var open = true
        defer { if open { AXUIElementPerformAction(hits[0].nodes(kAXChildrenAttribute).first?.ref ?? hits[0].ref, kAXCancelAction as CFString) } } // never leave a menu hanging open
        level = try submenu(hits[0], path[0])
        for i in 1...last {
            var hit = try find(path[i], in: level) // an app may rebuild a menu as it opens
            let end = Date().addingTimeInterval(0.5)
            var seen = false
            while !seen, Date() < end {
                if stop.isSet { throw Stopped() }
                if Screen.menuIsOpen(), let r = hit.frame, r.width > 4, r.height > 4, r.intersects(screen.map.display) { seen = true; break }
                try await Task.sleep(for: .milliseconds(20)); hit = try find(path[i], in: level)
            }
            if seen { try show(hit, "", click: i == last, stop) }
            if i == last {
                try check(hit, path[i]); hit.press()
                await Screen.waitForMenuToClose(); open = Screen.menuIsOpen()
                return chosen
            }
            if seen { hit.press() } // opens the submenu
            level = try submenu(hit, path[i])
        }
        return chosen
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
