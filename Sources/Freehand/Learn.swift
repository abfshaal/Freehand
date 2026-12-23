import AppKit
import FreehandCore
import FreehandMac
import SwiftUI

/// Getting to know the user's Mac: what is looked at, how far it is, and what the model makes of it, as it happens.
@MainActor final class LearnModel: ObservableObject {
    enum Phase: Equatable { case ready, running, done(String), stopped, failed(String) }
    struct Entry: Identifiable, Equatable {
        var id: String, at: Date, what: String, why: String, result: String? = nil, ok = true, remark = false
    }
    @Published var phase = Phase.ready
    @Published var sources = Set(LearnSource.allCases)
    @Published var steps: [LearnStep] = []
    @Published var entries: [Entry] = []
    @Published var written: [Maps.Change] = []
    @Published var undone = false
    @Published var signedIn: Bool?
    @Published var model = Learner.model
    @Published var started = Date()
    @Published var lastSign = Date()
    @Published var ended: Date?
    let mac: LearnMac, memory: Memory?, chats: Chats, maps: Maps, makeBackend: () -> Backend
    private var learner: Learner?
    var onChange: (() -> Void)?, openSetup: (() -> Void)?

    init(mac: LearnMac, memory: Memory?, chats: Chats = Chats(), maps: Maps = Maps(), makeBackend: @escaping () -> Backend = { CodexClient() }) {
        self.mac = mac; self.memory = memory; self.chats = chats; self.maps = maps; self.makeBackend = makeBackend
    }

    var isRunning: Bool { phase == .running }
    /// The model that does the work is OpenAI's, not one on the user's own server.
    var cloud: Bool { if case .terra = Preferences.load().brain { true } else { false } }
    var done: Int { steps.filter { $0.state == .done }.count }
    /// For the menu bar, so that it is clear without the window that this is still going on.
    var short: String? { isRunning ? (steps.isEmpty ? "…" : "\(min(done + 1, steps.count))/\(steps.count)") : nil }
    var now: String {
        if let e = entries.last(where: { !$0.remark }), e.result == nil { return e.what }
        return entries.isEmpty ? "Starting \(model)" : "Thinking about what it found"
    }

    func check() { Task { signedIn = await SystemCheck.codexSignedIn() } }
    func start() {
        guard !isRunning else { return }
        phase = .running; steps = []; entries = []; written = []; undone = false; started = Date(); lastSign = Date(); ended = nil
        let l = Learner(sources: sources, mac: mac, chats: chats, memory: memory, maps: maps, backend: makeBackend()) { e in DispatchQueue.main.async { MainActor.assumeIsolated { self.take(e) } } }
        learner = l; onChange?()
        Task { await l.run() }
    }
    func stop() { if let l = learner { Task { await l.stop() } } }
    func undo() { if let l = learner { Task { await l.undo(); undone = true } } }

    func take(_ e: LearnEvent) {
        guard isRunning else { return }
        lastSign = Date()
        switch e {
        case .started(let m): model = m
        case .plan(let s): steps = s
        case .looking(let id, let what, let why): entries.append(Entry(id: id, at: Date(), what: what, why: why))
        case .found(let id, let what, let ok): if let i = entries.lastIndex(where: { $0.id == id }) { entries[i].result = what; entries[i].ok = ok }
        case .remark(let id, let text):
            if let i = entries.lastIndex(where: { $0.id == id }) { entries[i].why = text } else { entries.append(Entry(id: id, at: Date(), what: "", why: text, remark: true)) }
        case .thinking: break
        case .finished(let s): close(.done(s)); steps = steps.map { LearnStep($0.title, .done) }
        case .failed(let s): close(.failed(s))
        case .stopped: close(.stopped)
        }
        onChange?()
    }
    private func close(_ p: Phase) {
        phase = p; ended = Date()
        if case .done(let s) = p, entries.last?.remark == true, entries.last?.why == s { entries.removeLast() } // shown on its own
        if let l = learner { Task { written = await l.changes } }
    }

    static func title(_ s: LearnSource) -> (String, String) {
        switch s {
        case .apps: ("Your apps", "Which ones you use, and the names of buttons and shortcuts in those that are open. Nothing from inside a page.")
        case .pages: ("Pages open right now", "The names of buttons and fields in the page in front of your browser and in web-based apps. They can include names, searches and titles.")
        case .opened: ("What you had open", "Titles and addresses from Freehand’s memory.")
        case .claudeCode: ("Claude Code chats", "What you typed, not the answers.")
        case .codex: ("Codex chats", "What you typed, not the answers.")
        case .webChats: ("ChatGPT and Claude on the web", "Only the titles of your chats, from your browser’s history. The chats themselves are not on this Mac.")
        }
    }
}

