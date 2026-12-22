import AppKit
import CoreServices
import FreehandCore

/// What the Mac can say about its apps, for getting to know it: what their controls are called, never the texts in a window.
public struct MacLearn: LearnMac {
    let desktop: MacDesktop
    public init(desktop: MacDesktop) { self.desktop = desktop }

    public func apps() async -> String {
        let open = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.standardizedFileURL.path })
        var paths = Set<String>()
        let rows = MacDesktop.installed().filter { paths.insert($0.standardizedFileURL.path).inserted }.map { u -> (String, Date, Int, Bool) in
            let item = MDItemCreateWithURL(nil, u as CFURL)
            let last = item.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) } as? Date ?? .distantPast
            let uses = (item.flatMap { MDItemCopyAttribute($0, "kMDItemUseCount" as CFString) } as? NSNumber)?.intValue ?? 0
            let running = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL.path == u.standardizedFileURL.path }
            return (running?.localizedName ?? FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: ""), last, uses, open.contains(u.standardizedFileURL.path))
        }
        let used = rows.filter { $0.3 || $0.1 != .distantPast } // the rest came with the Mac and were never opened
        return used.sorted { ($0.3 ? 1 : 0, $0.1) > ($1.3 ? 1 : 0, $1.1) }.map { n, last, uses, on in
            n + (on ? ", open now" : "") + (last == .distantPast ? "" : ", last used \(last.formatted(.iso8601.year().month().day()))") + (uses > 0 ? ", opened \(uses) times" : "")
        }.joined(separator: "\n")
    }

    public func controls(app name: String, pages: Bool) async -> String {
        let want = Memory.title(name, app: "").lowercased()
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && Memory.title($0.localizedName ?? "", app: "").lowercased() == want }) else { return "\(name) is not open now, so its controls cannot be read." }
        guard !Safety.secretApps.contains(app.bundleIdentifier ?? "") else { return "\(name) holds passwords and is left alone." }
        let ax = AXNode.app(app.processIdentifier); ax.set("AXManualAccessibility", kCFBooleanTrue)
        var out: [String] = []
        for (i, w) in ax.nodes(kAXWindowsAttribute).prefix(3).enumerated() { out.append("Window \(i + 1):"); out += Self.names(w, pages) }
        if out.isEmpty { out = ["No window of it is open."] }
        return (out + ["Shortcuts in its menus:"] + Self.shortcuts(ax)).joined(separator: "\n")
    }
    /// Buttons and fields with where they stand. Links, texts and the titles of tabs are what the user reads, so they are left out.
    private static func names(_ w: AXNode, _ pages: Bool) -> [String] {
        guard let r = w.frame, r.width > 0, r.height > 0 else { return [] }
        let roles = ["AXButton": "button", "AXTextField": "field", "AXTextArea": "text box", "AXComboBox": "field", "AXSearchField": "search field", "AXPopUpButton": "menu button", "AXMenuButton": "menu button", "AXCheckBox": "tick box", "AXSwitch": "switch", "AXSlider": "slider"]
        var queue = [w], i = 0, seen: [String: Int] = [:], out: [(line: String, key: String)] = [], tabs = 0
        let end = Date().addingTimeInterval(2)
        while i < queue.count, i < 5000, out.count < 120, Date() < end {
            let n = queue[i], role = n.role; i += 1
            if role == "AXWebArea", !pages { continue }
            if ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(n.string(kAXSubroleAttribute)) { continue } // every window has them
            if role == "AXTab" || role == "AXRadioButton" && n.string(kAXSubroleAttribute) == "AXTabButton" { tabs += 1; continue }
            if let kind = roles[role], !n.isSecure, let f = n.frame, f.width > 2, f.height > 2 {
                let l = short(n.label); let key = kind + l
                if !l.isEmpty { // a button that stands in every row is worth one line
                    seen[key, default: 0] += 1
                    if seen[key] == 1 { out.append(("\(kind) \"\(l)\" \(spot(f, in: r))", key)) }
                }
            }
            queue += n.nodes(kAXChildrenAttribute)
        }
        return out.map { $0.line + (seen[$0.key]! > 1 ? ", \(seen[$0.key]!) of them" : "") } + (tabs > 0 ? ["\(tabs) tabs"] : [])
    }
    private static func short(_ s: String) -> String { String(s.replacingOccurrences(of: "\n", with: " ").prefix(60)) }
    static func spot(_ f: CGRect, in w: CGRect) -> String {
        let x = (f.midX - w.minX) / w.width, y = (f.midY - w.minY) / w.height
        return "at the " + (y < 0.12 ? "top" : y < 0.4 ? "upper part" : y < 0.65 ? "middle" : y < 0.9 ? "lower part" : "bottom") + (x < 0.2 ? ", far left" : x < 0.42 ? ", left" : x < 0.58 ? ", centre" : x < 0.8 ? ", right" : ", far right")
    }
    /// Only items with a shortcut: the others are often names of pages, people and files.
    private static func shortcuts(_ ax: AXNode) -> [String] {
        var out: [String] = []
        let end = Date().addingTimeInterval(3), named = ["\t": "tab", "\u{19}": "tab", "\u{8}": "delete", "\u{7F}": "delete", "\r": "return", " ": "space"]
        for top in ax.node(kAXMenuBarAttribute)?.nodes(kAXChildrenAttribute).dropFirst() ?? [] {
            for item in top.nodes(kAXChildrenAttribute).first?.nodes(kAXChildrenAttribute).prefix(60) ?? [] where out.count < 90 && Date() < end {
                let raw = item.string(kAXMenuItemCmdCharAttribute).lowercased(), title = item.string(kAXTitleAttribute)
                guard let key = named[raw] ?? (raw.count == 1 && raw.first!.isASCII && raw.first! > " " ? raw : nil), !title.isEmpty, let m = (item.get(kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue,
                      m < 16, m & 8 == 0 || m & 4 != 0 else { continue } // the others take the fn key
                out.append("\(top.string(kAXTitleAttribute)) > \(title): " + (m & 8 == 0 ? "cmd+" : "") + (m & 4 != 0 ? "ctrl+" : "") + (m & 2 != 0 ? "opt+" : "") + (m & 1 != 0 ? "shift+" : "") + key)
            }
        }
        return out
    }
}
