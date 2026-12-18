import AppKit
import SwiftUI

@MainActor final class OverlayState: ObservableObject {
    enum Mode { case idle, listening, busy, done, error }
    @Published var mode = Mode.idle
    @Published var title = ""
    @Published var detail = ""
    @Published var level: Float = 0
}

private struct Pill: View {
    @ObservedObject var s: OverlayState
    var color: Color { switch s.mode { case .listening: .red; case .busy: .blue; case .done: .green; case .error: .orange; case .idle: .gray } }
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8).scaleEffect(s.mode == .listening ? 1 + CGFloat(s.level) : 1).animation(.easeOut(duration: 0.08), value: s.level)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                if !s.detail.isEmpty { Text(s.detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.15)))
        .frame(width: 400, height: 64, alignment: .top)
    }
}

/// The question that holds everything up, so it is large, in the middle of the screen. Its glow fades once as it appears, then it stays still.
private struct ConfirmView: View {
    let reason: String, voice: Bool, answer: (Bool) -> Void
    @State private var glow = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.system(size: 18, weight: .bold))
                Text("Freehand is waiting for your OK").font(.system(size: 17, weight: .bold))
            }.foregroundStyle(.orange)
            ScrollView { Text(reason).font(.system(size: 16, weight: .medium)).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if voice { Text("Say “yes” or “cancel”").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary) }
                Spacer(); Button("Cancel") { answer(false) }; Button("Allow  ⌃⌥Y") { answer(true) }.buttonStyle(.borderedProminent).tint(.orange)
            }.controlSize(.large)
        }.padding(20).frame(width: 520).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.orange.opacity(0.8), lineWidth: 2))
        .shadow(color: .orange.opacity(glow ? 0.6 : 0), radius: 18).shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        .padding(30) // room for the glow
        .onAppear { withAnimation(.easeOut(duration: 1.5)) { glow = false } }
    }
}

private struct AskView: View {
    @State private var text = ""
    @FocusState private var focused: Bool
    let submit: (String?) -> Void
    var body: some View {
        TextField("What should I do?", text: $text).textFieldStyle(.plain).font(.system(size: 18)).focused($focused)
            .onSubmit { submit(text) }.onExitCommand { submit(nil) }.onAppear { focused = true }
            .padding(18).frame(width: 560).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Information for the user. Freehand never speaks; it writes here.
private struct Note: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 17, weight: .medium)).lineSpacing(4).lineLimit(16).fixedSize(horizontal: false, vertical: true)
            .frame(width: 400, alignment: .leading).padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.15)))
    }
}

@MainActor private final class PointerState: ObservableObject { @Published var label = ""; @Published var clicks = 0 }
private struct Arrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: .zero)
        p.addLine(to: CGPoint(x: 0, y: r.height)); p.addLine(to: CGPoint(x: r.width * 0.32, y: r.height * 0.74)); p.addLine(to: CGPoint(x: r.width * 0.86, y: r.height * 0.7)); p.closeSubpath()
        return p
    }
}
/// Freehand's own pointer, so its work can be followed while the real mouse stays with the user. The tip is at 30,30.
private struct PointerView: View {
    @ObservedObject var s: PointerState
    @State private var ring = 1.0
    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle().stroke(.blue, lineWidth: 4).frame(width: 52, height: 52).scaleEffect(0.3 + ring * 0.7).opacity(1 - ring).offset(x: 4, y: 4)
            Arrow().fill(.blue).overlay(Arrow().stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))).frame(width: 24, height: 31).shadow(radius: 3, y: 1).offset(x: 30, y: 30)
            if !s.label.isEmpty { Text(s.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5).background(.blue, in: Capsule()).offset(x: 52, y: 58) }
        }.frame(width: 340, height: 100, alignment: .topLeading)
        .onChange(of: s.clicks) { _, _ in ring = 0; withAnimation(.easeOut(duration: 0.4)) { ring = 1 } }
    }
}

