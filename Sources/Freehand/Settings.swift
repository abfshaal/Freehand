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
    @Published var remembers: Bool
    @Published var remembered: Int
    let memory: Memory, onRemember: (Bool) -> Void, openLearn: () -> Void, openSetup: () -> Void

    init(memory: Memory, onRemember: @escaping (Bool) -> Void, openLearn: @escaping () -> Void, openSetup: @escaping () -> Void) {
        self.memory = memory; self.onRemember = onRemember; self.openLearn = openLearn; self.openSetup = openSetup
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
    @ObservedObject var m: SettingsModel
    @ObservedObject var status: ModelStatus
    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            about.tabItem { Label("About", systemImage: "info.circle") }
        }.padding(20).frame(width: 520)
    }

    var general: some View {
        Form {
            Section("Model in use") {
                HStack(spacing: 10) {
                    Circle().fill(status.now.works ? .green : .red).frame(width: 9, height: 9).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.now.name).font(.headline).textSelection(.enabled)
                        Text(status.now.detail).font(.caption).foregroundStyle(.secondary)
                        if let n = status.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(); Button("Change…") { m.openSetup() }
                }
            }
            Section {
                Toggle("Open Freehand when you log in", isOn: Binding(get: { m.startsAtLogin }, set: { m.setLogin($0) }))
                if let n = m.loginNote { Text(n).font(.caption).foregroundStyle(.red) }
                Picker("Turn the microphone off after", selection: Binding(get: { m.quietMinutes }, set: { m.quietMinutes = $0; AppSettings.setQuietMinutes($0) })) {
                    ForEach(AppSettings.quietChoices, id: \.self) { Text("\($0) quiet minutes").tag($0) }
                }
                Toggle("Check for updates automatically", isOn: Binding(get: { m.checksUpdates }, set: { m.checksUpdates = $0; AppSettings.setChecksUpdates($0) }))
            }
            Section("Approval") {
                Toggle(isOn: Binding(get: { m.asksFirst }, set: { m.asksFirst = $0; AppSettings.setAsksFirst($0) })) {
                    Text("Ask before sending, deleting, buying or running")
                    Text(m.asksFirst ? "Freehand stops and waits for your yes each time." : "Your words decide: it sends when you say so, and otherwise leaves it ready and asks.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Memory") {
                Toggle(isOn: Binding(get: { m.remembers }, set: { m.remembers = $0; m.onRemember($0) })) {
                    Text("Remember what I open")
                    Text(m.cloud ? "So “reopen the planning page” works. The list is kept on this Mac and goes to OpenAI with your requests." : "So “reopen the planning page” works. The list is kept on this Mac and goes only to your model server.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(m.remembered == 0 ? "Nothing remembered yet" : "\(m.remembered) remembered so far").foregroundStyle(.secondary)
                    Spacer()
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([Memory.file]) }.disabled(m.remembered == 0)
                    Button("Forget everything…") { m.forget() }.disabled(m.remembered == 0)
                }
                HStack {
                    Text("Maps say what your apps and projects are called and where things are.").foregroundStyle(.secondary)
                    Spacer(); Button("Learn my apps…") { m.openLearn() }
                }
            }
            Section("Model, permissions and downloads") {
                HStack {
                    Text("Choose the model, grant permissions and see what is missing.").foregroundStyle(.secondary)
                    Spacer(); Button("Open Setup…") { m.openSetup() }
                }
                HStack {
                    Text("Downloaded tools are kept in Freehand’s own folder.").foregroundStyle(.secondary)
                    Spacer(); Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([Paths.support])
                    }
                }
            }
            Section("Shortcuts") {
                LabeledContent("Start or end a conversation", value: "⌃⌥Space")
                LabeledContent("Type a request", value: "⌃⌥T")
                if m.asksFirst { LabeledContent("Approve what Freehand asks about", value: "⌃⌥Y") }
                LabeledContent("Stop at once", value: "Esc, or move the mouse")
            }
        }.formStyle(.grouped)
    }

    var about: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "hand.point.up.left.fill").font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Freehand").font(.title2.bold())
                    Text("Version \(Updates.current)").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(m.checking ? "Checking…" : "Check for updates") { m.checkNow() }.disabled(m.checking)
                if let r = m.release { Button("Download \(r.version)") { NSWorkspace.shared.open(r.page) } }
                if let n = m.updateNote { Text(n).font(.caption).foregroundStyle(.secondary) }
            }
            GroupBox("Privacy") { Text(m.privacy).font(.callout).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(4) }
            GroupBox("Safety") {
                Text("\(m.asksFirst ? "Freehand asks before anything that looks like sending, deleting, buying or installing" : "Freehand sends, deletes, buys, installs or runs something only when your words ask for it"), and never types into password fields. These checks can miss things, so watch it while it works.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            HStack {
                Link("Website", destination: URL(string: "https://github.com/abfshaal/Freehand")!)
                Link("Report a problem", destination: URL(string: "https://github.com/abfshaal/Freehand/issues")!)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 8)
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    func show(status: ModelStatus, memory: Memory, onRemember: @escaping (Bool) -> Void, openLearn: @escaping () -> Void, openSetup: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true); status.check()
        if let window { window.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(m: SettingsModel(memory: memory, onRemember: onRemember, openLearn: openLearn, openSetup: openSetup), status: status)))
        w.title = "Freehand Settings"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        window = w; w.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { window = nil }
}
