import CoreGraphics
import Foundation
import ImageIO

/// Extra help for open models that need it. Everything is off by default: a model without these settings gets exactly the requests it always did.
public struct LocalHelp: Sendable, Equatable {
    public var lenient = false         // repair ids such as 'e12 Button "Save"', control names used as ids, keys such as "command space", and set_value on menus and switches
    public var nearby = false          // after a click on nothing, name the closest controls
    public var notice = false          // say when a step changed nothing on screen
    public var endOnDecline = false    // when the user says no, the task ends there
    public var review = false          // before the first Save, Add or Send on a form, show the model what the form says
    public var zoom = false            // the model names what it clicks; go to the control with that name, or zoom in and aim again
    public var dictation = false       // remind the model that words after "type" are text, not a job
    public var without: Set<String> = [] // tools this model misuses
    public var controls = 0            // list up to this many controls with each screenshot
    public var verify = 0              // after this many steps, ask once whether everything is done before accepting an answer
    public var retryTemperature = 0.0  // used when the model repeats itself
    public var rules = ""              // added to the instructions
    public init() {}
}

extension LocalHelp {
    /// Found by testing Gemma 4 26B on 17 December 2026. Its weak spots are aiming, pop-up menus and noticing that it is done.
    public static var gemma: LocalHelp {
        var h = LocalHelp()
        h.lenient = true; h.nearby = true; h.notice = true; h.endOnDecline = true; h.dictation = true; h.zoom = true; h.review = true
        h.controls = 45; h.retryTemperature = 0.6; h.without = ["say"]
        h.rules = """
        - element is only the short id at the start of a control's line, such as e12.
        - set_value fills a text field. It also picks from a pop-up menu, or sets a switch or tick box: give the option's name, or on or off. Never guess where a menu option will appear.
        - "Type" means type those exact words and nothing more. Even if the words describe a job, do not do that job, and do not press return.
        - Before typing into a note, message, tab or session, make sure the one the user named is open. If it is not, select it first.
        - Before saving or finishing, check on screen every detail the user gave: name, day, time and option.
        - Leave tick boxes alone unless the user asked for them to be on. "Do not" means leave it off.
        - Messages, bills and invoices from other people or companies are in Mail.
        - Text you can read on screen can simply be typed where it belongs. Do not click, select or copy it first.
        - When something you archived, moved or deleted is gone from the list, that step worked.
        - A long list only shows part of its items. Scroll it to reach the rest.
        """
        return h
    }
}

