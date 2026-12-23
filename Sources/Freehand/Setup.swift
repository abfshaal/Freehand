import AppKit
import FreehandCore
import FreehandMac
import ServiceManagement
import SwiftUI

/// The first-run window: permissions, the larger model, and the downloads, each with its own button.
@MainActor final class SetupModel: ObservableObject {
    @Published var health = Health()
    @Published var useServer = false
    @Published var asksFirst = AppSettings.asksFirst()
    @Published var serverText = ""
    @Published var serverNote: String?
    @Published var testing = false
    @Published var codexInstalled = false
    @Published var signingIn = false
    @Published var codexProgress: Double?
    @Published var codexNote: String?
    @Published var speechProgress: Double?
    @Published var speechNote: String?
    @Published var gateProgress: Double?
    @Published var gateNote: String?
    let gate: Gate, ollama: OllamaServer, transcriber: Transcriber
    let started: Preferences
    private var timer: Timer?, serverOK = false

    init(gate: Gate, ollama: OllamaServer, transcriber: Transcriber) {
        self.gate = gate; self.ollama = ollama; self.transcriber = transcriber
        started = Preferences.load()
        if case .server(let u) = started.brain { useServer = true; serverText = u.absoluteString }
    }
    var settings: Preferences { useServer ? Preferences(brain: Preferences.serverURL(serverText).map { .server($0) } ?? started.brain) : Preferences(brain: .terra(model: Preferences.defaultModel, effort: Preferences.defaultEffort)) }

    func start() {
        Task { await refresh(full: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshPermissions() } }
    }
    func stop() { timer?.invalidate(); timer = nil }

    func refreshPermissions() {
        health.microphone = SystemCheck.granted(.microphone)
        health.accessibility = SystemCheck.granted(.accessibility)
        health.screenRecording = SystemCheck.granted(.screenRecording)
        let had = health.gateRuntime
        health.gateRuntime = OllamaServer.binary() != nil // a file check, so installing Ollama shows up while the window is open
        if health.gateRuntime, !had { Task { await refresh(full: true) } }
    }
    /// Everything at once. Starting the private Ollama is quick, and it is needed to see whether the model is there.
    func refresh(full: Bool) async {
        refreshPermissions()
        codexInstalled = CodexClient.locate() != nil
        health.brainReady = useServer ? serverOK : await SystemCheck.codexSignedIn()
        health.speechModel = Transcriber.isDownloaded || speechProgress == 1
        health.gateRuntime = OllamaServer.binary() != nil
        if health.gateRuntime, full, (try? await ollama.ensure(gate)) != nil { health.gateModel = await gate.hasModel() }
    }
    static func check(gate: Gate, ollama: OllamaServer) async -> Health {
        var h = Health()
        h.microphone = SystemCheck.granted(.microphone); h.accessibility = SystemCheck.granted(.accessibility); h.screenRecording = SystemCheck.granted(.screenRecording)
        switch Preferences.load().brain {
        case .terra: h.brainReady = await SystemCheck.codexSignedIn()
        case .server(let u): h.brainReady = await SystemCheck.testServer(u) == nil
        }
        h.speechModel = Transcriber.isDownloaded
        h.gateRuntime = OllamaServer.binary() != nil
        if h.gateRuntime, (try? await ollama.ensure(gate)) != nil { h.gateModel = await gate.hasModel() }
        return h
    }

