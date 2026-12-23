import AppKit
import SwiftUI

/// What the notch says: how it is going on the top line, and the words underneath.
struct NotchText: Equatable {
    var status = "", words = "", note = "", esc = false

    init(_ mode: OverlayState.Mode, _ title: String, _ detail: String) {
        let parts = detail.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        esc = parts.contains("Esc to stop")
        let rest = parts.filter { $0 != "Esc to stop" }
        switch mode {
        case .listening, .busy:
            if title == "Listening" { status = title; note = rest.joined(separator: "  ·  ") } else {
                status = rest.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? (mode == .busy ? "Working" : "Listening"); words = title
            }
        case .done, .error, .idle:
            if title.count <= 26 { status = title } else { status = mode == .error ? "Needs attention" : "Done"; words = title }
            note = detail
        }
        if words.count > 170 { words = mode == .listening ? "…" + words.suffix(165).drop { $0 != " " }.dropFirst() : words.prefix(165) + "…" } // while talking, the newest words matter
    }
    var isTall: Bool { !words.isEmpty || !note.isEmpty }
}

/// How loud it is now and was a moment ago. Apart from the rest, so that sound redraws only the bars.
@MainActor final class SoundLevel: ObservableObject {
    @Published private(set) var recent: [CGFloat] = [0, 0, 0, 0]
    private var last = Date.distantPast
    func add(_ l: Float) {
        guard Date().timeIntervalSince(last) > 0.045 else { return }
        last = Date()
        let v = CGFloat(max(0, min(1, l))), q = v < 0.04 ? 0 : (v * 20).rounded() / 20
        if q > 0 || recent.contains(where: { $0 > 0 }) { recent = [q] + recent.dropLast() } // silence draws nothing
    }
}

/// Hangs from the top edge: square where it meets the edge, flared into it, round below.
struct NotchShape: Shape {
    var radius: CGFloat
    private let flare: CGFloat = 8
    init(radius: CGFloat) { self.radius = radius }
    var animatableData: CGFloat { get { radius } set { radius = newValue } }
    func path(in r: CGRect) -> Path {
        let f = min(flare, r.height / 2), c = max(0, min(radius, r.height - f, r.width / 2 - f))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + f, y: r.minY + f), control: CGPoint(x: r.minX + f, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + f, y: r.maxY - c))
        p.addArc(tangent1End: CGPoint(x: r.minX + f, y: r.maxY), tangent2End: CGPoint(x: r.minX + f + c, y: r.maxY), radius: c)
        p.addLine(to: CGPoint(x: r.maxX - f - c, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.maxX - f, y: r.maxY), tangent2End: CGPoint(x: r.maxX - f, y: r.maxY - c), radius: c)
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - f, y: r.minY))
        return p
    }
}

/// A turning arc. Only this redraws while the model thinks.
private struct Spinner: View {
    let still: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 40, paused: still)) { t in
            Circle().inset(by: 1.5).stroke(AngularGradient(colors: [.notchBlue.opacity(0.08), .notchBlue], center: .center), lineWidth: 2.5)
                .rotationEffect(.degrees(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) * 400))
        }
    }
}

private struct Check: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.width * 0.27, y: r.height * 0.52))
        p.addLine(to: CGPoint(x: r.width * 0.44, y: r.height * 0.68)); p.addLine(to: CGPoint(x: r.width * 0.74, y: r.height * 0.34))
        return p
    }
}
private struct Tick: View {
    @State private var drawn = false
    var body: some View {
        ZStack {
            Circle().fill(Color.notchGreen)
            Check().trim(from: 0, to: drawn ? 1 : 0).stroke(.black, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }.onAppear { withAnimation(.easeOut(duration: 0.3).delay(0.12)) { drawn = true } }
    }
}

private struct Bars: View {
    @ObservedObject var sound: SoundLevel
    let color: Color
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<5, id: \.self) { i in // the middle bar is now; sound spreads outwards
                Capsule().fill(color).frame(width: 3, height: 3.5 + 13 * pow(sound.recent[abs(i - 2)], 0.7) * [0.7, 0.9, 1, 0.9, 0.7][i])
            }
        }.frame(height: 18).animation(.easeOut(duration: 0.12), value: sound.recent)
    }
}

extension Color {
    static let notchBlue = Color(nsColor: Pointer.light), notchGreen = Color(red: 0.30, green: 0.87, blue: 0.50), notchAmber = Color(red: 1, green: 0.69, blue: 0.25)
}

