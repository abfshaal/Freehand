import AppKit
import SwiftUI

/// What the notch and the pointer started, for everything else Freehand draws: black, round, lit at the edge.
private struct Card: ViewModifier {
    let color: Color, radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(.black)
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.12), color.opacity(0.7)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: color.opacity(0.28), radius: 14, y: 3).shadow(color: .black.opacity(0.35), radius: 9, y: 4)
        }.environment(\.colorScheme, .dark)
    }
}
/// Comes in with a small spring and leaves with a fade.
private struct Arrives: ViewModifier {
    let isOpen: Bool, from: CGSize
    func body(content: Content) -> some View {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        content.scaleEffect(isOpen || still ? 1 : 0.9).offset(isOpen || still ? .zero : from).opacity(isOpen ? 1 : 0)
            .animation(isOpen && !still ? .spring(response: 0.34, dampingFraction: 0.74) : .easeIn(duration: 0.16), value: isOpen)
    }
}
private extension View {
    func card(_ color: Color, radius: CGFloat) -> some View { modifier(Card(color: color, radius: radius)) }
    func arrives(_ isOpen: Bool, from: CGSize) -> some View { modifier(Arrives(isOpen: isOpen, from: from)) }
}
@MainActor final class Presence: ObservableObject { @Published var isOpen = false }

struct KeyCap: View {
    let key: String
    var size: CGFloat = 10.5
    var body: some View {
        Text(key).font(.system(size: size, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(size > 12 ? 1 : 0.75))
            .padding(.horizontal, size * 0.55).frame(minWidth: size > 12 ? size * 1.9 : nil).padding(.vertical, size * 0.2)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.45, style: .continuous)).fixedSize()
    }
}

// MARK: Actions that happen nowhere in particular

@MainActor final class BadgeState: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var detail = ""
    @Published private(set) var count = 0
    @Published var isOpen = false
    private(set) var icon: NSImage?
    func set(_ t: String, _ d: String) {
        if t != title { icon = Self.app(t) }
        if t != title || d == detail || d.isEmpty { count += 1 } // the name of a shortcut may follow a moment later; that is no new press
        title = t; detail = d
    }
    /// The real icon of an app that is being opened.
    private static func app(_ title: String) -> NSImage? {
        guard title.hasPrefix("Opening ") else { return nil }
        let name = title.dropFirst(8), dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        if let u = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == name.lowercased() })?.bundleURL { return NSWorkspace.shared.icon(forFile: u.path) }
        return dirs.map { "\($0)/\(name).app" }.first { FileManager.default.fileExists(atPath: $0) }.map { NSWorkspace.shared.icon(forFile: $0) }
    }
    /// "⇧⌘T" as separate keys; nil when the title is not a shortcut.
    var keys: [String]? {
        var rest = Substring(title), out: [String] = []
        if rest.hasPrefix("fn ") { out.append("fn"); rest = rest.dropFirst(3) }
        while let c = rest.first, "⌃⌥⇧⌘".contains(c), rest.count > 1 { out.append(String(c)); rest = rest.dropFirst() }
        let named = ["Return", "Esc", "Tab", "Space", "Home", "End", "Page Up", "Page Down"].contains(String(rest))
        let function = rest.count <= 3 && rest.first == "F" && Int(rest.dropFirst()) != nil
        guard !rest.isEmpty, !out.isEmpty || named || function || rest.count == 1 else { return nil }
        return out + [String(rest)]
    }
    var volume: Double? { title.hasPrefix("Volume ") && title.hasSuffix("%") ? Double(title.dropFirst(7).dropLast()).map { $0 / 100 } : nil }
    var symbol: String {
        for (start, name) in [("Opening", "arrow.up.forward.app.fill"), ("Back to", "arrow.uturn.backward"), ("Window", "macwindow"), ("Full screen", "arrow.up.left.and.arrow.down.right"), ("Minimize", "minus.rectangle"),
                              ("Close window", "xmark.rectangle"), ("Play", "playpause.fill"), ("Next track", "forward.fill"), ("Previous track", "backward.fill"), ("Mute", "speaker.slash.fill"), ("Volume", "speaker.wave.2.fill"),
                              ("Copied", "doc.on.doc.fill"), ("Clearing", "delete.left.fill"), ("Reading the clipboard", "doc.on.clipboard"), ("Running a script", "applescript.fill")] where title.hasPrefix(start) { return name }
        return "arrow.right.circle.fill" // a session, by its name
    }
}
struct BadgeView: View {
    @ObservedObject var s: BadgeState
    @State private var down = false
    var body: some View {
        HStack(spacing: 11) {
            if let keys = s.keys {
                HStack(spacing: 5) { ForEach(Array(keys.enumerated()), id: \.offset) { KeyCap(key: $1, size: 17) } }.scaleEffect(down ? 0.88 : 1)
                if !s.detail.isEmpty { words(s.detail, 15).opacity(0.85) }
            } else {
                Group {
                    if let i = s.icon { Image(nsImage: i).resizable().frame(width: 30, height: 30) }
                    else { Image(systemName: s.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.notchBlue).frame(width: 24, height: 30) }
                }.scaleEffect(down ? 0.8 : 1)
                words(s.title, 16)
                if let v = s.volume {
                    Capsule().fill(.white.opacity(0.16)).frame(width: 90, height: 5).overlay(alignment: .leading) { Capsule().fill(Color.notchBlue).frame(width: 90 * v) }
                }
                if !s.detail.isEmpty { words(s.detail, 13).opacity(0.55) }
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 48).clipShape(Capsule())
        .card(.notchBlue, radius: 24)
        .animation(s.isOpen ? .spring(response: 0.3, dampingFraction: 0.8) : nil, value: s.title).animation(s.isOpen ? .spring(response: 0.3, dampingFraction: 0.8) : nil, value: s.detail)
        .arrives(s.isOpen, from: CGSize(width: 0, height: 14))
        .padding(.horizontal, 30).frame(width: 580, height: 96)
        .onChange(of: s.count) { _, _ in
            down = true; withAnimation(.spring(response: 0.3, dampingFraction: 0.5).delay(0.06)) { down = false }
        }
    }
    private func words(_ t: String, _ size: CGFloat) -> some View {
        Text(t).font(.system(size: size, weight: .semibold, design: .rounded)).lineLimit(1).truncationMode(.middle)
    }
}

// MARK: Words for the user

/// Information for the user. Freehand never speaks; it writes here.
struct Note: View {
    static let margin: CGFloat = 30 // room for the shadow
    let text: String
    @ObservedObject var presence: Presence
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble.fill").font(.system(size: 11, weight: .semibold))
                Text("Freehand").font(.system(size: 12.5, weight: .semibold, design: .rounded))
            }.foregroundStyle(Color.notchBlue)
            Text(text).font(.system(size: 16, weight: .medium, design: .rounded)).foregroundStyle(.white).lineSpacing(4).lineLimit(16).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 380, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 16)
        .card(.notchBlue, radius: 22)
        .arrives(presence.isOpen, from: CGSize(width: 24, height: 0))
        .padding(Self.margin)
    }
}