@MainActor private final class BadgeState: ObservableObject { @Published var title = ""; @Published var detail = "" }
/// Shortcuts and other actions that happen nowhere in particular.
private struct BadgeView: View {
    @ObservedObject var s: BadgeState
    var body: some View {
        VStack(spacing: 4) {
            Text(s.title).font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
            if !s.detail.isEmpty { Text(s.detail).font(.system(size: 14, weight: .medium)).opacity(0.85).lineLimit(1) }
        }
        .foregroundStyle(.white).padding(.horizontal, 24).padding(.vertical, 12)
        .background(.blue, in: RoundedRectangle(cornerRadius: 16)).shadow(radius: 5, y: 2)
        .frame(width: 520, height: 96)
    }
}

private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

@MainActor final class Overlay {
    let state = OverlayState()
    /// What to show between events during a live conversation; nil hides the panel.
    var resting: (() -> Void)?
    private let pill: NSPanel, marks: NSPanel, hand: NSPanel, handState = PointerState()
    private let badge: NSPanel, badgeState = BadgeState()
    private var hideBadge: DispatchWorkItem?
    private var note: NSPanel?, hideNote: DispatchWorkItem?, hideHand: DispatchWorkItem?
    private var confirmPanel: NSPanel?, askPanel: NSPanel?, pending: ((Bool) -> Void)?, hide: DispatchWorkItem?, clear: DispatchWorkItem?

    private static func panel<V: View>(_ v: V, key: Bool = false) -> NSPanel {
        let p = (key ? KeyPanel.self : NSPanel.self).init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let h = NSHostingView(rootView: v); p.contentView = h; p.setContentSize(h.fittingSize)
        return p
    }
    private static func place(_ p: NSPanel, bottom: CGFloat) {
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        p.setFrameOrigin(CGPoint(x: f.midX - p.frame.width / 2, y: f.minY + bottom))
    }
    private static func placeAtTop(_ p: NSPanel) {
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        p.setFrameOrigin(CGPoint(x: f.midX - p.frame.width / 2, y: f.maxY - p.frame.height - 6))
    }

    /// Where the eyes already are: the middle of the screen, a little above centre.
    private static func placeInMiddle(_ p: NSPanel) {
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        p.setFrameOrigin(CGPoint(x: f.midX - p.frame.width / 2, y: f.minY + f.height * 0.58 - p.frame.height / 2))
    }

    init() {
        pill = Self.panel(Pill(s: state)); pill.ignoresMouseEvents = true // the agent clicks straight through it
        marks = Self.panel(Color.clear); marks.ignoresMouseEvents = true
        hand = Self.panel(PointerView(s: handState)); hand.ignoresMouseEvents = true
        badge = Self.panel(BadgeView(s: badgeState)); badge.ignoresMouseEvents = true
        hand.level = .screenSaver // above menus, so a click on a menu item is visible too
    }