/// The black island at the top of the screen. On a Mac with a camera notch it grows out of that; elsewhere it hangs from the edge.
struct NotchView: View {
    @ObservedObject var s: OverlayState
    static let size = CGSize(width: 520, height: 290)
    private var color: Color { switch s.mode { case .done: .notchGreen; case .error: .notchAmber; default: .notchBlue } }
    private var text: NotchText { NotchText(s.mode, s.title, s.detail) }
    private var spring: Animation { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: 0.78) }

    var body: some View {
        let t = text, tall = t.isTall || !s.queue.isEmpty, camera = s.camera
        let width: CGFloat = tall ? max(400, camera + 170) : camera > 0 ? camera + 110 : 210
        let shape = NotchShape(radius: tall ? 22 : 13)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                icon.frame(width: 16, height: 16).geometryGroup()
                if camera == 0 { status(t) }
                Spacer(minLength: camera)
                side(t)
            }.frame(height: s.bar)
            if tall {
                VStack(alignment: .leading, spacing: 3) {
                    if camera > 0 { status(t) } // the camera is where it would be
                    if !t.words.isEmpty {
                        Text(t.words).font(.system(size: 14, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(s.mode == .busy ? 0.72 : 1)).lineSpacing(2).lineLimit(3)
                            .contentTransition(.opacity)
                    }
                    if !t.note.isEmpty { Text(t.note).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.55)).lineLimit(2) }
                    if !s.queue.isEmpty { waiting.padding(.top, camera > 0 || t.isTall ? 6 : 0).transition(.opacity) }
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 1).padding(.bottom, 13).geometryGroup()
                .transition(.opacity)
            }
        }
        .opacity(s.isOpen ? 1 : 0)
        .padding(.horizontal, 22)
        .frame(width: width) // laid out in full from the start; opening only uncovers it
        .frame(width: s.isOpen ? width : max(camera, 120)).frame(height: s.isOpen ? nil : camera > 0 ? s.bar : 1, alignment: .top)
        .clipShape(shape)
        .background {
            shape.fill(.black)
                .overlay(shape.stroke(LinearGradient(colors: [.clear, color.opacity(0.7)], startPoint: UnitPoint(x: 0.5, y: 0.35), endPoint: .bottom), lineWidth: 1))
                .shadow(color: color.opacity(s.isOpen ? 0.28 : 0), radius: 12, y: 3).shadow(color: .black.opacity(s.isOpen ? 0.35 : 0), radius: 8, y: 3)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .animation(spring, value: s.isOpen).animation(s.isOpen ? spring : nil, value: t).animation(s.isOpen ? spring : nil, value: s.mode).animation(s.isOpen ? spring : nil, value: s.queue).animation(s.isOpen ? spring : nil, value: s.held)
        .environment(\.colorScheme, .dark)
    }

    /// What comes after this, so that the user can see it was heard.
    private var waiting: some View {
        VStack(alignment: .leading, spacing: 5) {
            Rectangle().fill(.white.opacity(0.14)).frame(height: 1).padding(.bottom, 2)
            ForEach(Array(s.queue.prefix(3).enumerated()), id: \.offset) { i, words in
                HStack(spacing: 8) {
                    Text("\(i + 1)").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(s.held ? Color.notchAmber : .notchBlue)
                        .frame(width: 16, height: 16).background(Circle().fill((s.held ? Color.notchAmber : .notchBlue).opacity(0.18)))
                    Text(words).font(.system(size: 12.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(i == 0 ? 0.85 : 0.6)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if i == 0 { Text(s.held ? "say “go on”" : "next").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(s.held ? Color.notchAmber : .white.opacity(0.4)).fixedSize() }
                }.transition(.move(edge: .top).combined(with: .opacity))
            }
            if s.queue.count > 3 { Text("and \(s.queue.count - 3) more").font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.45)).padding(.leading, 24) }
        }
    }

    @ViewBuilder private var icon: some View {
        ZStack {
            switch s.mode {
            case .busy: Spinner(still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion).transition(Self.swap)
            case .done: Tick().transition(Self.swap)
            case .error: Image(systemName: "exclamationmark.circle.fill").resizable().foregroundStyle(.black, Color.notchAmber).transition(Self.swap)
            case .listening, .idle: Image(systemName: "mic.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.notchBlue).transition(Self.swap)
            }
        }
    }
    private static let swap = AnyTransition.scale(scale: 0.4).combined(with: .opacity)

    private func status(_ t: NotchText) -> some View {
        ZStack(alignment: .leading) {
            Text(t.status).font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(t.words.isEmpty ? .white : color).lineLimit(1)
                .id(t.status).transition(.asymmetric(insertion: .offset(y: 8).combined(with: .opacity), removal: .offset(y: -8).combined(with: .opacity)))
        }.geometryGroup() // new words move along with the shape
    }
    @ViewBuilder private func side(_ t: NotchText) -> some View {
        if s.mode == .listening { Bars(sound: s.sound, color: .notchBlue).transition(.opacity) }
        else if s.mode == .busy, t.esc {
            KeyCap(key: "esc").transition(.opacity)
        }
    }
}
