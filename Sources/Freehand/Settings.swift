import AppKit
import FreehandCore
import FreehandMac
import SwiftUI

/// The model at work, for the menu and Settings. A server is asked each time one of them opens, since it can change or stop.
@MainActor final class ModelStatus: ObservableObject {
    @Published var now = RunningModel(Preferences.load().brain)
    var onChange: (() -> Void)?
    func check() {
        guard case .server(let u) = Preferences.load().brain else { return }
        Task { let n = await LocalClient.served(u); now = RunningModel(.server(u), server: n.map { .serves($0) } ?? .silent); onChange?() }
    }
    /// Launch variables chose this model for one start only: say what an ordinary start brings back.
    var note: String? {
        RunningModel.usual().map { b in
            if case .terra = b { return "Chosen for this start only. Opened the usual way, Freehand uses \(RunningModel(b).name)." }
            return "Chosen for this start only. Opened the usual way, Freehand uses the model server from Setup."
        }
    }
}

@MainActor final class SettingsModel: ObservableObject {
    @Published var startsAtLogin = SetupWindow.startsAtLogin
    @Published var loginNote: String?
    @Published var quietMinutes = AppSettings.quietMinutes()
    @Published var checksUpdates = AppSettings.checksUpdates()
    @Published var asksFirst = AppSettings.asksFirst()
    @Published var updateNote: String?
    @Published var checking = false
    @Published var release: Release?
    @Published var page = SettingsView.Page.general
    @Published var remembers: Bool
    @Published var remembered: Int
    let memory: Memory, voice: VoiceSetup, onRemember: (Bool) -> Void, openLearn: () -> Void, openSetup: () -> Void

