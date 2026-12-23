import AppKit
import SwiftUI

@MainActor final class OverlayState: ObservableObject {
    enum Mode { case idle, listening, busy, done, error }
    @Published var mode = Mode.idle
    @Published var title = ""
    @Published var detail = ""
    /// Closed, it shrinks back into the edge of the screen.
    @Published var isOpen = false
    /// The width of the camera notch, 0 without one, and the height of the menu bar.
    @Published var camera: CGFloat = 0
    @Published var bar: CGFloat = 30
    /// What the user asked for that waits its turn, first one first, and whether it waits for a word from them.
    @Published var queue: [String] = []
    @Published var held = false
    let sound = SoundLevel()
}

private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

@MainActor final class Overlay {
    let state = OverlayState()
    /// What to show between events during a live conversation; nil hides the panel.
    var resting: (() -> Void)?
    private let notch: NSPanel, marks: NSPanel, pointer = Pointer()
    private let badge: NSPanel, badgeState = BadgeState()
    private var hideBadge: DispatchWorkItem?
    private var note: (panel: NSPanel, presence: Presence)?, hideNote: DispatchWorkItem?, hideHand: DispatchWorkItem?
    private var confirmPanel: NSPanel?, askPanel: NSPanel?, pending: ((Bool) -> Void)?, hide: DispatchWorkItem?, shut: DispatchWorkItem?, clear: DispatchWorkItem?

