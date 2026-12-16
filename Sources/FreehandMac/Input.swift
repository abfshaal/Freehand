import AppKit
import FreehandCore

/// Synthetic mouse and keyboard. Every event carries a tag so the takeover monitor can tell ours from the user's.
public enum Input {
    public static let tag: Int64 = 0x46524545
    private static let source: CGEventSource? = { let s = CGEventSource(stateID: .privateState); s?.localEventsSuppressionInterval = 0; return s }()
    private static func post(_ e: CGEvent?, _ flags: CGEventFlags = []) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: tag); e.flags = flags; e.post(tap: .cghidEventTap)
    }
    private static func nap(_ ms: UInt32) { usleep(ms * 1000) }

    static func mouse(_ t: CGEventType, _ p: CGPoint, _ b: CGMouseButton = .left, clicks: Int = 1, flags: CGEventFlags = []) {
        let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: b)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)); post(e, flags)
    }
    static func glide(to p: CGPoint, type: CGEventType = .mouseMoved, stop: StopFlag, steps: Int = 6) throws {
        let from = CGEvent(source: nil)?.location ?? p
        for i in 1...steps {
            if stop.isSet { throw Stopped() }
            let t = Double(i) / Double(steps), e = t * t * (3 - 2 * t)
            mouse(type, CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)); nap(8)
        }
    }
    nonisolated(unsafe) static var dragging = false
    /// Borrows the real cursor for a moment and puts it back where the user had it.
    private static func borrow(_ work: () throws -> Void) rethrows {
        let home = CGEvent(source: nil)?.location
        defer { if let home { CGWarpMouseCursorPosition(home); CGAssociateMouseAndMouseCursorPosition(1) } }
        try work()
    }
    static func click(_ p: CGPoint, button: String?, count: Int, flags: CGEventFlags, stop: StopFlag) throws { try borrow {
        try glide(to: p, stop: stop, steps: 3)
        let (b, d, u): (CGMouseButton, CGEventType, CGEventType) = switch button {
        case "right": (.right, .rightMouseDown, .rightMouseUp)
        case "middle": (.center, .otherMouseDown, .otherMouseUp)
        default: (.left, .leftMouseDown, .leftMouseUp)
        }
        for i in 1...count { mouse(d, p, b, clicks: i, flags: flags); nap(60); mouse(u, p, b, clicks: i, flags: flags); if i < count { nap(40) } }
        nap(30)
    } }
    static func drag(from a: CGPoint, to b: CGPoint, flags: CGEventFlags, stop: StopFlag) throws { try borrow {
        dragging = true; defer { dragging = false }
        try glide(to: a, stop: stop)
        mouse(.leftMouseDown, a, flags: flags); nap(80)
        defer { mouse(.leftMouseUp, CGEvent(source: nil)?.location ?? b, flags: flags) } // never leave the button held
        try glide(to: b, type: .leftMouseDragged, stop: stop, steps: 24); nap(80)
    } }
    static func scroll(at p: CGPoint, dx: Double, dy: Double, stop: StopFlag) throws { try borrow {
        try glide(to: p, stop: stop, steps: 3)
        let n = 8
        for _ in 0..<n {
            if stop.isSet { throw Stopped() }
            func part(_ v: Double) -> Int32 { Int32(max(-2000, min(2000, (-v / Double(n)).rounded()))) }
            post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: part(dy), wheel2: part(dx), wheel3: 0)); nap(12)
        }
        nap(30)
    } }
    static func key(_ k: KeyChord) {
        var f = k.flags
        if (123...126).contains(k.code) { f.insert([.maskNumericPad, .maskSecondaryFn]) } // real arrow keys carry these
        post(CGEvent(keyboardEventSource: source, virtualKey: k.code, keyDown: true), f); nap(12)
        post(CGEvent(keyboardEventSource: source, virtualKey: k.code, keyDown: false), f); nap(25)
    }
    static func type(_ text: String, stop: StopFlag) throws {
        var chunk: [UInt16] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk); post(e)
            }
            chunk = []; nap(8)
        }
        for ch in text {
            if stop.isSet { throw Stopped() }
            if ch.isNewline { flush(); key(KeyMap.parse("return")!) }
            else if ch == "\t" { flush(); key(KeyMap.parse("tab")!) }
            else { let u = Array(String(ch).utf16); if chunk.count + u.count > 16 { flush() }; chunk += u }
        }
        flush()
    }
    static func media(_ code: Int32) {
        for down in [true, false] {
            let data = (Int(code) << 16) | ((down ? 0xA : 0xB) << 8)
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                                       timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)
            e?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// Watches for the real user clicking, scrolling or typing, or pressing Escape. Just moving the mouse is fine.
/// While Freehand is busy, Escape is kept from the app in front, where it could cancel something else.
public final class TakeoverMonitor: @unchecked Sendable {
    public var onTakeover: ((String) -> Void)?
    private let lock = NSLock()
    private var armed = false, catchEscape = false, swallowUp = false, travel = 0.0, tap: CFMachPort?
    public init() {}

    /// escape: catch Esc even when the mouse is free to move, as while asking for permission.
    public func arm(_ on: Bool, escape: Bool? = nil) { lock.withLock { armed = on; catchEscape = escape ?? on; travel = 0 } }

    /// True only if events are really being watched. A tap made before permission was granted exists but stays dead.
    public var isLive: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @discardableResult public func start() -> Bool {
        if isLive { return true }
        if let old = tap { CFMachPortInvalidate(old); tap = nil }
        guard AXIsProcessTrusted() else { return false }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .keyDown, .keyUp, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, e, me in
            Unmanaged<TakeoverMonitor>.fromOpaque(me!).takeUnretainedValue().seen(type, e) ? nil : Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        // Its own thread: a busy interface must never hold up the user's keyboard and mouse.
        let t = Thread { CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes); CFRunLoopRun() }
        t.qualityOfService = .userInteractive; t.start()
        CGEvent.tapEnable(tap: tap, enable: true)
        return isLive
    }

    /// Returns true to keep the event from other apps.
    private func seen(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return false }
        guard e.getIntegerValueField(.eventSourceUserData) != Input.tag else { return false }
        if type == .keyDown || type == .keyUp, e.getIntegerValueField(.keyboardEventKeycode) == 53 {
            let (eat, fire) = lock.withLock { () -> (Bool, Bool) in
                if type == .keyUp { defer { swallowUp = false }; return (swallowUp, false) }
                if catchEscape { swallowUp = true; catchEscape = false; armed = false; return (true, true) }
                return (swallowUp, false) // key repeat
            }
            if fire { onTakeover?("Escape") }
            return eat
        }
        if type == .keyUp { return false }
        let why: String? = lock.withLock {
            guard armed else { return nil }
            switch type {
            case .mouseMoved, .leftMouseDragged:
                guard Input.dragging else { return nil } // the user's mouse stays theirs, except while we hold something
                travel += abs(e.getDoubleValueField(.mouseEventDeltaX)) + abs(e.getDoubleValueField(.mouseEventDeltaY))
                return travel > 60 ? "you moved the mouse" : nil // ignore a nudge of the desk
            case .keyDown:
                return e.flags.isSuperset(of: [.maskControl, .maskAlternate]) ? nil : "you started typing" // our own hotkeys
            default: return "you used the mouse"
            }
        }
        if let why { arm(false); onTakeover?(why) }
        return false
    }
}
