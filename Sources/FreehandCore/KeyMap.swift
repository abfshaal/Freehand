import CoreGraphics
import Foundation

public struct KeyChord: Equatable, Sendable {
    public var code: UInt16
    public var flags: CGEventFlags
    public var name: String
}

extension CGEventFlags: @unchecked @retroactive Sendable {}

public enum KeyMap {
    static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "tab": 48, "space": 49, "`": 50, "delete": 51, "escape": 53, "f5": 96, "f6": 97, "f7": 98, "f3": 99,
        "f8": 100, "f9": 101, "f11": 103, "f10": 109, "f12": 111, "home": 115, "pageup": 116, "forwarddelete": 117,
        "f4": 118, "end": 119, "f2": 120, "pagedown": 121, "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
    static let aliases = ["enter": "return", "esc": "escape", "backspace": "delete", "del": "forwarddelete",
                          "plus": "=", "minus": "-", "arrowleft": "left", "arrowright": "right", "arrowup": "up",
                          "arrowdown": "down", "page_up": "pageup", "page_down": "pagedown", "comma": ",", "period": "."]
    static let mods: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "meta": .maskCommand, "super": .maskCommand,
        "shift": .maskShift, "opt": .maskAlternate, "option": .maskAlternate, "alt": .maskAlternate,
        "ctrl": .maskControl, "control": .maskControl, "fn": .maskSecondaryFn,
    ]

    public static func flags(_ names: [String]) -> CGEventFlags {
        names.reduce(into: CGEventFlags()) { if let m = mods[$1.lowercased()] { $0.insert(m) } }
    }

    /// "cmd+shift+t", and also the other ways models write it: "command t", "Cmd-Shift-T", "⌘T".
    public static func parse(_ s: String) -> KeyChord? {
        if let k = strict(s) { return k }
        var t = s.lowercased()
        for (a, b) in ["⌘": "cmd+", "⇧": "shift+", "⌥": "opt+", "⌃": "ctrl+"] { t = t.replacingOccurrences(of: a, with: b) }
        return strict(t.split(whereSeparator: { " +-_".contains($0) }).joined(separator: "+"))
    }
    static func strict(_ s: String) -> KeyChord? {
        var parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard var key = parts.popLast(), !key.isEmpty else { return nil }
        key = aliases[key] ?? key
        guard let code = codes[key] else { return nil }
        var f = CGEventFlags()
        for p in parts { guard let m = mods[p] else { return nil }; f.insert(m) }
        return KeyChord(code: code, flags: f, name: key)
    }
}

extension KeyChord {
    /// As macOS writes it in menus: ⇧⌘A.
    public var symbols: String {
        let mods: [(CGEventFlags, String)] = [(.maskSecondaryFn, "fn "), (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
        let keys = ["return": "Return", "escape": "Esc", "tab": "Tab", "space": "Space", "delete": "⌫", "forwarddelete": "⌦", "left": "←", "right": "→", "up": "↑", "down": "↓",
                    "home": "Home", "end": "End", "pageup": "Page Up", "pagedown": "Page Down"]
        return mods.filter { flags.contains($0.0) }.map(\.1).joined() + (keys[name] ?? name.uppercased())
    }
}
