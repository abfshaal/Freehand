import AppKit
import SwiftUI

/// The look shared by Freehand's own windows: dark like the notch, soft cards, one blue.
extension Color {
    static let page = Color(red: 0.075, green: 0.08, blue: 0.095), side = Color(red: 0.05, green: 0.053, blue: 0.065)
    static let cardFill = Color.white.opacity(0.055), cardEdge = Color.white.opacity(0.08)
}
struct SoftButton: ButtonStyle {
    var strong = false
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: .semibold, design: .rounded)).lineLimit(1).fixedSize()
            .foregroundStyle(strong ? Color.black : .white).padding(.horizontal, 13).frame(height: 27)
            .background(strong ? Color.notchBlue : .white.opacity(over ? 0.2 : 0.12), in: Capsule()).contentShape(Capsule())
            .opacity(enabled ? 1 : 0.4).brightness(c.isPressed ? -0.12 : 0).scaleEffect(c.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: c.isPressed).animation(.easeOut(duration: 0.12), value: over).onHover { over = $0 }
    }
}
struct CardBox: GroupBoxStyle {
    func makeBody(configuration c: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            c.label.font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { c.content }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Color.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.cardEdge))
        }
    }
}
extension View {
    func freehandLook() -> some View {
        fontDesign(.rounded).groupBoxStyle(CardBox()).buttonStyle(SoftButton()).tint(.notchBlue).background(Color.page.ignoresSafeArea()).environment(\.colorScheme, .dark)
    }
}
extension NSWindow {
    func dress() { appearance = NSAppearance(named: .darkAqua); backgroundColor = NSColor(Color.page); titlebarAppearsTransparent = true }
}

/// The pointer's shape, for windows.
struct FreehandMark: View {
    var size: CGFloat = 40
    private struct Arrow: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path(); p.move(to: .zero)
            for (x, y) in [(0.36, 1.0), (0.54, 0.54), (1.0, 0.36)] { p.addLine(to: CGPoint(x: r.width * x, y: r.height * y)) }
            p.closeSubpath(); return p
        }
    }
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(.black)
            .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.15), .notchBlue.opacity(0.7)], startPoint: .top, endPoint: .bottom)))
            .overlay {
                Arrow().fill(LinearGradient(colors: [.notchBlue, Color(nsColor: Pointer.deep)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Arrow().stroke(.white, style: StrokeStyle(lineWidth: size * 0.05, lineJoin: .round))).frame(width: size * 0.46, height: size * 0.46)
            }
            .frame(width: size, height: size).shadow(color: .notchBlue.opacity(0.3), radius: size * 0.2).accessibilityHidden(true)
    }
}