    func chooseServer(_ on: Bool) { useServer = on; serverOK = false; serverNote = nil; Task { await refresh(full: false) } }
    func testServer() {
        guard let u = Preferences.serverURL(serverText) else { serverNote = "That is not a web address"; serverOK = false; health.brainReady = false; return }
        testing = true; serverNote = nil
        Task {
            let problem = await SystemCheck.testServer(u)
            serverOK = problem == nil; serverNote = problem ?? "Connected"; testing = false; health.brainReady = serverOK
        }
    }
    /// Downloads Codex if it is missing, then opens the browser to sign in to ChatGPT.
    func signIn() {
        codexNote = nil
        Task {
            if CodexClient.locate() == nil {
                codexProgress = 0
                do { try await Installer.install(Installer.codex) { p in DispatchQueue.main.async { self.codexProgress = p } } }
                catch { codexProgress = nil; codexNote = error.localizedDescription; return }
                codexProgress = nil; codexInstalled = true
            }
            signingIn = true
            let ok = await SystemCheck.codexLogin()
            signingIn = false; await refresh(full: false)
            if !ok, !health.brainReady { codexNote = "Sign-in did not finish. Press Sign in to try again." }
        }
    }
    func downloadSpeech() {
        speechProgress = 0; speechNote = nil
        Task {
            do {
                try await transcriber.load { p in DispatchQueue.main.async { self.speechProgress = p } }
                speechProgress = 1; health.speechModel = true
            } catch { speechProgress = nil; speechNote = error.localizedDescription }
        }
    }
    /// Gets the Ollama engine first when this Mac has none, then the model.
    func downloadGate() {
        gateProgress = 0; gateNote = nil
        Task {
            do {
                if OllamaServer.binary() == nil {
                    gateNote = "Getting Ollama, the engine that runs it"
                    try await Installer.install(Installer.ollama) { p in DispatchQueue.main.async { self.gateProgress = p } }
                    health.gateRuntime = true; gateProgress = 0; gateNote = "Starting"
                }
                try await ollama.ensure(gate)
                try await gate.pull { p in DispatchQueue.main.async { if let f = p.fraction { self.gateProgress = f }; self.gateNote = p.status } }
                gateProgress = nil; gateNote = nil; health.gateModel = await gate.hasModel()
            } catch { gateProgress = nil; gateNote = error.localizedDescription }
        }
    }
}

private struct Row<Trailing: View>: View {
    let done: Bool, title: String, detail: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(done ? Color.notchGreen : .notchAmber).font(.system(size: 17)).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if !done { trailing }
        }.padding(.vertical, 5)
    }
}