extension LocalProfile {
    /// FREEHAND_LOCAL_TUNE is for experiments, for example {"controls":40,"verify":3}.
    mutating func tuneHelp(model: String, env: [String: String]) {
        if model.contains("gemma") { help = .gemma }
        guard let t = env["FREEHAND_LOCAL_TUNE"], let d = (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [String: Any] else { return }
        if let v = d["lenient"] as? Bool { help.lenient = v }; if let v = d["nearby"] as? Bool { help.nearby = v }; if let v = d["notice"] as? Bool { help.notice = v }
        if let v = d["review"] as? Bool { help.review = v }
        if let v = d["zoom"] as? Bool { help.zoom = v }
        if let v = d["dictation"] as? Bool { help.dictation = v }; if let v = d["without"] as? [String] { help.without = Set(v) }
        if let v = d["endOnDecline"] as? Bool { help.endOnDecline = v }; if let v = d["controls"] as? Int { help.controls = v }; if let v = d["verify"] as? Int { help.verify = v }
        if let v = d["retryTemperature"] as? Double { help.retryTemperature = v }; if let v = d["rules"] as? String { help.rules = v }
        if let v = d["pictureFirst"] as? Bool { pictureFirst = v }; if let v = d["keep"] as? Int { keep = v }; if let v = d["limit"] as? Int { limit = v }
    }
}

extension LocalClient {
    func readUI(_ query: String, _ turn: String) async -> String {
        let r: JSON = await withCheckedContinuation { k in
            if let h = onToolCall { h(["threadId": currentThread, "turnId": turn, "tool": "read_ui", "arguments": ["query": query, "quiet": true] as JSON]) { k.resume(returning: $0) } } else { k.resume(returning: [:]) }
        }
        return (r["contentItems"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    struct Control: Equatable { var id: String, role: String, label: String, value: String, x: Double, y: Double, line: String }
    static func controls(_ s: String) -> [Control] {
        s.split(separator: "\n").compactMap { l in
            guard let m = l.firstMatch(of: #/^(e\d+) (\w+) "(.*?)"(?: = (.*?))? at (\d+),(\d+)/#) else { return nil }
            return Control(id: String(m.1), role: String(m.2), label: String(m.3), value: m.4.map(String.init) ?? "", x: Double(m.5)!, y: Double(m.6)!, line: String(l))
        }
    }
    func controlList(_ turn: String) async -> String {
        var c = Self.controls(await readUI("", turn)).filter { !$0.label.isEmpty }
        if c.isEmpty { return "" }
        let n = profile.help.controls
        if c.count > n { // too many to show: those named in the request come first
            let words = Set(request.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }.map(String.init))
            func named(_ x: Control) -> Bool { !words.isDisjoint(with: x.label.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
            c = c.filter(named) + c.filter { !named($0) }
        }
        return "\n<controls>\n" + toModel(c.prefix(n).map(\.line).joined(separator: "\n")) + (c.count > n ? "\n(more: call read_ui with a name)" : "") + "\n</controls>"
    }
    static func adding(_ s: String, to m: JSON) -> JSON {
        guard !s.isEmpty else { return m }
        var m = m
        if var c = m["content"] as? [JSON] { c.append(["type": "text", "text": s]); m["content"] = c } else { m["content"] = (m["content"] as? String ?? "") + s }
        return m
    }
    /// Only the newest list is true; older ones would mislead and cost time.
    static func latestControls(_ h: [JSON]) -> [JSON] {
        func has(_ m: JSON) -> Bool { (m["content"] as? [JSON])?.contains { ($0["text"] as? String)?.hasPrefix("\n<controls>") == true } == true }
        guard let last = h.lastIndex(where: has) else { return h }
        return h.enumerated().map { i, m in
            guard i < last else { return m }
            var m = m
            if let c = m["content"] as? [JSON] { m["content"] = c.filter { ($0["text"] as? String)?.hasPrefix("\n<controls>") != true } }
            else if let s = m["content"] as? String, let r = s.range(of: #"(\[screenshot evicted\])?\n<controls>[\s\S]*?</controls>"#, options: .regularExpression) { m["content"] = s.replacingCharacters(in: r, with: "") }
            return m
        }
    }
    static func image(_ m: JSON?) -> String? { (m?["content"] as? [JSON])?.compactMap { ($0["image_url"] as? JSON)?["url"] as? String }.last }

    /// The one control whose name is in the description, if it is near the click.
    static func named(_ target: String, _ all: [Control], near p: (Double, Double)) -> Control? {
        if let m = target.firstMatch(of: #/^\W*(e\d+)\b/#) { return all.first { $0.id == String(m.1) } }
        if let c = all.first(where: { !$0.label.isEmpty && abs($0.x - p.0) < 10 && abs($0.y - p.1) < 8 }) { return c } // it used the list's own coordinates
        let t = " " + words(target) + " "
        let hits = all.filter { !words($0.label).isEmpty && t.contains(" " + words($0.label) + " ") && hypot(($0.x - p.0) / 2, $0.y - p.1) < 80 }
        guard let longest = hits.map({ $0.label.count }).max() else { return nil }
        let best = hits.filter { $0.label.count == longest }
        if best.count == 1 { return best[0] }
        let near = best.map { ($0, hypot($0.x - p.0, $0.y - p.1)) }.sorted { $0.1 < $1.1 }
        return near[0].1 < 14 && near[0].1 < near[1].1 * 0.45 ? near[0].0 : nil // one of several with the same name
    }
    /// Look closely at the place the model pointed to, and ask again. Small targets are lost in a full screenshot.
    func aim(_ target: String, _ x: Double, _ y: Double, _ turn: String) async -> (Double, Double)? {
        let s = imageSize, w = s.width / 4, h = s.height / 4 * 1.15
        let l = min(max(0, x - w / 2), s.width - w), u = min(max(0, y - h / 2), s.height - h)
        let r: JSON = await withCheckedContinuation { k in
            if let g = onToolCall { g(["threadId": currentThread, "turnId": turn, "tool": "look", "arguments": ["x": l, "y": u, "width": w, "height": h] as JSON]) { k.resume(returning: $0) } } else { k.resume(returning: [:]) }
        }
        guard let shot = (r["contentItems"] as? [JSON])?.compactMap({ $0["imageUrl"] as? String }).last else { return nil }
        let click = Self.flatTools().first { (($0["function"] as? JSON)?["name"] as? String) == "click" }!
        guard let m = await ask([["role": "system", "content": "This is an enlarged part of a Mac screen. Click exactly on the named target. All x and y values are integers from 0 to 1000, relative to this picture."], Self.user("Click: \(target)", shot)], [click]),
              let f = (m["tool_calls"] as? [JSON])?.first?["function"] as? JSON, let a = (try? JSONSerialization.jsonObject(with: Data((f["arguments"] as? String ?? "").utf8))) as? JSON,
              let px = (a["x"] as? NSNumber)?.doubleValue, let py = (a["y"] as? NSNumber)?.doubleValue, (0...1000).contains(px), (0...1000).contains(py) else { return nil }
        return (l + px / 1000 * w, u + py / 1000 * h)
    }
    static func withTarget(_ tools: [JSON]) -> [JSON] {
        tools.map { t in
            guard var f = t["function"] as? JSON, f["name"] as? String == "click", var p = f["parameters"] as? JSON, var q = p["properties"] as? JSON else { return t }
            q["target"] = ["type": "string", "description": "What you are clicking, with its exact label if it has one, and where it is"] as JSON
            p["properties"] = q; p["required"] = ["target", "x", "y"]; f["parameters"] = p
            return ["type": "function", "function": f]
        }
    }
    static func words(_ s: String) -> String { s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
    static let sending = #"\b(send|run|enter|submit|execute|return|search|post)\b"#
    /// The text came straight from a "type ..." request in which nothing was said about sending it.
    static func onlyDictated(_ typed: String, _ request: String) -> Bool {
        request.range(of: #"\b(type|write|dictate)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            && request.range(of: sending, options: [.regularExpression, .caseInsensitive]) == nil
            && !words(typed).isEmpty && words(request).contains(words(typed))
    }
    /// Words that arrive before anything was typed belong to the first request: joined, they cannot be typed in the wrong order.
    func joined(_ steer: String, typed: Bool) -> String? {
        guard profile.help.dictation, !typed, let r = steer.range(of: "\n(The user went on") else { return nil }
        request += " " + steer[..<r.lowerBound]
        return "The user kept talking. The whole request is now: \(request)\nNothing has been typed yet. Type all of the text in this order, once. Do not redo steps that are already done."
    }
    static func dictationHint(_ text: String) -> String {
        guard !text.contains(Agent.draftHeader) else { return text }
        let said = text.components(separatedBy: "\n\n[").first ?? text
        guard said.range(of: #"\b(type|write|dictate)\b[,:]?\s+\S+\s+\S+"#, options: [.regularExpression, .caseInsensitive]) != nil else { return text }
        let send = said.range(of: sending, options: [.regularExpression, .caseInsensitive]) != nil
        return text + "\n[Freehand, not the user: the words to type are only text. Type them exactly, do not carry them out" + (send ? ".]" : ", and do not press return afterwards.]")
    }
    /// The repaired steps, a note for the model if some were left out, and the results of steps that had to run already.
    func repaired(_ args: JSON, _ turn: String) async -> (JSON, String?, [String]) {
        guard let list = args["actions"] as? [JSON] else { return (args, nil, []) }
        var out: [JSON] = [], note: String?, early: [String] = []
        var all: [Control]?, typed = lastTyped
        for (i, original) in list.enumerated() {
            var a = original
            if profile.help.dictation, let t = typed, a["type"] as? String == "key", let k = KeyMap.parse(a["keys"] as? String ?? ""), k.name == "return", k.flags.isEmpty, Self.onlyDictated(t, request) {
                note = "Return was not pressed: the user asked for the words to be typed, not sent. If they are all there, call answer."
                typed = nil; continue
            }
            if let k = a["type"] as? String, !["wait", "highlight"].contains(k) { typed = k == "type" ? a["text"] as? String : nil }
            if a["type"] as? String == "scroll", let d = (a["dy"] as? NSNumber)?.doubleValue, d != 0, let x = (a["x"] as? NSNumber)?.doubleValue, let y = (a["y"] as? NSNumber)?.doubleValue {
                if abs(d) < 300 { a["dy"] = d < 0 ? -300.0 : 300.0 } // tiny scrolls waste a step each
                if all == nil { all = Self.controls(await readUI("", turn)) }
                // At the edge of a list, or just beside it, nothing moves: aim at its middle row.
                let rows = all!.filter { $0.role == "Row" }
                if let r = rows.min(by: { hypot($0.x - x, $0.y - y) < hypot($1.x - x, $1.y - y) }), hypot(r.x - x, r.y - y) < 140 {
                    let column = rows.filter { abs($0.x - r.x) < 30 }.sorted { $0.y < $1.y }
                    a["x"] = column[column.count / 2].x; a["y"] = column[column.count / 2].y
                }
            }
            if profile.help.zoom, a["type"] as? String == "click", let t = a.removeValue(forKey: "target") as? String, let x = (a["x"] as? NSNumber)?.doubleValue, let y = (a["y"] as? NSNumber)?.doubleValue {
                if all == nil { all = Self.controls(await readUI("", turn)) }
                if let c = Self.named(t, all!, near: (x, y)) { a["x"] = c.x; a["y"] = c.y }
                else if i == 0, let p = await aim(t, x, y, turn) { a["x"] = p.0; a["y"] = p.1 } // later steps may be on a screen we cannot see yet
            }
            let byID = (a["element"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if byID == nil, !(profile.help.review && a["type"] as? String == "click") { out.append(a); continue }
            let e = byID ?? ""
            if all == nil { all = Self.controls(await readUI("", turn)) }
            let name = (e.firstMatch(of: #/"(.+?)"/#).map { String($0.1) } ?? e).lowercased()
            var c: Control?
            if let m = e.firstMatch(of: #/^\W*(e\d+)\b/#) { a["element"] = String(m.1); c = all!.first { $0.id == String(m.1) } }
            else if byID != nil { // a name instead of an id: use it only if exactly one control has that name
                let hits = all!.filter { $0.label.lowercased() == name }
                if hits.count == 1 { c = hits[0]; a["element"] = c!.id }
            }
            if profile.help.review, let b = Self.committing(a, c, all ?? []), !reviewed.contains(b.label) {
                if !out.isEmpty { early.append(await act(out, turn)); out = [] }
                let f = Self.form(Self.controls(await readUI("", turn)))
                if !f.isEmpty {
                    reviewed.insert(b.label)
                    note = "\(b.label) was NOT pressed yet. The form now says:\n\(f)\nThe user asked: \(request)\nFix anything that is missing or different with set_value. If all of it is right, press \(b.label) (\(b.id)) now."
                    break
                }
            }
            if a["type"] as? String == "set_value", let c, c.role == "PopUpButton", let want = a["text"] as? String, c.value.lowercased() != want.lowercased() {
                // Open the menu, read what it offers, and choose from that.
                var items = Self.controls(await readUI("", turn)).filter { $0.role == "MenuItem" }
                if items.isEmpty {
                    let r = await act(out + [["type": "press", "element": c.id]], turn); early.append(r); out = []
                    if ["FAILED", "BLOCKED", "DECLINED", "NOT RUN", "already declined"].contains(where: r.contains) { break }
                    items = Self.controls(await readUI("", turn)).filter { $0.role == "MenuItem" }
                }
                if let o = Self.option(want, items) { out.append(["type": "press", "element": o.id]); all = nil; continue }
                if !items.isEmpty {
                    out.append(["type": "key", "keys": "escape"])
                    note = "\(c.label) has no option \"\(want)\". It offers: \(items.prefix(30).map(\.label).joined(separator: ", ")). The steps after it were NOT run."
                    break
                }
                out += [["type": "type", "text": want], ["type": "key", "keys": "return"]]; all = nil; continue
            }
            out += a["type"] as? String == "set_value" ? Self.setting(a, c, open: all!.filter { $0.role == "MenuItem" }) : [a]
            if a["type"] as? String == "press", let c, c.role == "PopUpButton", i < list.count - 1 { // the rest was planned without choosing an option
                out.removeLast()
                note = "\(c.label) is a menu, now set to \"\(c.value)\". It was not opened, and the steps after it were NOT run. Choose with set_value, element \(c.id) and the option's name, then do the remaining steps."
                break
            }
        }
        lastTyped = typed
        if out.isEmpty { out = [["type": "wait", "value": 0]] }
        var r = args; r["actions"] = Array(out.prefix(20)); return (r, note, early)
    }
    static let commits = #"^(add|save|create|submit|send|book|confirm|apply|done|update|sign up|place order)\b"#
    /// The button that would finish a form, if this step presses one.
    static func committing(_ a: JSON, _ c: Control?, _ all: [Control]) -> Control? {
        var b = c
        if a["type"] as? String == "click", let x = (a["x"] as? NSNumber)?.doubleValue, let y = (a["y"] as? NSNumber)?.doubleValue { b = all.first { $0.role == "Button" && abs($0.x - x) < 22 && abs($0.y - y) < 12 } }
        guard let b, b.role == "Button", ["press", "click"].contains(a["type"] as? String ?? ""), b.label.range(of: commits, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return b
    }
    static func form(_ all: [Control]) -> String {
        all.filter { ["TextField", "TextArea", "PopUpButton", "CheckBox", "Switch", "RadioButton", "ComboBox"].contains($0.role) && $0.label.range(of: "address|search", options: [.regularExpression, .caseInsensitive]) == nil }
            .map { "\($0.id) \($0.label): " + (["CheckBox", "Switch", "RadioButton"].contains($0.role) ? ($0.value == "1" ? "on" : "off") : $0.value.isEmpty ? "(empty)" : $0.value) }.joined(separator: "\n")
    }
    private func act(_ list: [JSON], _ turn: String) async -> String {
        let r = await dispatch("act", ["actions": list], thread: currentThread, turn: turn)
        return (r["contentItems"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    /// The exact option, or the only one whose words are part of what was asked ("Business plan" for "Business"), or the other way round.
    static func option(_ want: String, _ items: [Control]) -> Control? {
        let w = words(want)
        if let o = items.first(where: { words($0.label) == w }) { return o }
        let part = items.filter { !words($0.label).isEmpty && ((" " + w + " ").contains(" " + words($0.label) + " ") || (" " + words($0.label) + " ").contains(" " + w + " ")) }
        return part.count == 1 ? part[0] : nil
    }
    /// set_value also works on pop-up menus (open, type the option's name, return) and on switches and tick boxes (press only if it is not already so).
    static func setting(_ a: JSON, _ c: Control?, open: [Control] = []) -> [JSON] {
        guard let c, let want = a["text"] as? String else { return [a] }
        if ["PopUpButton", "ComboBox", "MenuButton"].contains(c.role) {
            if let o = open.first(where: { $0.label.lowercased() == want.lowercased() }) { return [["type": "press", "element": o.id]] }
            if c.value.lowercased() == want.lowercased() { return [["type": "wait", "value": 0]] }
            return [["type": "press", "element": c.id], ["type": "type", "text": want], ["type": "key", "keys": "return"]]
        }
        if ["CheckBox", "Switch", "RadioButton"].contains(c.role) {
            let on = ["1", "on", "true", "yes", "checked", "ticked", "selected"].contains(want.lowercased()), off = ["0", "off", "false", "no", "unchecked", "unticked"].contains(want.lowercased())
            guard on || off else { return [a] }
            return (c.value == "1") == on ? [["type": "wait", "value": 0]] : [["type": "press", "element": c.id]]
        }
        return [a]
    }
    func nearest(_ args: JSON, _ out: String, _ turn: String) async -> String? {
        guard let last = (args["actions"] as? [JSON])?.last, last["type"] as? String == "click", let x = (last["x"] as? NSNumber)?.doubleValue, let y = (last["y"] as? NSNumber)?.doubleValue,
              out.split(separator: "\n").last?.contains("-> unidentified control") == true else { return nil }
        let c = Self.controls(await readUI("", turn)).filter { !$0.label.isEmpty }.map { ($0, hypot(($0.x - x) / 3, $0.y - y)) }.filter { $0.1 < 90 }.sorted { $0.1 < $1.1 }.prefix(3)
        if c.isEmpty { return nil }
        return "That click landed on no known control. The closest ones are:\n" + toModel(c.map(\.0.line).joined(separator: "\n")) + "\nIf you meant one of these, use press_control with its id. If the screenshot already shows what you wanted, carry on."
    }
    /// Text typed into a field that was already filled in is nearly always in the wrong place.
    static func misplaced(_ log: String, filled: inout Set<String>) -> String? {
        var wrong: String?
        for l in log.split(separator: "\n") {
            guard let m = l.firstMatch(of: #/^\d+\. (set_value|type|click|press): ok.* -> (\w+) "(.*)" in /#) else { continue }
            let f = String(m.3)
            switch m.1 {
            case "set_value": filled.insert(f)
            case "type": if filled.contains(f), m.2 == "TextField" { wrong = f }
            default: filled.remove(f)
            }
        }
        return wrong.map { "That text went into \"\($0)\", which you had already filled in. Use set_value to put \"\($0)\" right, and set_value with the id of the field the text belongs in." }
    }
    /// Nothing on the page may show how far a long job is, and a model loses count. Says how often a control with this name was used before in this request.
    static func counted(_ log: String, _ used: inout [String: Int]) -> String {
        log.split(separator: "\n", omittingEmptySubsequences: false).map { l -> String in
            guard let m = l.firstMatch(of: #/^\d+\. (?:click|press): ok.* -> (\w+ ".+") in /#), !m.1.hasPrefix("Text") else { return String(l) }
            let n = used[String(m.1), default: 0] + 1; used[String(m.1)] = n
            guard n > 1 else { return String(l) }
            let end = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
            return l + " (\(n)\(end) time in this request)"
        }.joined(separator: "\n")
    }
    /// What to check before a job of many equal steps is called finished. Nothing for work that was not repeated.
    static func tally(_ used: [String: Int], _ asked: String) -> (times: Int, text: String)? {
        guard let m = used.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), m.value > 2 else { return nil }
        return (m.value, "Not finished yet, check the number first. The user asked: \"\(asked)\" You have used \(m.key) \(m.value) times so far. If they asked for more, go on with the next one now. If that is all of them, call answer again, and never say a number you did not reach.")
    }
    static func leadsOn(_ log: String) -> Bool { log.contains("scroll: ok") || log.contains(#/(click|press): ok.* -> (TextField|TextArea|Row|RadioButton|Tab|MenuItem) /#) }
    static func notice(_ args: JSON, _ log: String, again: Bool) -> String {
        if ((args["actions"] as? [JSON])?.last?["type"] as? String) == "scroll" { return "Nothing moved: this is the end of the list, or the wrong place to scroll. Scroll back the other way, or with the pointer over the list." }
        if let m = log.split(separator: "\n").last(where: { $0.contains(": ok") })?.firstMatch(of: #/-> (\w+) "(.*)" in /#), log.contains("click: ok") || log.contains("press: ok") {
            if ["TextField", "TextArea"].contains(m.1) { return "The cursor is already in \"\(m.2)\". Type the text now, or go on with the next step." }
            if ["Row", "RadioButton", "Tab", "MenuItem"].contains(m.1) { return "\"\(m.2)\" is already selected. Go on with the next step, or call answer if that was the last one." }
        }
        if ((args["actions"] as? [JSON])?.last?["type"] as? String) == "click", again { return "Clicking here does nothing. Clicking text does not copy it: if you can read what you need, go to where it belongs and type it. If the task is already done, call answer." }
        return again ? "You have done exactly this before and it changed nothing. If the task is already done, call answer. Otherwise do something different."
            : "Nothing changed on screen, so this step was not needed or cannot work. Compare the screenshot with the request: if it is already done, call answer now. Otherwise try another way."
    }
    /// Whether two screenshots look the same, ignoring the menu bar clock and a blinking cursor.
    static func same(_ a: String, _ b: String, by limit: Int = 40) -> Bool {
        if a == b { return true }
        guard let p = thumb(a), let q = thumb(b), p.count == q.count else { return false }
        return !zip(p, q).dropFirst(360 * 8).contains { abs(Int($0) - Int($1)) > limit }
    }
    private static func thumb(_ s: String) -> [UInt8]? {
        guard let c = s.firstIndex(of: ","), let d = Data(base64Encoded: String(s[s.index(after: c)...])), let src = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = 360, h = 232; var px = [UInt8](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { m -> Bool in
            guard let g = CGContext(data: m.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            g.interpolationQuality = .medium; g.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        return ok ? px : nil
    }
}
