import AppKit
import SwiftUI

/// Freehand's own pointer, so its work can be followed while the real mouse stays with the user.
/// Core Animation draws it, so it stays smooth while the app is busy, and it arrives exactly when it is told to: the click waits for it, never longer.
@MainActor final class Pointer {
    private let panel: NSPanel
    private let stage = CALayer(), hand = CALayer(), body = CALayer(), arrow = CAShapeLayer(), halo = CAGradientLayer()
    private let tag = CALayer(), text = CATextLayer(), caret = CALayer()
    private let trail: [(layer: CAShapeLayer, lag: Double)]
    private var label = "", shown = false, turn = 0
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    nonisolated static let light = NSColor(srgbRed: 0.35, green: 0.78, blue: 1, alpha: 1), deep = NSColor(srgbRed: 0.04, green: 0.39, blue: 0.98, alpha: 1)

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.hidesOnDeactivate = false
        panel.level = .screenSaver // above menus, so a click on a menu item is visible too
        panel.ignoresMouseEvents = true // clicks go straight through it
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let v = NSView(); v.wantsLayer = true; panel.contentView = v
        trail = [(14.0, 0.16, 0.36), (8.0, 0.32, 0.26), (3.5, 0.85, 0.17)].map { width, alpha, lag in // widest lingers longest, so the tail tapers
            let l = CAShapeLayer(); l.fillColor = nil; l.lineCap = .round; l.lineWidth = width; l.opacity = 0
            l.strokeColor = Pointer.light.withAlphaComponent(alpha).cgColor
            return (l, lag)
        }
        v.layer?.addSublayer(stage)
        trail.forEach { stage.addSublayer($0.layer) }
        stage.addSublayer(hand)
        draw()
    }

    private func draw() {
        halo.type = .radial; halo.startPoint = CGPoint(x: 0.5, y: 0.5); halo.endPoint = CGPoint(x: 1, y: 1)
        halo.colors = [Self.light.withAlphaComponent(0.55).cgColor, Self.light.withAlphaComponent(0.18).cgColor, Self.light.withAlphaComponent(0).cgColor]; halo.locations = [0, 0.45, 1]
        halo.frame = CGRect(x: -26, y: -54, width: 80, height: 80); halo.opacity = 0.5

        // The tip is at 0,0; layers count upwards.
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 8.8, y: -24.5), CGPoint(x: 13.2, y: -13.2), CGPoint(x: 24.5, y: -8.8)]); p.closeSubpath()
        arrow.path = p; arrow.fillColor = NSColor.white.cgColor; arrow.strokeColor = NSColor.white.cgColor; arrow.lineWidth = 5.5; arrow.lineJoin = .round
        arrow.shadowColor = NSColor.black.cgColor; arrow.shadowOpacity = 0.35; arrow.shadowRadius = 4; arrow.shadowOffset = CGSize(width: 0, height: -2)
        let inside = CAShapeLayer(); inside.path = p; inside.lineWidth = 1.5; inside.lineJoin = .round; inside.strokeColor = NSColor.black.cgColor
        inside.position = CGPoint(x: 2, y: 27)
        let fill = CAGradientLayer(); fill.frame = CGRect(x: -2, y: -27, width: 29, height: 29)
        fill.colors = [Self.light.cgColor, Self.deep.cgColor]; fill.startPoint = CGPoint(x: 0, y: 1); fill.endPoint = CGPoint(x: 0.8, y: 0.2); fill.mask = inside
        let art = CALayer(); art.setAffineTransform(CGAffineTransform(scaleX: 1.2, y: 1.2)); art.addSublayer(arrow); art.addSublayer(fill); body.addSublayer(art)
        fill.contentsScale = 2

        text.fontSize = 12.5; text.font = Self.font; text.foregroundColor = NSColor.white.cgColor
        caret.backgroundColor = NSColor.white.cgColor; caret.cornerRadius = 1
        tag.backgroundColor = Self.deep.cgColor; tag.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor; tag.borderWidth = 1; tag.opacity = 0
        tag.shadowColor = NSColor.black.cgColor; tag.shadowOpacity = 0.25; tag.shadowRadius = 4; tag.shadowOffset = CGSize(width: 0, height: -2)
        tag.addSublayer(text); tag.addSublayer(caret)
        hand.addSublayer(halo); hand.addSublayer(tag); hand.addSublayer(body); hand.opacity = 0
    }
    private static let font: NSFont = {
        let f = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12.5) } ?? f
    }()

    /// p is in global points with a top-left origin. The pointer is there after exactly time seconds.
    func go(to p: CGPoint, _ label: String, _ time: Double, click: Bool) {
        guard let s = NSScreen.screens.first else { return }
        func up(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: s.frame.height - q.y) }
        turn += 1
        let end = up(p), now: Double
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        if panel.frame != s.frame { panel.setFrame(s.frame, display: false) }
        stage.frame = CGRect(origin: .zero, size: s.frame.size)
        for l in [stage, text, tag, arrow, hand] { l.contentsScale = s.backingScaleFactor }
        now = stage.convertTime(CACurrentMediaTime(), from: nil)
        let start: CGPoint
        if shown { start = hand.presentation()?.position ?? hand.position } else { // set off from the real mouse
            shown = true; start = up(CGEvent(source: nil)?.location ?? p)
            panel.orderFrontRegardless(); hand.removeAllAnimations()
            hand.add(Self.animation("opacity", [0, 1], 0.12), forKey: "fade")
            if !still { body.add(Self.animation("transform.scale", [0.3, 1.12, 1], 0.28), forKey: "appear") }
        }
        hand.opacity = 1; hand.position = end
        let d = hypot(end.x - start.x, end.y - start.y)
        if time > 0, d > 1 { travel(start, end, d, time, now, straight: label == "Dragging") }
        if click { press(end, now + time) }
        write(label, end, s.frame.size)
        if !still, halo.animation(forKey: "breathe") == nil {
            let a = Self.animation("opacity", [0.35, 0.8], 1.1); a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); halo.add(a, forKey: "breathe")
        }
    }

    /// A slight arc, like a hand makes, with a tail of light and a lean into the direction of travel.
    private func travel(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat, _ time: Double, _ now: Double, straight: Bool) {
        let path = CGMutablePath(); path.move(to: a)
        if straight || still { path.addLine(to: b) } else {
            let bend = min(90, d * 0.14) * (b.x >= a.x ? 1 : -1), n = CGPoint(x: -(b.y - a.y) / d, y: (b.x - a.x) / d)
            func at(_ t: CGFloat, _ k: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t + n.x * bend * k, y: a.y + (b.y - a.y) * t + n.y * bend * k) }
            path.addCurve(to: b, control1: at(0.3, 1.1), control2: at(0.75, 0.9))
        }
        let ease = CAMediaTimingFunction(controlPoints: 0.35, 0, 0.15, 1)
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path; move.calculationMode = .paced; move.duration = time; move.timingFunction = ease
        hand.add(move, forKey: "move")
        guard !still else { return }

        let lean = max(-1, min(1, (b.x - a.x) / 500)) * -0.32
        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        tilt.values = [0, lean, lean * 0.8, -lean * 0.4, lean * 0.12, 0]; tilt.duration = time + 0.4
        tilt.keyTimes = [0, 0.35 * time, 0.75 * time, time + 0.12, time + 0.26, time + 0.4].map { NSNumber(value: $0 / (time + 0.4)) }
        tilt.calculationMode = .cubic; body.add(tilt, forKey: "tilt")

        guard d > 40 else { return }
        for (l, lag) in trail {
            l.path = path
            let head = Self.animation("strokeEnd", [0, 1], time), tail = Self.animation("strokeStart", [0, 1], time + lag)
            head.timingFunction = ease; tail.timingFunction = ease
            let fade = Self.animation("opacity", [1, 1, 0], time + lag)
            head.beginTime = 0.003; head.fillMode = .both // never ahead of the tip
            let g = CAAnimationGroup(); g.animations = [head, tail, fade]; g.duration = time + lag; l.add(g, forKey: "trail")
        }
    }

    /// The pointer dips and two rings spread from its tip at the moment of the click.
    private func press(_ p: CGPoint, _ at: Double) {
        let dip = Self.animation("transform.scale", [1, 0.76, 1.1, 1], 0.34)
        dip.beginTime = body.convertTime(at, from: stage); body.add(dip, forKey: "press")
        for (size, delay, width) in [(54.0, 0.0, 3.5), (88.0, 0.07, 2.0)] {
            let r = CAShapeLayer(); r.path = CGPath(ellipseIn: CGRect(x: -size / 2, y: -size / 2, width: size, height: size), transform: nil)
            r.position = p; r.lineWidth = width; r.strokeColor = (delay == 0 ? Self.deep : Self.light).cgColor; r.opacity = 0
            r.fillColor = Self.light.withAlphaComponent(delay == 0 ? 0.35 : 0).cgColor
            stage.insertSublayer(r, below: hand)
            let grow = Self.animation("transform.scale", [still ? 1 : 0.15, 1], 0.5), fade = Self.animation("opacity", [1, 0], 0.5)
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.3, 1)
            let g = CAAnimationGroup(); g.animations = [grow, fade]; g.duration = 0.5; g.beginTime = at + delay
            CATransaction.begin(); CATransaction.setCompletionBlock { r.removeFromSuperlayer() }; r.add(g, forKey: "ring"); CATransaction.commit()
        }
    }

    private func write(_ s: String, _ p: CGPoint, _ screen: CGSize) {
        let old = tag.presentation()?.opacity ?? tag.opacity
        defer { label = s }
        guard !s.isEmpty else {
            tag.opacity = 0; if old > 0 { tag.add(Self.animation("opacity", [old, 0], 0.15), forKey: "fade") }
            return
        }
        let typing = s == "Typing", size = (s as NSString).size(withAttributes: [.font: Self.font])
        let w = min(260, ceil(size.width) + 1), h = ceil(size.height), full = CGSize(width: w + (typing ? 27 : 20), height: h + 10)
        text.string = s; text.truncationMode = .end; text.frame = CGRect(x: 10, y: 5, width: w, height: h)
        caret.isHidden = !typing; caret.frame = CGRect(x: 10 + w + 4, y: 7, width: 2, height: h - 4)
        // Beside the pointer, on whichever side has room.
        let left = p.x + 28 + full.width > screen.width, above = p.y - 31 - full.height < 0
        tag.bounds = CGRect(origin: .zero, size: full); tag.cornerRadius = full.height / 2
        tag.shadowPath = CGPath(roundedRect: tag.bounds, cornerWidth: full.height / 2, cornerHeight: full.height / 2, transform: nil)
        tag.position = CGPoint(x: left ? -10 - full.width / 2 : 24 + full.width / 2, y: above ? 12 + full.height / 2 : -31 - full.height / 2)
        tag.opacity = 1
        if typing, !still, caret.animation(forKey: "blink") == nil {
            let a = Self.animation("opacity", [1, 1, 0, 0], 0.9); a.calculationMode = .discrete; a.keyTimes = [0, 0.5, 0.5, 1]; a.repeatCount = .infinity; caret.add(a, forKey: "blink")
        }
        if s != label || old == 0 {
            tag.add(Self.animation("opacity", [0, 1], 0.15), forKey: "fade")
            if !still { tag.add(Self.animation("transform.scale", [0.6, 1.05, 1], 0.26), forKey: "pop") }
        }
    }
    func clearLabel() { CATransaction.begin(); CATransaction.setDisableActions(true); write("", hand.position, .zero); CATransaction.commit() }

    func leave() {
        guard shown else { return }
        shown = false; turn += 1; let mine = turn
        CATransaction.begin(); CATransaction.setDisableActions(true)
        hand.opacity = 0; hand.add(Self.animation("opacity", [1, 0], 0.22), forKey: "fade")
        if !still { body.add(Self.animation("transform.scale", [1, 0.5], 0.22), forKey: "appear") }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.turn == mine else { return } // it was called back meanwhile
            self.panel.orderOut(nil); self.halo.removeAllAnimations(); self.caret.removeAllAnimations()
        }
    }

    private static func animation(_ key: String, _ values: [Any], _ time: Double) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key); a.values = values; a.duration = time; a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return a
    }
}