struct SetupView: View {
    @ObservedObject var m: SetupModel
    let relaunch: () -> Void, finish: () -> Void
    var openVoice: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up Freehand").font(.system(size: 22, weight: .bold))
                Text("Freehand controls your Mac when you talk to it. It shows every click, and stops when you press Esc or touch the mouse.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            GroupBox("Permissions") {
                Row(done: m.health.microphone, title: "Microphone", detail: "To hear you. Audio is turned into text on this Mac.") { Button("Allow") { SystemCheck.request(.microphone) } }
                Row(done: m.health.accessibility, title: "Accessibility", detail: "To click, type and read the controls on screen.") { Button("Open Settings") { SystemCheck.request(.accessibility) } }
                Row(done: m.health.screenRecording, title: "Screen Recording", detail: "To see the screen. macOS asks you to reopen Freehand after this one.") {
                    HStack { Button("Open Settings") { SystemCheck.request(.screenRecording) }; Button("Reopen") { relaunch() } }
                }
            }
            GroupBox("Model that does the work") {
                Picker("", selection: Binding(get: { m.useServer }, set: { m.chooseServer($0) })) {
                    Text("ChatGPT account (recommended)").tag(false); Text("My own model server").tag(true)
                }.pickerStyle(.segmented).labelsHidden().padding(.vertical, 4)
                if m.useServer {
                    Row(done: m.health.brainReady, title: "Model server", detail: m.serverNote ?? "Any OpenAI-compatible server, such as vLLM or llama.cpp. Requests and screenshots go only there.") {
                        HStack { TextField("http://127.0.0.1:8960/v1", text: $m.serverText).frame(width: 190); Button(m.testing ? "Testing…" : "Test") { m.testServer() }.disabled(m.testing) }
                    }
                } else {
                    Row(done: m.health.brainReady, title: "Sign in with ChatGPT",
                        detail: m.codexNote ?? (m.codexProgress != nil ? "Downloading OpenAI’s Codex, which connects Freehand to your account…"
                            : m.codexInstalled ? "Your browser opens to sign in. Requests and screenshots go to OpenAI through your own account, using GPT-6.1 Terra."
                            : "Freehand downloads OpenAI’s Codex (about 450 MB), then your browser opens to sign in. Needs a ChatGPT plan that includes Codex.")) {
                        if let p = m.codexProgress { ProgressView(value: p).frame(width: 140) }
                        else { Button(m.signingIn ? "Waiting for browser…" : m.codexInstalled ? "Sign in" : "Set up") { m.signIn() }.disabled(m.signingIn) }
                    }
                }
            }
            GroupBox("Your choices") {
                Toggle(isOn: Binding(get: { m.asksFirst }, set: { m.asksFirst = $0; AppSettings.setAsksFirst($0) })) {
                    Text("Ask before sending, deleting, buying or running").font(.system(size: 13, weight: .semibold))
                    Text(m.asksFirst ? "Freehand stops and waits for your yes each time." : "Your words decide: it sends when you say so, and otherwise leaves it ready and asks.").font(.system(size: 11)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Only listen to my voice (optional)").font(.system(size: 13, weight: .semibold))
                        Text("Leaves out what other people say. Read a short text aloud and Freehand learns your voice, on this Mac.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0); Button("Set up…") { openVoice() }
                }.padding(.vertical, 5)
            }
            GroupBox("Downloads") {
                Row(done: m.health.speechModel, title: "Speech to text", detail: m.speechNote ?? "Parakeet, about 0.6 GB. Runs on this Mac.") {
                    if let p = m.speechProgress { ProgressView(value: p).frame(width: 140) } else { Button("Download") { m.downloadSpeech() } }
                }
                Row(done: m.health.gateModel && m.health.gateRuntime, title: "Request detection",
                    detail: m.gateNote ?? "A small model that tells requests apart from other talk, about 2 GB\(m.health.gateRuntime ? "" : " plus its engine, Ollama (about 600 MB)"). Runs on this Mac.") {
                    if let p = m.gateProgress { ProgressView(value: p).frame(width: 140) } else { Button("Download") { m.downloadGate() } }
                }
            }
            HStack {
                Text(m.health.complete ? "All set. Press ⌃⌥Space to start talking, or ⌃⌥T to type." : "\(m.health.missing.count) left").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button(m.health.complete ? "Start using Freehand" : "Later") { finish() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(strong: true))
            }
        }.padding(22).frame(width: 600).freehandLook()
    }
}

/// Holds the setup window. Choosing another model takes a restart, so the agent is only ever built once.
@MainActor final class SetupWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?, model: SetupModel?
    var onFinish: ((_ changedModel: Bool) -> Void)?, openVoice: (() -> Void)?

    func show(gate: Gate, ollama: OllamaServer, transcriber: Transcriber) {
        NSApp.activate(ignoringOtherApps: true)
        if let window { window.makeKeyAndOrderFront(nil); return }
        let m = SetupModel(gate: gate, ollama: ollama, transcriber: transcriber); model = m
        let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView(m: m, relaunch: { Self.relaunch() }, finish: { [weak self] in self?.finish() }, openVoice: { [weak self] in self?.openVoice?() })))
        w.title = "Freehand"; w.styleMask = [.titled, .closable]; w.dress(); w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        window = w; m.start(); w.makeKeyAndOrderFront(nil)
    }
    private func finish() { window?.close() }
    func windowWillClose(_ n: Notification) {
        guard let m = model else { return }
        m.stop()
        let changed = m.settings != m.started
        m.settings.save()
        window = nil; model = nil
        onFinish?(changed)
    }

    /// macOS only applies Screen Recording, and the model choice, to a fresh start.
    static func relaunch() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try? p.run(); NSApp.terminate(nil)
    }

    static var startsAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    static func setStartsAtLogin(_ on: Bool) throws { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
}
