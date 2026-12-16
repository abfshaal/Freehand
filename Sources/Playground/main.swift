// A harmless window for end-to-end tests. Writes its state to the file given as the first argument.
import AppKit

final class Play: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    let w = NSWindow(contentRect: NSRect(x: 500, y: 450, width: 560, height: 360), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let name = NSTextField(frame: NSRect(x: 120, y: 290, width: 300, height: 24)), secret = NSSecureTextField(frame: NSRect(x: 120, y: 250, width: 300, height: 24))
    let sub = NSButton(checkboxWithTitle: "Subscribe to updates", target: nil, action: nil), size = NSPopUpButton(frame: NSRect(x: 120, y: 170, width: 140, height: 26))
    let status = NSTextField(labelWithString: "Not saved")
    var events: [String] = []
    var state: [String: Any] = ["saved": false, "deleted": false, "menu": false]
    func applicationDidFinishLaunching(_ n: Notification) {
        let v = w.contentView!; w.title = "Playground"
        func label(_ s: String, _ y: CGFloat) { let l = NSTextField(labelWithString: s); l.frame = NSRect(x: 24, y: y, width: 90, height: 20); v.addSubview(l) }
        label("Name", 292); label("Password", 252); label("Size", 173)
        name.delegate = self; secret.delegate = self; v.addSubview(name); v.addSubview(secret)
        sub.frame = NSRect(x: 120, y: 212, width: 240, height: 22); sub.target = self; sub.action = #selector(write); v.addSubview(sub)
        size.addItems(withTitles: ["Small", "Medium", "Large"]); size.target = self; size.action = #selector(write); v.addSubview(size)
        for (t, x, s) in [("Save", 120.0, #selector(save)), ("Delete", 240.0, #selector(del))] {
            let b = NSButton(title: t, target: self, action: s); b.frame = NSRect(x: x, y: 60, width: 100, height: 32); v.addSubview(b)
        }
        status.frame = NSRect(x: 120, y: 24, width: 300, height: 20); v.addSubview(status)
        let bar = NSMenu(), a = NSMenuItem(), d = NSMenuItem(); bar.addItem(a); bar.addItem(d); a.submenu = NSMenu(title: "Playground")
        let dm = NSMenu(title: "Demo"); d.submenu = dm; let mi = NSMenuItem(title: "Flip Switch", action: #selector(flip), keyEquivalent: ""); mi.target = self; dm.addItem(mi)
        let more = NSMenuItem(title: "More", action: nil, keyEquivalent: ""), mm = NSMenu(title: "More"); more.submenu = mm; dm.addItem(more)
        let deep = NSMenuItem(title: "Deep Switch", action: #selector(flipDeep), keyEquivalent: "d"); deep.keyEquivalentModifierMask = [.command, .shift]; deep.target = self; mm.addItem(deep)
        let ping = NSMenuItem(title: "Ping Server…", action: #selector(pingIt), keyEquivalent: "p"); ping.target = self; dm.addItem(ping)
        NSApp.mainMenu = bar
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown]) { e in
            let hit = e.window?.contentView?.hitTest(e.locationInWindow)
            self.events.append("\(String(format: "%.3f", e.timestamp)) \(e.type == .keyDown ? "key" : e.type == .leftMouseDown ? "down" : "up") n\(e.type == .keyDown ? 0 : e.clickCount) active=\(NSApp.isActive) key=\(self.w.isKeyWindow) hit=\(hit.map { String(describing: Swift.type(of: $0)) } ?? "nil") \((hit as? NSButton)?.title ?? "")")
            self.write(); return e
        }
        w.level = .floating // stays above other windows so test clicks cannot land elsewhere
        w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); write()
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { NSApp.terminate(nil) }
    }
    func controlTextDidChange(_ n: Notification) { write() }
    @objc func save() { events.append("SAVED"); state["saves"] = (state["saves"] as? Int ?? 0) + 1; state["saved"] = true; status.stringValue = "Saved"; write() }
    @objc func del() { state["deleted"] = true; status.stringValue = "Deleted"; write() }
    @objc func flip() { state["menu"] = true; status.stringValue = "Switch flipped"; write() }
    @objc func flipDeep() { state["deep"] = true; status.stringValue = "Deep switch flipped"; write() }
    @objc func pingIt() { state["ping"] = true; status.stringValue = "Pinged"; write() }
    @objc func write() {
        state["events"] = events; state["name"] = name.stringValue; state["passwordLength"] = secret.stringValue.count; state["subscribe"] = sub.state == .on; state["size"] = size.titleOfSelectedItem
        try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys).write(to: URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/dev/null"))
    }
}
let play = Play(); NSApplication.shared.delegate = play; NSApp.setActivationPolicy(.regular); NSApp.run()