struct LearnView: View {
    @ObservedObject var m: LearnModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if m.phase == .ready { ready } else { progress }
        }.padding(22).frame(width: 640).freehandLook()
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Let Freehand learn your apps").font(.system(size: 22, weight: .bold))
                Text("GPT-6.3 Astra looks at how you use this Mac and writes short maps: what your apps and projects are called and where things are in them. Freehand reads them while it works, so you can say less.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            GroupBox("What it may look at") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(LearnSource.allCases, id: \.self) { s in
                        Toggle(isOn: Binding(get: { m.sources.contains(s) }, set: { if $0 { m.sources.insert(s) } else { m.sources.remove(s) } })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(LearnModel.title(s).0).font(.system(size: 13, weight: .semibold))
                                Text(LearnModel.title(s).1).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }.padding(.leading, 4)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            Label("What you tick is sent to OpenAI through your own ChatGPT account. Email addresses and long keys are blanked out first, but anything else you typed in those chats can be in it. The maps are text files on this Mac that you can change.\(m.cloud ? " Freehand sends them, and the list of what you opened, to OpenAI with your requests from then on; you can turn that off in Settings." : " Only your own model server gets them.")", systemImage: "arrow.up.forward.circle")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if m.signedIn == false { Text("Freehand is not signed in to ChatGPT yet.").font(.system(size: 12)).foregroundStyle(.orange); Button("Open Setup…") { m.openSetup?() } }
                Spacer()
                Button("Start") { m.start() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(strong: true)).disabled(m.sources.isEmpty || m.signedIn != true)
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ProgressView(value: Double(m.done), total: Double(max(1, m.steps.count))).tint(tint)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("STEPS").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    if m.steps.isEmpty { Text("Making a plan…").font(.system(size: 12)).foregroundStyle(.secondary) }
                    ForEach(Array(m.steps.enumerated()), id: \.offset) { _, s in step(s) }
                }.frame(width: 190, alignment: .leading)
                Divider()
                feed
            }.frame(height: 330)
            footer
        }
    }

    private var tint: Color { switch m.phase { case .failed: .red; case .done: .notchGreen; case .stopped: .notchAmber; default: .notchBlue } }
    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch m.phase {
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                default: Image(systemName: "stop.circle.fill").foregroundStyle(.orange)
                }
            }.font(.system(size: 18)).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                switch m.phase {
                case .done(let s): Text("Freehand knows your Mac better now").font(.system(size: 15, weight: .semibold)); note(s)
                case .failed(let s): Text("It could not finish").font(.system(size: 15, weight: .semibold)); note(s)
                case .stopped: Text("Stopped").font(.system(size: 15, weight: .semibold)); note("The maps written so far are kept.")
                default:
                    Text(m.now).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        let quiet = Int(t.date.timeIntervalSince(m.lastSign))
                        note(quiet < 15 ? "Working" : "Still working. \(m.model) has been thinking for \(quiet) seconds")
                    }
                }
            }
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { t in
                let s = max(0, Int((m.ended ?? t.date).timeIntervalSince(m.started)))
                Text(String(format: "%d:%02d", s / 60, s % 60)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func step(_ s: LearnStep) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Group {
                switch s.state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .working: Image(systemName: m.isRunning ? "arrow.right.circle.fill" : "minus.circle").foregroundStyle(m.isRunning ? Color.notchBlue : .secondary)
                case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }.font(.system(size: 13)).frame(width: 16)
            Text(s.title).font(.system(size: 12, weight: s.state == .working && m.isRunning ? .semibold : .regular)).foregroundStyle(s.state == .pending ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var feed: some View {
        ScrollViewReader { r in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(m.entries) { e in entry(e).id(e.id) }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }.defaultScrollAnchor(.bottom).onChange(of: m.entries) { r.scrollTo("end", anchor: .bottom) }
        }
    }
    private func entry(_ e: LearnModel.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !e.why.isEmpty { Text(e.why).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if !e.remark {
                HStack(spacing: 6) {
                    if e.result == nil, m.isRunning { ProgressView().controlSize(.mini) } else { Image(systemName: e.ok ? "checkmark" : "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(e.ok ? .green : .orange) }
                    Text(e.what + (e.result.map { ": \($0)" } ?? "")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    Text(e.at.formatted(date: .omitted, time: .standard)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
        }
    }
    private var footer: some View {
        HStack {
            if m.isRunning { Text("You can close this window. The menu bar icon shows how far it is.").font(.system(size: 11)).foregroundStyle(.secondary) }
            else if m.undone { Text("The maps are as they were before.").font(.system(size: 12)).foregroundStyle(.secondary) }
            else { Text(m.written.isEmpty ? "No map was written." : "Written: " + m.written.map(\.name).joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2) }
            Spacer()
            if m.isRunning { Button("Stop") { m.stop() } } else {
                if !m.written.isEmpty, !m.undone { Button("Undo") { m.undo() }; Button("Show maps") { NSWorkspace.shared.open(Maps.folder) } }
                Button("Again…") { m.phase = .ready; m.check() }
            }
        }
    }
}

/// Holds the window. The work goes on when it is closed.
@MainActor final class LearnWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let model: LearnModel
    var isOpen: Bool { window != nil }
    init(model: LearnModel) { self.model = model }
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let window { window.makeKeyAndOrderFront(nil); return }
        model.check()
        let w = NSWindow(contentViewController: NSHostingController(rootView: LearnView(m: model)))
        w.title = "Learn my apps"; w.styleMask = [.titled, .closable, .miniaturizable]; w.dress(); w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        window = w; w.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { window = nil }
}