/// Something on the screen that the user asked to be shown. r is in points from the top left.
struct Marker: View {
    let box: CGRect, text: String?, screen: CGSize
    @ObservedObject var presence: Presence
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous), still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ZStack(alignment: .topLeading) {
            shape.stroke(Color.notchBlue, lineWidth: 3.5).background(shape.fill(Color.notchBlue.opacity(0.08)))
                .shadow(color: .notchBlue.opacity(0.8), radius: 10).shadow(color: .black.opacity(0.4), radius: 3)
                .frame(width: box.width, height: box.height).scaleEffect(presence.isOpen || still ? 1 : 1.25).offset(x: box.minX, y: box.minY)
            if let text {
                Text(text).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white).padding(.horizontal, 13).padding(.vertical, 8).card(.notchBlue, radius: 17)
                    .offset(x: box.minX, y: box.maxY + 60 > screen.height ? box.minY - 46 : box.maxY + 10)
            }
        }
        .opacity(presence.isOpen ? 1 : 0).animation(.spring(response: 0.4, dampingFraction: 0.7), value: presence.isOpen)
        .frame(width: screen.width, height: screen.height, alignment: .topLeading).ignoresSafeArea()
    }
}

// MARK: Words from the user

private struct Pressable: ButtonStyle {
    let fill: Color, ink: Color
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(ink).padding(.horizontal, 17).frame(height: 36)
            .background(fill, in: Capsule()).contentShape(Capsule()).brightness(c.isPressed ? -0.15 : 0).scaleEffect(c.isPressed ? 0.96 : 1).animation(.easeOut(duration: 0.12), value: c.isPressed)
    }
}

/// The question that holds everything up, so it is large, in the middle of the screen. Its glow fades once as it appears, then it stays still.
struct ConfirmView: View {
    let reason: String, voice: Bool, answer: (Bool) -> Void
    @State private var glow = true
    @State private var isOpen = false
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.system(size: 15, weight: .bold))
                Text("Freehand is waiting for your OK").font(.system(size: 15, weight: .semibold, design: .rounded))
            }.foregroundStyle(Color.notchAmber)
            ScrollView { Text(reason).font(.system(size: 17, weight: .medium, design: .rounded)).foregroundStyle(.white).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if voice { Text("Say “yes” or “cancel”").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.55)) }
                Spacer()
                Button("Cancel") { answer(false) }.buttonStyle(Pressable(fill: .white.opacity(0.14), ink: .white))
                Button("Allow  ⌃⌥Y") { answer(true) }.buttonStyle(Pressable(fill: .notchAmber, ink: .black))
            }.padding(.top, 3)
        }.padding(22).frame(width: 520)
        .card(.notchAmber, radius: 26)
        .shadow(color: .notchAmber.opacity(glow ? 0.7 : 0), radius: 20)
        .arrives(isOpen, from: CGSize(width: 0, height: 12))
        .padding(40) // room for the glow
        .onAppear { isOpen = true; withAnimation(.easeOut(duration: 1.5)) { glow = false } }
    }
}

struct AskView: View {
    @State private var text = ""
    @State private var isOpen = false
    @FocusState private var focused: Bool
    let submit: (String?) -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkle").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.notchBlue)
            TextField("", text: $text, prompt: Text("What should I do?").foregroundStyle(.white.opacity(0.4))).textFieldStyle(.plain).font(.system(size: 18, weight: .medium, design: .rounded)).foregroundStyle(.white).tint(.notchBlue).focused($focused)
                .onSubmit { submit(text) }.onExitCommand { submit(nil) }
            KeyCap(key: text.isEmpty ? "esc" : "return")
        }
        .padding(.horizontal, 20).frame(width: 560, height: 56)
        .card(.notchBlue, radius: 28)
        .arrives(isOpen, from: CGSize(width: 0, height: 14))
        .padding(30).onAppear { focused = true; isOpen = true }
    }
}