    private static func panel<V: View>(_ v: V, key: Bool = false) -> NSPanel {
        let p = (key ? KeyPanel.self : NSPanel.self).init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let h = NSHostingView(rootView: v); p.contentView = h; p.setContentSize(h.fittingSize)
        return p
    }
    private static func place(_ p: NSPanel, bottom: CGFloat) {
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        p.setFrameOrigin(CGPoint(x: f.midX - p.frame.width / 2, y: f.minY + bottom))
    }
    /// Flush with the top edge, over the menu bar, where a camera notch is or would be.
    private func placeNotch() {
        guard let s = NSScreen.screens.first else { return }
        let left = s.auxiliaryTopLeftArea?.width ?? 0, right = s.auxiliaryTopRightArea?.width ?? 0, inset = s.safeAreaInsets.top
        let camera = inset > 0 && left > 0 && right > 0 ? s.frame.width - left - right : 0
        let bar = inset > 0 ? inset : max(26, min(34, s.frame.maxY - s.visibleFrame.maxY))
        if state.camera != camera { state.camera = camera }
        if state.bar != bar { state.bar = bar }
        let o = CGPoint(x: s.frame.midX - notch.frame.width / 2, y: s.frame.maxY - notch.frame.height)
        if notch.frame.origin != o { notch.setFrameOrigin(o) }
    }
    private func openNotch() {
        shut?.cancel(); placeNotch()
        guard !notch.isVisible || !state.isOpen else { return }
        notch.orderFrontRegardless()
        DispatchQueue.main.async { [self] in if state.mode != .idle, !isConfirming { state.isOpen = true } } // drawn closed first, so that it grows
    }
    private func closeNotch(then: @escaping (Overlay) -> Void = { _ in }) {
        state.isOpen = false; shut?.cancel()
        let w = DispatchWorkItem { [weak self] in if let self { self.notch.orderOut(nil); then(self) } }
        shut = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    /// Where the eyes already are: the middle of the screen, a little above centre.
    private static func placeInMiddle(_ p: NSPanel) {
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        p.setFrameOrigin(CGPoint(x: f.midX - p.frame.width / 2, y: f.minY + f.height * 0.58 - p.frame.height / 2))
    }

    init() {
        notch = Self.panel(NotchView(s: state)); notch.ignoresMouseEvents = true // the agent clicks straight through it
        marks = Self.panel(Color.clear); marks.ignoresMouseEvents = true
        badge = Self.panel(BadgeView(s: badgeState)); badge.ignoresMouseEvents = true
    }

    /// p is in global points with a top-left origin.
    func point(_ p: CGPoint, _ label: String, _ time: Double, click: Bool) {
        pointer.go(to: p, label, time, click: click)
        restPointer(after: 12)
    }
    func showBadge(_ title: String, _ detail: String) {
        badgeState.set(title, detail); pointer.clearLabel()
        Self.place(badge, bottom: 140); badge.orderFrontRegardless(); hideBadge?.cancel()
        if !badgeState.isOpen { DispatchQueue.main.async { [self] in badgeState.isOpen = true } } // drawn away first, so that it arrives
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.badgeState.isOpen = false
            let gone = DispatchWorkItem { [weak self] in self?.badge.orderOut(nil) }
            self.hideBadge = gone; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: gone)
        }
        hideBadge = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
    }
    func restPointer(after t: Double = 1.2) {
        hideHand?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.pointer.leave() }
        hideHand = w; DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
    }

    func write(_ text: String) {
        clearNote()
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        let presence = Presence(), p = Self.panel(Note(text: text, presence: presence)), m = Note.margin - 14; p.ignoresMouseEvents = true
        p.setFrameOrigin(CGPoint(x: f.maxX - p.frame.width + m, y: f.maxY - p.frame.height + m)); p.orderFrontRegardless(); note = (p, presence)
        DispatchQueue.main.async { presence.isOpen = true }
        let w = DispatchWorkItem { [weak self] in self?.clearNote() }
        hideNote = w; DispatchQueue.main.asyncAfter(deadline: .now() + max(10, Double(text.count) / 9), execute: w)
    }
    func clearNote() {
        hideNote?.cancel()
        guard let n = note else { return }
        note = nil; n.presence.isOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { n.panel.orderOut(nil) }
    }

    func show(_ m: OverlayState.Mode, _ title: String, _ detail: String = "", hideAfter: Double? = nil) {
        hide?.cancel()
        state.mode = m; state.title = title; state.detail = detail
        if !isConfirming { openNotch() } // a question takes its place
        if let t = hideAfter {
            let w = DispatchWorkItem { [weak self] in
                if let r = self?.resting { r() } else { self?.hidePill() }
            }
            hide = w; DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
        }
    }

    func showQueue(_ words: [String], held: Bool) {
        if state.queue != words { state.queue = words }
        if state.held != held { state.held = held }
    }

    func hidePill() { hide?.cancel(); closeNotch { $0.state.mode = .idle } } // its words stay until it has shrunk away

    /// r is in global points with a top-left origin.
    func highlight(_ r: CGRect, _ text: String?) {
        guard let s = NSScreen.screens.first?.frame else { return }
        let box = r.insetBy(dx: -8, dy: -8)
        marks.setFrame(s, display: false)
        let presence = Presence()
        marks.contentView = NSHostingView(rootView: Marker(box: box, text: text, screen: s.size, presence: presence))
        marks.orderFrontRegardless(); DispatchQueue.main.async { presence.isOpen = true }
        clear?.cancel(); let w = DispatchWorkItem { [weak self] in self?.marks.orderOut(nil) }
        clear = w; DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    func confirm(_ reason: String, voice: Bool) async -> Bool {
        answer(false)
        return await withCheckedContinuation { c in
            pending = { c.resume(returning: $0) }
            let p = Self.panel(ConfirmView(reason: reason, voice: voice) { [weak self] in self?.answer($0) })
            confirmPanel = p; Self.placeInMiddle(p); closeNotch(); p.orderFrontRegardless()
            NSSound(named: "Tink")?.play() // heard even when the eyes are elsewhere
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self, weak p] in if let p, self?.confirmPanel === p { self?.answer(false) } }
        }
    }
    var isConfirming: Bool { pending != nil }
    func answer(_ yes: Bool) {
        confirmPanel?.orderOut(nil); confirmPanel = nil
        let p = pending; pending = nil
        if p != nil, state.mode != .idle { openNotch() }
        p?(yes)
    }

    func ask(_ done: @escaping (String) -> Void) {
        askPanel?.orderOut(nil)
        let p = Self.panel(AskView { [weak self] t in
            self?.askPanel?.orderOut(nil); self?.askPanel = nil // gone before the agent types anything
            if let t, !t.trimmingCharacters(in: .whitespaces).isEmpty { done(t) }
        }, key: true)
        askPanel = p; Self.place(p, bottom: 120); p.makeKeyAndOrderFront(nil)
    }
}
