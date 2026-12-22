import Foundation

extension Action {
    public var canChangeFocus: Bool {
        [.click, .drag, .key, .press, .setValue, .menu, .openApp, .openURL, .openPath, .window, .session].contains(kind)
    }
}

/// Owned by the Agent actor. Model transports neither choose the fast path nor
/// decide whether an action still belongs to the current request.
struct TaskCoordinator {
    // Only a real takeover stops the whole request. A correction cancels the
    // current plan (including an input already in flight), not its replacement.
    private(set) var revision = StopFlag()
    var seenApp = "", declined = false, drafting = false
    private(set) var draftTyped = false
    private var stopHeld = false // draftTyped: part of this draft is already in the input; stopHeld: its last full stop was left off
    private var rewriting = false // the draft is being replaced, so the input may be emptied first
    private let onlyApp = ProcessInfo.processInfo.environment["FREEHAND_ONLY_APP"]
    static let inputs: Set<Action.Kind> = [.click, .drag, .scroll, .type, .key, .press, .setValue, .menu, .window, .session]

    mutating func revise() { revision.set(); revision = StopFlag() }
    /// appending: more of a draft that is already being written.
    mutating func begin(drafting: Bool, appending: Bool = false, rewriting: Bool = false) {
        revise(); declined = false; seenApp = ""; self.drafting = drafting; self.rewriting = drafting && rewriting
        if !(drafting && appending) || rewriting { draftTyped = false; stopHeld = false }
    }
    /// A draft arrives in parts, and the user may carry on in the middle of a sentence. So the last full stop is left off,
    /// and the next part is joined on with a space, after that full stop if it starts a new sentence.
    func spaced(_ a: Action) -> Action {
        guard drafting, a.kind == .type, var t = a.text else { return a }
        if draftTyped { // the model sometimes brings its own space, and sometimes starts with a comma
            let rest = t.drop(while: \.isWhitespace)
            guard let c = rest.first else { return a }
            t = (c.isPunctuation ? "" : stopHeld && c.isUppercase ? ". " : " ") + rest
        }
        if Self.endsSentence(t) { t.removeLast() }
        var b = a; b.text = t; return b
    }
    mutating func typed(_ given: Action) {
        guard drafting, given.kind == .type, let t = given.text else { return }
        draftTyped = true; stopHeld = Self.endsSentence(t)
    }
    private static func endsSentence(_ t: String) -> Bool { t.hasSuffix(".") && !t.hasSuffix("..") }
    /// Never type into an app that came to the front after the model last looked. Not a refusal: the model should look again.
    func stale(_ a: Action, _ context: SafetyContext) -> String? {
        guard [.type, .key].contains(a.kind), !seenApp.isEmpty, context.appName != seenApp else { return nil }
        return "the front app changed from \(seenApp) to \(context.appName). Look at the new screenshot first."
    }

    enum Route {
        case native, accessibility(String), vision
        var isDirect: Bool { if case .vision = self { false } else { true } }

        func change(for action: Action, on desktop: Desktop) async -> String? {
            switch self {
            case .native: return nil
            case .accessibility(let name):
                let target = Quick.control(name, in: await desktop.readUI(query: name))
                return target == action ? nil : "the named control moved, disappeared or became ambiguous"
            case .vision:
                guard inputs.contains(action.kind) else { return nil }
                return await desktop.changeSinceScreenshot(for: action)
            }
        }
    }

    /// Prefer native commands, then one unambiguous Accessibility control.
    /// Anything else needs a visual plan.
    static func directPlan(_ text: String, desktop: Desktop, dictation: Bool, typedInto: String?) async -> (Quick.Plan, Route)? {
        guard let scene = await desktop.scene() else { return nil }
        let said = String(text.prefix { !$0.isNewline })
        if let plan = Quick.plan(said, scene, continuing: dictation, typedInto: typedInto) { return (plan, .native) }
        guard !dictation, !scene.terminal, let name = Quick.clickTarget(said),
              let action = Quick.control(name, in: await desktop.readUI(query: name)) else { return nil }
        return (Quick.Plan([action], ""), .accessibility(name))
    }

    func assess(_ a: Action, _ context: SafetyContext) -> Verdict {
        if let onlyApp, Self.inputs.contains(a.kind) ? context.appName != onlyApp : ![.wait, .say, .highlight].contains(a.kind) {
            return .block("test run is limited to \(onlyApp), but this would hit \(context.appName)")
        }
        // A draft is one line of text. Return is let through to the usual check: it is sent only if the user asks for that.
        let keys = a.kind == .key ? a.keys?.lowercased() ?? "" : ""
        // A click is let through only when it lands on a text input: that focuses the place the draft goes.
        let field = a.kind == .click && ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(context.targetRole)
        if drafting, a.kind != .wait, !field, !["return", "enter"].contains(keys), !(rewriting && (a.kind == .clear || ["ctrl+c", "cmd+a"].contains(keys))) {
            guard a.kind == .type, let text = a.text, !text.contains(where: { $0.isNewline || $0 == "\t" }) else {
                return .block(draftTyped ? "Draft only: its input still has the keyboard, so go on with the type action, one line of plain text" : "Draft only: click the input if it is not focused, then type one line of plain text")
            }
        }
        let verdict = Safety.assess(a, context)
        if drafting, ["return", "enter"].contains(keys), verdict == .allow { return .confirm("Send the prompt?") } // a draft is never sent unless the user wants it sent
        return verdict
    }
}
