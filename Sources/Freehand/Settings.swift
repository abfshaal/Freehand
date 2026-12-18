import AppKit
import FreehandCore
import FreehandMac
import SwiftUI

@MainActor final class SettingsModel: ObservableObject {
    @Published var startsAtLogin = SetupWindow.startsAtLogin
    @Published var loginNote: String?
    @Published var quietMinutes = AppSettings.quietMinutes()
    @Published var checksUpdates = AppSettings.checksUpdates()
    @Published var updateNote: String?
    @Published var checking = false
    @Published var release: Release?
    let openSetup: () -> Void

    init(openSetup: @escaping () -> Void) { self.openSetup = openSetup }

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
        switch Preferences.load().brain {
        case .terra: "Your voice is turned into text on this Mac and never leaves it. What you ask for, and pictures of your screen while Freehand works, go to OpenAI through your own ChatGPT account. Freehand keeps no record of your requests or your screen."
        case .server(let u): "Your voice is turned into text on this Mac and never leaves it. What you ask for, and pictures of your screen while Freehand works, go only to your model server at \(u.host ?? u.absoluteString). Freehand keeps no record of your requests or your screen."
        }
    }
}

struct SettingsView: View {
    @ObservedObject var m: SettingsModel
    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            about.tabItem { Label("About", systemImage: "info.circle") }
        }.padding(20).frame(width: 520)
    }

    var general: some View {
        Form {
            Section {
                Toggle("Open Freehand when you log in", isOn: Binding(get: { m.startsAtLogin }, set: { m.setLogin($0) }))
                if let n = m.loginNote { Text(n).font(.caption).foregroundStyle(.red) }
                Picker("Turn the microphone off after", selection: Binding(get: { m.quietMinutes }, set: { m.quietMinutes = $0; AppSettings.setQuietMinutes($0) })) {
                    ForEach(AppSettings.quietChoices, id: \.self) { Text("\($0) quiet minutes").tag($0) }
                }
                Toggle("Check for updates automatically", isOn: Binding(get: { m.checksUpdates }, set: { m.checksUpdates = $0; AppSettings.setChecksUpdates($0) }))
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
                LabeledContent("Approve what Freehand asks about", value: "⌃⌥Y")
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
                Text("Freehand asks before anything that looks like sending, deleting, buying or installing, and never types into password fields. These checks can miss things, so watch it while it works.")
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
    func show(openSetup: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        if let window { window.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(m: SettingsModel(openSetup: openSetup))))
        w.title = "Freehand Settings"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        window = w; w.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { window = nil }
}