    /// p is in global points with a top-left origin.
    func point(_ p: CGPoint, _ label: String, _ time: Double, click: Bool) {
        guard let s = NSScreen.screens.first?.frame else { return }
        func origin(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x - 30, y: s.height - q.y + 30 - hand.frame.height) }
        hideHand?.cancel()
        if !hand.isVisible { // set off from the real mouse
            hand.setFrameOrigin(origin(CGEvent(source: nil)?.location ?? p)); hand.alphaValue = 1; hand.orderFrontRegardless()
        }
        handState.label = label; hand.alphaValue = 1
        NSAnimationContext.runAnimationGroup { c in
            c.duration = time; c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            hand.animator().setFrame(CGRect(origin: origin(p), size: hand.frame.size), display: true) // setFrameOrigin does not animate
        }
        if click { DispatchQueue.main.asyncAfter(deadline: .now() + time) { self.handState.clicks += 1 } }
        restPointer(after: 12)
    }
    func showBadge(_ title: String, _ detail: String) {
        badgeState.title = title; badgeState.detail = detail; handState.label = ""
        Self.place(badge, bottom: 140); badge.orderFrontRegardless()
        hideBadge?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.badge.orderOut(nil) }
        hideBadge = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
    }
    func restPointer(after t: Double = 1.2) {
        hideHand?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hand.orderOut(nil) }
        hideHand = w; DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
    }

    func write(_ text: String) {
        clearNote()
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        let p = Self.panel(Note(text: text)); p.ignoresMouseEvents = true
        p.setFrameOrigin(CGPoint(x: f.maxX - p.frame.width - 20, y: f.maxY - p.frame.height - 20)); p.orderFrontRegardless(); note = p
        let w = DispatchWorkItem { [weak self] in self?.clearNote() }
        hideNote = w; DispatchQueue.main.asyncAfter(deadline: .now() + max(10, Double(text.count) / 9), execute: w)
    }
    func clearNote() { hideNote?.cancel(); note?.orderOut(nil); note = nil }

    func show(_ m: OverlayState.Mode, _ title: String, _ detail: String = "", hideAfter: Double? = nil) {
        hide?.cancel()
        state.mode = m; state.title = title; state.detail = detail
        Self.placeAtTop(pill); if !isConfirming { pill.orderFrontRegardless() } // a question takes its place
        if let t = hideAfter {
            let w = DispatchWorkItem { [weak self] in
                if let r = self?.resting { r() } else { self?.pill.orderOut(nil); self?.state.mode = .idle }
            }
            hide = w; DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
        }
    }

    func hidePill() { hide?.cancel(); pill.orderOut(nil); state.mode = .idle }

    /// r is in global points with a top-left origin.
    func highlight(_ r: CGRect, _ text: String?) {
        guard let s = NSScreen.screens.first?.frame else { return }
        let box = r.insetBy(dx: -8, dy: -8)
        marks.setFrame(s, display: false)
        marks.contentView = NSHostingView(rootView: ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12).stroke(.orange, lineWidth: 4).shadow(radius: 4).frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
            if let text { Text(text).font(.system(size: 15, weight: .semibold)).padding(8).background(.orange, in: RoundedRectangle(cornerRadius: 8)).foregroundStyle(.black)
                .offset(x: box.minX, y: box.maxY + 60 > s.height ? box.minY - 44 : box.maxY + 8) }
        }.frame(width: s.width, height: s.height, alignment: .topLeading).ignoresSafeArea())
        marks.orderFrontRegardless()
        clear?.cancel(); let w = DispatchWorkItem { [weak self] in self?.marks.orderOut(nil) }
        clear = w; DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    func confirm(_ reason: String, voice: Bool) async -> Bool {
        answer(false)
        return await withCheckedContinuation { c in
            pending = { c.resume(returning: $0) }
            let p = Self.panel(ConfirmView(reason: reason, voice: voice) { [weak self] in self?.answer($0) })
            confirmPanel = p; Self.placeInMiddle(p); pill.orderOut(nil); p.orderFrontRegardless()
            NSSound(named: "Tink")?.play() // heard even when the eyes are elsewhere
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self, weak p] in if let p, self?.confirmPanel === p { self?.answer(false) } }
        }
    }
    var isConfirming: Bool { pending != nil }
    func answer(_ yes: Bool) {
        confirmPanel?.orderOut(nil); confirmPanel = nil
        let p = pending; pending = nil
        if p != nil, state.mode != .idle { pill.orderFrontRegardless() }
        p?(yes)
    }

    func ask(_ done: @escaping (String) -> Void) {
        askPanel?.orderOut(nil)
        let p = Self.panel(AskView { [weak self] t in
            self?.askPanel?.orderOut(nil); self?.askPanel = nil // gone before the agent types anything
            if let t, !t.trimmingCharacters(in: .whitespaces).isEmpty { done(t) }
        }, key: true)
        askPanel = p; Self.place(p, bottom: 150); p.makeKeyAndOrderFront(nil)
    }
}