    init(memory: Memory, voice: VoiceSetup, onRemember: @escaping (Bool) -> Void, openLearn: @escaping () -> Void, openSetup: @escaping () -> Void) {
        self.memory = memory; self.voice = voice; self.onRemember = onRemember; self.openLearn = openLearn; self.openSetup = openSetup
        remembers = memory.isOn; remembered = memory.visits.count
    }
    var cloud: Bool { if case .terra = Preferences.load().brain { true } else { false } }
    func forget() {
        let a = NSAlert(); a.messageText = "Forget everything you opened?"; a.informativeText = "Freehand deletes its list of \(remembered) pages, documents and windows. This cannot be undone."
        a.addButton(withTitle: "Forget"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { memory.forget(); remembered = 0 }
    }

    func setLogin(_ on: Bool) {
        do { try SetupWindow.setStartsAtLogin(on); loginNote = nil }
        catch { loginNote = "macOS did not allow it: \(error.localizedDescription)" }
        startsAtLogin = SetupWindow.startsAtLogin
    }
    func checkNow() {
        checking = true; updateNote = nil
        Task {
            switch await Updates.check() {
            case .upToDate: updateNote = "You have the latest version."; release = nil
            case .available(let r): release = r; updateNote = "Freehand \(r.version) is available."
            case .failed(let why): updateNote = "Could not check: \(why)"
            }
            checking = false
        }
    }
    var privacy: String {
        let kept = remembers ? " On this Mac it remembers the names and addresses of what you open, with the words you asked for them with, and sends that list along so you can go back to things. Password managers are left out, and private windows if your browser is in English." : " Freehand keeps no record of what you open."
        return switch Preferences.load().brain {
        case .terra: "Your voice is turned into text on this Mac and never leaves it. What you ask for, and pictures of your screen while Freehand works, go to OpenAI through your own ChatGPT account.\(kept)"
        case .server(let u): "Your voice is turned into text on this Mac and never leaves it. What you ask for, and pictures of your screen while Freehand works, go only to your model server at \(u.host ?? u.absoluteString).\(kept)"
        }
    }
}

struct SettingsView: View {
    enum Page: String, CaseIterable {
        case general = "General", voice = "Voice", model = "Model", approval = "Approval", memory = "Memory", shortcuts = "Shortcuts", about = "About"
        var icon: String { switch self { case .general: "gearshape.fill"; case .voice: "waveform"; case .model: "cpu.fill"; case .approval: "hand.raised.fill"; case .memory: "clock.arrow.circlepath"; case .shortcuts: "command"; case .about: "info.circle.fill" } }
    }
    @ObservedObject var m: SettingsModel
    @ObservedObject var status: ModelStatus
    private var page: Page { m.page }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page.rawValue).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                    content
                }.frame(maxWidth: .infinity, alignment: .topLeading).padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 24)
            }.id(page)
        }.frame(width: 720, height: 480).ignoresSafeArea().freehandLook()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) { FreehandMark(size: 26); Text("Freehand").font(.system(size: 15, weight: .bold)) }.padding(.leading, 8).padding(.bottom, 14)
            ForEach(Page.allCases, id: \.self) { p in
                Button { m.page = p } label: {
                    HStack(spacing: 9) {
                        Image(systemName: p.icon).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(page == p ? Color.notchBlue : .secondary).frame(width: 20)
                        Text(p.rawValue).font(.system(size: 13, weight: page == p ? .semibold : .medium)).foregroundStyle(page == p ? .primary : .secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 32).background(page == p ? Color.white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(page == p ? .isSelected : [])
            }
            Spacer()
            HStack(spacing: 7) { dot; Text(status.now.name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }.padding(.horizontal, 10).help(status.now.detail)
        }
        .padding(.horizontal, 10).padding(.top, 48).padding(.bottom, 16).frame(width: 184).frame(maxHeight: .infinity).background(Color.side)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.cardEdge).frame(width: 1) }
    }
    private var dot: some View {
        Circle().fill(status.now.works ? Color.notchGreen : Color.notchAmber).frame(width: 8, height: 8).shadow(color: status.now.works ? .notchGreen : .notchAmber, radius: 4).accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: general
        case .voice: VoicePage(v: m.voice)
        case .model: model
        case .approval: approval
        case .memory: remembering
        case .shortcuts: shortcuts
        case .about: about
        }
    }

    // MARK: Pieces

    private func row<T: View>(_ title: String, _ detail: String? = nil, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { small(detail) }
            }
            Spacer(minLength: 0); trailing()
        }.padding(.vertical, 8).frame(minHeight: 42)
    }
    private func toggle(_ title: String, _ detail: String? = nil, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        row(title, detail) { Toggle(title, isOn: Binding(get: { on }, set: { set($0) })).labelsHidden().toggleStyle(.switch) }
    }
    private func small(_ s: String) -> some View { Text(s).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private var line: some View { Rectangle().fill(Color.cardEdge).frame(height: 1) }

    // MARK: Pages

    @ViewBuilder private var general: some View {
        GroupBox {
            toggle("Open Freehand when you log in", nil, m.startsAtLogin) { m.setLogin($0) }
            if let n = m.loginNote { Text(n).font(.system(size: 11.5)).foregroundStyle(Color.notchAmber).padding(.bottom, 8) }
            line
            toggle("Check for updates automatically", "At most once a day.", m.checksUpdates) { m.checksUpdates = $0; AppSettings.setChecksUpdates($0) }
        }
        GroupBox {
            row("Turn the microphone off after", "Minutes without a request.") {
                HStack(spacing: 4) {
                    ForEach(AppSettings.quietChoices, id: \.self) { n in
                        let on = m.quietMinutes == n
                        Button { m.quietMinutes = n; AppSettings.setQuietMinutes(n) } label: {
                            Text("\(n)").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(on ? .black : .primary).frame(width: 36, height: 26)
                                .background(on ? Color.notchBlue : .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("\(n) minutes").accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }

    @ViewBuilder private var model: some View {
        GroupBox {
            HStack(spacing: 12) {
                dot
                VStack(alignment: .leading, spacing: 3) {
                    Text(status.now.name).font(.system(size: 16, weight: .semibold)).textSelection(.enabled)
                    small(status.now.detail)
                    if let n = status.note { small(n) }
                }
                Spacer(minLength: 8); Button("Change…") { m.openSetup() }.buttonStyle(SoftButton(strong: true))
            }.padding(.vertical, 10)
        } label: { Text("In use now") }
        GroupBox {
            row("Permissions and downloads", "See what is set up and what is missing.") { Button("Open Setup…") { m.openSetup() } }
            line
            row("Downloaded tools", "Kept in Freehand’s own folder.") {
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([Paths.support])
                }
            }
        }
        GroupBox { small(m.privacy).padding(.vertical, 8) } label: { Text("Where your words go") }
    }

    @ViewBuilder private var approval: some View {
        small("Before Freehand sends, deletes, buys or runs something:")
        choice(false, "quote.bubble.fill", "Your words decide", "It sends when you say so, and otherwise leaves it ready and asks.")
        choice(true, "hand.raised.fill", "Ask every time", "Freehand stops and waits for your yes each time.")
        small("Freehand never types into password fields. These checks can miss things, so watch it while it works.").padding(.top, 2)
    }
    private func choice(_ asks: Bool, _ icon: String, _ title: String, _ detail: String) -> some View {
        let on = m.asksFirst == asks, shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button { m.asksFirst = asks; AppSettings.setAsksFirst(asks) } label: {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(on ? Color.notchBlue : .secondary).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) { Text(title).font(.system(size: 14, weight: .semibold)); small(detail) }
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 17)).foregroundStyle(on ? Color.notchBlue : .secondary)
            }.padding(15).background(on ? Color.notchBlue.opacity(0.1) : .cardFill, in: shape).overlay(shape.strokeBorder(on ? Color.notchBlue.opacity(0.7) : .cardEdge)).contentShape(shape)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).animation(.easeOut(duration: 0.15), value: on)
    }

    @ViewBuilder private var remembering: some View {
        GroupBox {
            toggle("Remember what I open", m.cloud ? "So “reopen the planning page” works. The list is kept on this Mac and goes to OpenAI with your requests." : "So “reopen the planning page” works. The list is kept on this Mac and goes only to your model server.", m.remembers) { m.remembers = $0; m.onRemember($0) }
            line
            row(m.remembered == 0 ? "Nothing remembered yet" : "\(m.remembered) remembered so far") {
                HStack(spacing: 8) {
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([Memory.file]) }
                    Button("Forget everything…") { m.forget() }
                }.disabled(m.remembered == 0)
            }
        }
        GroupBox {
            row("App maps", "What your apps and projects are called, and where things are in them.") { Button("Learn my apps…") { m.openLearn() } }
        }
    }

    @ViewBuilder private var shortcuts: some View {
        GroupBox {
            row("Start or end a conversation") { keys("⌃", "⌥", "Space") }
            line
            row("Type a request") { keys("⌃", "⌥", "T") }
            if m.asksFirst { line; row("Approve what Freehand asks about") { keys("⌃", "⌥", "Y") } }
            line
            row("Stop at once", "Moving the mouse stops it too.") { keys("Esc") }
        }
    }
    private func keys(_ k: String...) -> some View { HStack(spacing: 4) { ForEach(k, id: \.self) { KeyCap(key: $0, size: 13) } } }

    @ViewBuilder private var about: some View {
        HStack(spacing: 16) {
            FreehandMark(size: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text("Freehand").font(.system(size: 19, weight: .bold))
                Text("Version \(Updates.current)").font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if let r = m.release { Button("Download \(r.version)") { NSWorkspace.shared.open(r.page) }.buttonStyle(SoftButton(strong: true)) }
                else { Button(m.checking ? "Checking…" : "Check for updates") { m.checkNow() }.disabled(m.checking) }
                if let n = m.updateNote { small(n) }
            }
        }
        GroupBox { small(m.privacy).padding(.vertical, 8) } label: { Text("Privacy") }
        GroupBox {
            small("\(m.asksFirst ? "Freehand asks before anything that looks like sending, deleting, buying or installing" : "Freehand sends, deletes, buys, installs or runs something only when your words ask for it"), and never types into password fields. These checks can miss things, so watch it while it works.").padding(.vertical, 8)
        } label: { Text("Safety") }
        HStack(spacing: 8) {
            Button("Website") { NSWorkspace.shared.open(URL(string: "https://github.com/abfshaal/Freehand")!) }
            Button("Report a problem") { NSWorkspace.shared.open(URL(string: "https://github.com/abfshaal/Freehand/issues")!) }
        }
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?, model: SettingsModel?
    func show(page: SettingsView.Page? = nil, status: ModelStatus, memory: Memory, voice: VoiceSetup, onRemember: @escaping (Bool) -> Void, openLearn: @escaping () -> Void, openSetup: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true); status.check()
        if let window { if let page { model?.page = page }; window.makeKeyAndOrderFront(nil); return }
        let m = SettingsModel(memory: memory, voice: voice, onRemember: onRemember, openLearn: openLearn, openSetup: openSetup); m.page = page ?? .general; model = m
        let w = Self.make(SettingsView(m: m, status: status))
        w.delegate = self; w.center()
        window = w; w.makeKeyAndOrderFront(nil)
    }
    static func make(_ v: SettingsView) -> NSWindow {
        let h = NSHostingController(rootView: v); h.sizingOptions = [] // else the hidden title bar is added to the height
        let w = NSWindow(contentViewController: h)
        w.title = "Freehand Settings"; w.styleMask = [.titled, .closable, .fullSizeContentView]; w.titleVisibility = .hidden; w.dress(); w.isMovableByWindowBackground = true; w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 720, height: 480))
        return w
    }
    func windowWillClose(_ n: Notification) { model?.voice.cancel(); window = nil; model = nil }
}
