import Foundation

/// What is really on the Mac at the moment an action is about to run.
public struct SafetyContext: Equatable, Sendable {
    public var bundleID: String, appName: String
    public var targetLabel: String, targetRole: String
    public var secureField: Bool
    public init(bundleID: String = "", appName: String = "", targetLabel: String = "", targetRole: String = "", secureField: Bool = false) {
        self.bundleID = bundleID; self.appName = appName
        self.targetLabel = targetLabel; self.targetRole = targetRole; self.secureField = secureField
    }
}

public enum Verdict: Equatable, Sendable { case allow, confirm(String), block(String) }

/// Local rules. They run on the Mac and do not depend on the model being honest or right.
public enum Safety {
    public static let secretApps: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal", "com.lastpass.lastpassmacdesktop",
    ]
    public static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
    ]
    static let chats: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp",
        "ru.keepcoder.Telegram", "org.telegram.desktop", "com.microsoft.teams2", "org.whispersystems.signal-desktop",
    ]
    static let words = ["send", "delete", "erase", "remove", "trash", "buy", "pay", "purchase", "order", "checkout",
                        "check out", "subscribe", "unsubscribe", "transfer", "post", "publish", "submit", "sign out", "log out",
                        "uninstall", "install", "authorize", "don't save", "don’t save", "discard", "reset", "shut down", "restart", "allow"]
    static let riskyScripts: Set<String> = ["app", "command", "sh", "pkg", "dmg", "scpt", "applescript", "workflow", "tool", "jar", "py", "terminal"]

    public static func isConsequential(_ label: String) -> Bool {
        let l = label.lowercased()
        guard !l.isEmpty, l.count <= 60 else { return false }
        return words.contains { l.range(of: "\\b" + NSRegularExpression.escapedPattern(for: $0) + "\\b", options: .regularExpression) != nil }
    }

    public static func assess(_ a: Action, _ c: SafetyContext) -> Verdict {
        let touches: Set<Action.Kind> = [.click, .drag, .type, .key, .menu, .press, .setValue, .clipboardGet, .session, .screenshot]
        if touches.contains(a.kind), secretApps.contains(c.bundleID) { return .block("\(c.appName) holds passwords, so Freehand stays out of it") }
        if [.type, .setValue].contains(a.kind), c.secureField { return .block("That is a password field. Please type it yourself") }
        if a.kind == .applescript { return .confirm("Run this AppleScript?\n\(a.text ?? "")") }
        if let r = a.risk { return .confirm("\(r.prefix(80)): \(describe(a, c))") }

        switch a.kind {
        case .click, .press:
            let clickable = ["", "AXButton", "AXMenuItem", "AXLink", "AXMenuButton", "AXStaticText", "AXImage", "AXCell"].contains(c.targetRole)
            if clickable, isConsequential(c.targetLabel) { return .confirm(describe(a, c)) }
        case .menu:
            if isConsequential(a.path.last ?? "") { return .confirm(describe(a, c)) }
        case .key:
            guard let k = KeyMap.parse(a.keys ?? "") else { return .block("unknown key") }
            let cmd = k.flags.contains(.maskCommand)
            if cmd, ["delete", "forwarddelete"].contains(k.name) { return .confirm(describe(a, c)) }
            if cmd, k.flags.contains(.maskShift), k.name == "q" { return .confirm("Log out of this Mac?") }
            if cmd, k.flags.contains(.maskShift), k.name == "d", c.bundleID == "com.apple.mail" { return .confirm("Send this email?") }
            if k.name == "return" {
                if cmd { return .confirm("Submit or send with ⌘Return in \(c.appName)?") }
                if chats.contains(c.bundleID) { return .confirm("Send this message in \(c.appName)?") }
                if terminals.contains(c.bundleID) { return .confirm("Run this command in \(c.appName)?") }
            }
            if ["return", "space"].contains(k.name), c.targetRole == "AXButton", isConsequential(c.targetLabel) { return .confirm(describe(a, c)) }
        case .type, .setValue:
            if (a.text ?? "").contains(where: \.isNewline) {
                if terminals.contains(c.bundleID) { return .confirm("Run this command in \(c.appName)?\n\(a.text!.prefix(300))") }
                if chats.contains(c.bundleID) { return .confirm("Send this in \(c.appName)?\n\(a.text!.prefix(300))") }
            }
        case .session:
            if (a.text ?? "").contains(where: \.isNewline) { return .confirm("Run this in \(a.element ?? "the terminal")?\n\(a.text!.prefix(300))") }
        case .openURL:
            let scheme = URL(string: a.text ?? "")?.scheme?.lowercased()
            if let scheme, !["http", "https"].contains(scheme) { return .confirm("Open this \(scheme) link?\n\(a.text!.prefix(200))") }
        case .openPath:
            if riskyScripts.contains((a.text! as NSString).pathExtension.lowercased()) { return .confirm("Open \(a.text!)? It can run code") }
        case .reopen: // the label is what the id stands for
            if riskyScripts.contains((c.targetLabel as NSString).pathExtension.lowercased()) { return .confirm("Open \(c.targetLabel)? It can run code") }
        default: break
        }
        return .allow
    }

    static func describe(_ a: Action, _ c: SafetyContext) -> String {
        let what = a.kind == .menu ? a.path.joined(separator: " > ") : (c.targetLabel.isEmpty ? a.summary : "“\(c.targetLabel)”")
        return "\(a.kind == .key ? "Press \(a.keys!) on" : "Use") \(what) in \(c.appName.isEmpty ? "this app" : c.appName)?"
    }
}
