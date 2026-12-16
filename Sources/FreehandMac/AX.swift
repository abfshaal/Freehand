import AppKit
import ApplicationServices

/// Thin wrapper over the macOS Accessibility API.
struct AXNode: @unchecked Sendable {
    let ref: AXUIElement
    init(_ r: AXUIElement) { ref = r }

    func get(_ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(ref, a as CFString, &v) == .success ? v : nil }
    func string(_ a: String) -> String { (get(a) as? String) ?? "" }
    func node(_ a: String) -> AXNode? { get(a).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? AXNode($0 as! AXUIElement) : nil } }
    func nodes(_ a: String) -> [AXNode] { (get(a) as? [AXUIElement] ?? []).map(AXNode.init) }
    @discardableResult func set(_ a: String, _ v: CFTypeRef) -> Bool { AXUIElementSetAttributeValue(ref, a as CFString, v) == .success }
    @discardableResult func press() -> Bool { AXUIElementPerformAction(ref, kAXPressAction as CFString) == .success }

    var role: String { string(kAXRoleAttribute) }
    var isSecure: Bool { string(kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) }
    var pid: pid_t { var p: pid_t = 0; AXUIElementGetPid(ref, &p); return p }
    var frame: CGRect? {
        guard let p = get(kAXPositionAttribute), let s = get(kAXSizeAttribute) else { return nil }
        var o = CGPoint.zero, z = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(s as! AXValue, .cgSize, &z) else { return nil }
        return CGRect(origin: o, size: z)
    }
    func move(to r: CGRect) {
        var o = r.origin, z = r.size
        for _ in 0..<2 { // size can be refused until the window has moved, and the reverse
            set(kAXPositionAttribute, AXValueCreate(.cgPoint, &o)!); set(kAXSizeAttribute, AXValueCreate(.cgSize, &z)!)
        }
    }
    var label: String {
        for a in [kAXTitleAttribute, kAXDescriptionAttribute] { let s = string(a); if !s.isEmpty { return s } }
        if let t = node(kAXTitleUIElementAttribute) { let s = t.string(kAXValueAttribute); if !s.isEmpty { return s } }
        if role == kAXStaticTextRole as String { return string(kAXValueAttribute) }
        for a in [kAXPlaceholderValueAttribute, kAXHelpAttribute] { let s = string(a as String); if !s.isEmpty { return s } }
        return ""
    }

    static let system: AXNode = { let n = AXNode(AXUIElementCreateSystemWide()); AXUIElementSetMessagingTimeout(n.ref, 0.4); return n }()
    static func app(_ pid: pid_t) -> AXNode { let n = AXNode(AXUIElementCreateApplication(pid)); AXUIElementSetMessagingTimeout(n.ref, 0.4); return n }
    static func at(_ p: CGPoint) -> AXNode? {
        var r: AXUIElement?
        return AXUIElementCopyElementAtPosition(system.ref, Float(p.x), Float(p.y), &r) == .success ? r.map(AXNode.init) : nil
    }
    static let actionable: Set<String> = ["AXButton", "AXMenuItem", "AXLink", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSlider", "AXTab", "AXDisclosureTriangle", "AXIncrementor", "AXMenuBarItem", "AXSwitch"]

    /// The control a click here would really hit: text and icons inside a button count as the button.
    var control: AXNode {
        var n = self
        for _ in 0..<4 { if Self.actionable.contains(n.role) { return n }; guard let p = n.node(kAXParentAttribute) else { break }; n = p }
        return self
    }
}
