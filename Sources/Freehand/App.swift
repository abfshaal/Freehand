import AppKit
import AVFoundation
import Carbon.HIToolbox
import FreehandCore
import FreehandMac

/// Whether something heard is meant for Freehand. Naming a terminal session settles it without the model.
func judge(_ gate: Gate, _ desktop: MacDesktop, _ text: String, _ doing: String?, _ said: String?, _ partial: Bool) async -> Heard {
    if doing == nil, let s = await desktop.scene(), let h = Quick.judge(text, s, partial: partial) { return h }
    return await gate.classify(text, doing: doing, assistantSaid: said, partial: partial)
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let overlay = Overlay(), desktop = MacDesktop(), monitor = TakeoverMonitor(), listener = Listener(), ollama = OllamaServer(), gate = Gate(), transcriber = Transcriber()
    lazy var talk = Conversation(transcribe: { [transcriber] in (try? await transcriber.transcribe($0)) ?? "" }, classify: { [gate, desktop] in await judge(gate, desktop, $0, $1, $2, $3) }, follow: { [gate] in await gate.follow($0, dictating: $1, last: $2) }, asksMore: { [gate] in await gate.asksMore($0) })
    var agent: Agent!, item: NSStatusItem?, request = "", doing = "thinking", oneShot: String?, t0 = Date()
    var live = false, busy = false, idle: Timer?, lastUseful = Date()
    let voice = VoiceSetup()
    var queue = TaskQueue(), spoken = "", waits = false // waits: the latest words went to the queue, so what carries them on does too
    var stranger = false // the one talking now is not the owner, so nothing waits for them
    var talking = false, lastSpeech = Date.distantPast, pieces = 0, tooEarly = false
    var phraseBegan = Date.distantPast, question: (text: String, shown: Date)?
    var said = "", asked = false, tokens = (all: 0, fresh: 0, calls: 0), session = 0, tokenItem: NSMenuItem?
    let setup = SetupWindow(), settings = SettingsWindow(), modelStatus = ModelStatus()
    var modelItem: NSMenuItem?
    let memory = Memory(on: AppSettings.remembers(Preferences.load().brain))
    lazy var watcher = Watcher(desktop: desktop, memory: memory)
    lazy var learn = LearnWindow(model: LearnModel(mac: MacLearn(desktop: desktop), memory: memory))
    var learnItem: NSMenuItem?
    var updateItem: NSMenuItem?, update: Release?

    init(oneShot: String?) { self.oneShot = oneShot }

    func applicationDidFinishLaunching(_ n: Notification) {
        let screen = desktop.screen
        switch Preferences.load().brain { // chosen in the setup window; FREEHAND_LOCAL_URL and FREEHAND_MODEL still override
        case .server(let local): agent = Agent(desktop: desktop, ui: Bridge(app: self), maps: Maps(), memory: memory, approval: .setting) { LocalClient(url: local) { screen.map.image } }
        case .terra(let model, let effort): agent = Agent(desktop: desktop, ui: Bridge(app: self), model: model, effort: effort, maps: Maps(), memory: memory, shares: memory.isOn, approval: .setting)
        }
        desktop.memory = memory
        desktop.onHighlight = { r, t in DispatchQueue.main.async { self.overlay.highlight(r, t) } }
        desktop.onSay = { t in DispatchQueue.main.async { self.overlay.write(t) } }
        desktop.onPoint = { p, label, time, click in DispatchQueue.main.async { self.overlay.point(p, label, time, click: click) } }
        desktop.onBadge = { title, detail in DispatchQueue.main.async { self.overlay.showBadge(title, detail) } }
        listener.onLevel = { l in DispatchQueue.main.async { self.overlay.state.sound.add(l) } }
        let talk = self.talk
        talk.status = { [weak self] in await self?.status() ?? (nil, nil) }
        talk.question = { [weak self] in await self?.openQuestion() }
        talk.waiting = { [weak self] in await self?.queue.isPaused ?? false }
        talk.talking = { [weak self] in await self?.isTalking ?? false }
        talk.onDropped = { [weak self] s in await self?.dropped(s) }
        talk.pick = { [guardian = voice.guardian] in await guardian.pick($0, final: $1) }
        voice.beforeRecording = { [weak self] in if self?.live == true { self?.endLive("Conversation ended") } }
        talk.onCue = { [weak self] c in await self?.cue(c) }
        listener.onPartial = { talk.feed($0, final: false) }
        listener.onPhrase = { talk.feed($0, final: true, cut: $1) }
        listener.onSpeech = { on in DispatchQueue.main.async { self.talking = on; if on || !self.stranger { self.lastSpeech = Date() }; if on { self.phraseBegan = Date(); self.stranger = false } }; if on { Task { if await self.live { try? await self.desktop.screen.begin(); if await !self.busy { await self.agent.prepare() } } } } } // capture is ready before the sentence ends
        let flag = agent.stopFlag
        monitor.onTakeover = { why in
            flag.set() // halts input immediately, before anything else is scheduled
            DispatchQueue.main.async { self.log("takeover: \(why)"); self.stop() }
        }
        if let task = oneShot, task.hasPrefix("[") { // developer mode: run actions without the model
            startMonitor(); monitor.arm(true)
            Task {
                let list = (try? JSONSerialization.jsonObject(with: Data(task.utf8))) as? [[String: Any]] ?? []
                let r = await agent.run(tool: "act", ["actions": list]), items = r["contentItems"] as? [[String: Any]] ?? []
                log(items.first?["text"] as? String ?? "")
                if let out = ProcessInfo.processInfo.environment["FREEHAND_SHOT"], let u = items.last?["imageUrl"] as? String, let d = Data(base64Encoded: String(u.dropFirst(23))) { try? d.write(to: URL(fileURLWithPath: out)) }
                exit(r["success"] as? Bool == true ? 0 : 1)
            }
            return
        }
        if let task = oneShot {
            // Warm up first, as the menu bar app does, so timings reflect normal use.
            Task { try? await agent.warmUp(); try? await Task.sleep(for: .seconds(4)); begin(task) }
            return
        }

        startMonitor()
        setup.openVoice = { [weak self] in self?.showSettings(.voice) }
        setup.onFinish = { changed in if changed { SetupWindow.relaunch() } }
        Task { [gate, ollama] in if !(await SetupModel.check(gate: gate, ollama: ollama)).complete { self.openSetup() } }
        let key = HotKeys.shared.add(kVK_Space) { if $0 { self.toggleLive() } }
        let type = HotKeys.shared.add(kVK_ANSI_T) { if $0 { self.typeRequest() } }
        _ = HotKeys.shared.add(kVK_ANSI_Y) { if $0, self.overlay.isConfirming { self.overlay.answer(true) } }
        buildMenu(); checkForUpdate(); watcher.start()
        if !key || !type { overlay.show(.error, "A shortcut is taken by another app", "Use the menu bar icon instead", hideAfter: 8) }
        Task {
            do { try await agent.warmUp() } catch { overlay.show(.error, "The model is not ready", error.localizedDescription, hideAfter: 10) }
        }
        if Transcriber.isDownloaded || ProcessInfo.processInfo.environment["FREEHAND_PLAY"] != nil { Task {
            overlay.show(.busy, "Loading the speech model", "The first time downloads it")
            do {
                try await transcriber.load { p in DispatchQueue.main.async { self.overlay.state.detail = "\(Int(p * 100))%" } }
                overlay.show(.done, "Ready", "Press ⌃⌥Space to start a conversation, or ⌃⌥T to type", hideAfter: 5)
                if ProcessInfo.processInfo.environment["FREEHAND_PLAY"] != nil { startLive() }
            } catch { overlay.show(.error, "Speech model failed to load", error.localizedDescription, hideAfter: 10) }
        } }
    }
    func applicationWillTerminate(_ n: Notification) { let a = agent!; learn.model.stop(); listener.stop(); ollama.terminate(); Task.detached { await a.shutdown() }; usleep(100_000) }

    @objc func openSetup() { setup.show(gate: gate, ollama: ollama, transcriber: transcriber) }
    @objc func openSettings() { showSettings(nil) }
    func showSettings(_ page: SettingsView.Page?) { settings.show(page: page, status: modelStatus, memory: memory, voice: voice, onRemember: { [weak self] on in self?.remember(on) }, openLearn: { [weak self] in self?.openLearn() }) { [weak self] in self?.openSetup() } }
    func remember(_ on: Bool) { AppSettings.setRemembers(on, Preferences.load().brain); memory.isOn = on; Task { await agent.share(on) } }
    @objc func openLearn() {
        learn.model.openSetup = { [weak self] in self?.openSetup() }
        learn.model.onChange = { [weak self] in self?.learning() }
        learn.show()
    }
    /// The menu bar shows how far it is, also when the window is closed.
    func learning() {
        let m = learn.model
        item?.length = m.isRunning ? NSStatusItem.variableLength : NSStatusItem.squareLength
        item?.button?.imagePosition = m.isRunning ? .imageLeading : .imageOnly; item?.button?.title = m.short.map { " \($0)" } ?? ""
        learnItem?.title = m.isRunning ? "Learning your apps: \(m.now)" : "Learn my apps…"
        if case .terra = Preferences.load().brain, m.isRunning, !memory.isOn { remember(true) } // the window said so before Start
        if case .done = m.phase, !learn.isOpen { overlay.show(.done, "Freehand knows your Mac better now", "Open “Learn my apps…” in the menu to see what it wrote", hideAfter: 6) }
        if case .failed(let why) = m.phase, !learn.isOpen { overlay.show(.error, "Learning your apps did not finish", why, hideAfter: 8) }
    }
    @objc func openUpdate() { NSWorkspace.shared.open(update?.page ?? Updates.releases) }
    /// At most once a day, and only when the user leaves it on in Settings.
    func checkForUpdate() {
        let d = UserDefaults.standard, last = d.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        guard AppSettings.checksUpdates(), Date().timeIntervalSince(last) > 86_400 else { return }
        Task {
            guard case .available(let r) = await Updates.check() else { d.set(Date(), forKey: "lastUpdateCheck"); return }
            d.set(Date(), forKey: "lastUpdateCheck")
            update = r; updateItem?.title = "Freehand \(r.version) is available…"; updateItem?.isHidden = false
        }
    }
    func startMonitor() { monitor.start() }

    func buildMenu() {
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        i.button?.image = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: "Freehand")
        let m = NSMenu()
        func add(_ t: String, _ s: Selector?) { let x = NSMenuItem(title: t, action: s, keyEquivalent: ""); x.target = self; m.addItem(x) }
        add("", nil); modelItem = m.items.last; m.addItem(.separator()); showModel()
        modelStatus.onChange = { [weak self] in self?.showModel() }; modelStatus.check(); m.delegate = self
        add("Start / end conversation  ⌃⌥Space", #selector(toggleLive)); add("Type a request  ⌃⌥T", #selector(typeRequest)); add("Stop  Esc", #selector(stopAction))
        add("New conversation", #selector(newConversation)); m.addItem(.separator())
        add("Learn my apps…", #selector(openLearn)); learnItem = m.items.last; m.addItem(.separator())
        add("No Terra tokens used yet", nil); tokenItem = m.items.last
        if case .server = Preferences.load().brain { tokenItem?.isHidden = true } // only means something for the cloud model
        m.addItem(.separator())
        add("Update available…", #selector(openUpdate)); updateItem = m.items.last; updateItem?.isHidden = true
        add("Settings…", #selector(openSettings)); m.items.last?.keyEquivalent = ","
        add("Setup and health check…", #selector(openSetup))
        m.addItem(.separator()); add("Quit Freehand", #selector(quit)); m.items.last?.keyEquivalent = "q"
        i.menu = m; item = i
    }
    func showModel() { let s = modelStatus.now; modelItem?.title = s.works ? "Model: \(s.name)" : s.name; modelItem?.toolTip = s.detail }
    func menuWillOpen(_ menu: NSMenu) { modelStatus.check() }
    @objc func typeRequest() { overlay.ask { if !self.waitsItsTurn($0) { self.begin($0) } } }
    @objc func stopAction() { if busy { agent.stopFlag.set(); stop() } else { forget() } }
    @objc func newConversation() { queue.clear(); showQueue(); Task { await agent.reset(); overlay.show(.done, "Started fresh", hideAfter: 2) } }
    @objc func quit() { NSApp.terminate(nil) }

    // MARK: Live conversation

    /// ⌃⌥Space starts a conversation and ends it.
    @objc func toggleLive() { live ? endLive("Conversation ended") : startLive() }

    func startLive() {
        guard !live else { return }
        guard ready() else { return }
        voice.cancel(); live = true; lastUseful = Date()
        overlay.show(.busy, "Starting", "Loading the local models")
        Task {
            do {
                try await ollama.ensure(gate)
                _ = await gate.classify("open the window", doing: nil, assistantSaid: nil) // loads the model
                try await transcriber.load()
                if voice.isOn { try await voice.guardian.load() }
                guard live else { return }
                if let f = ProcessInfo.processInfo.environment["FREEHAND_PLAY"] { // tests: a recording stands in for the microphone
                    let s = try AudioFile.samples(URL(fileURLWithPath: f)); Task { try? await self.listener.replay(s) }
                } else { try await listener.start() }
                guard live else { listener.stop(); return }
                overlay.resting = { [weak self] in self?.rest() }
                overlay.show(.listening, "Listening", "Just talk   ·   ⌃⌥Space to end", hideAfter: 5) // then only the bars
                idle = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { // never leave a forgotten microphone open
                        let quiet = AppSettings.quietMinutes()
                        if let self, Date().timeIntervalSince(self.lastUseful) > Double(quiet * 60) { self.endLive("Stopped listening after \(quiet) quiet minutes") }
                    }
                }
            } catch { endLive(nil); overlay.show(.error, "Could not start listening", error.localizedDescription, hideAfter: 8) }
        }
    }
    func endLive(_ why: String?) {
        live = false; idle?.invalidate(); idle = nil; overlay.resting = nil; talk.reset()
        listener.stop()
        if let why { overlay.show(.done, why, "The microphone is off", hideAfter: 2) }
    }
    func rest() { if live, !busy { overlay.show(.listening, "Listening") } }

    func status() -> (doing: String?, said: String?) { (busy ? "\(request) (\(doing))" : nil, said) }

    /// Words that began before the question appeared cannot be an answer to it.
    func openQuestion() -> String? { live && overlay.isConfirming ? question.flatMap { phraseBegan > $0.shown ? $0.text : nil } : nil }

    /// Speech, already understood on this Mac. Only .request and .chat go on to the paid model.
    func cue(_ c: Cue) async {
        guard live else { return }
        switch c {
        case .caption(let s):
            if talking { lastSpeech = Date() }
            stranger = false
            if overlay.isConfirming { return }
            overlay.show(busy ? .busy : .listening, s, busy ? "\(doing)   ·   Esc to stop" : "Listening")
        case .request(let text, let whole, let first, let more):
            lastUseful = Date(); log("request\(more ? " while still talking" : "")")
            if first ? waitsItsTurn(text, open: more) : carriesOn(whole, replacing: true, open: more) { return }
            spoken = whole
            var t = text
            if !first { t += "\n(Continues the same sentence. All of it: \"\(whole)\". Earlier parts are already with you.)" }
            else if more { t += "\n(Heard so far; the user is still talking and may add to this.)" }
            asked = whole.hasSuffix("?"); begin(t, shown: whole, whole: first ? nil : whole)
        case .draft(let words, let continuing):
            lastUseful = Date()
            if continuing ? carriesOn(words) : waitsItsTurn(words, draft: true) { return }
            asked = false; spoken = words
            begin(Agent.promptRequest(words, continuing: continuing), shown: words, drafting: true)
        case .change(let words, let draft):
            lastUseful = Date(); log("change")
            if carriesOn(words) { return }
            asked = false; spoken = words
            begin(Agent.changeRequest(words, draft: draft), shown: words, drafting: draft)
        case .more(let s, let dictation):
            lastUseful = Date(); log("more\(dictation ? " dictation" : "")")
            if carriesOn(s) { return }
            spoken = s
            if overlay.isConfirming { tooEarly = true; overlay.answer(false) } // asked too soon: there is more to add first
            begin(s + (dictation ? "\n(The user went on after a pause. Most likely this is more of the text they are dictating: type it word for word after what you typed, in the same place, with a space between. Do not retype anything. If sending was part of the request, send once the text is complete. If this is clearly a new command, do that instead; if it is clearly meant for someone else, ignore it.)"
                                  : "\n(The same sentence goes on.)"), shown: s, dictation: dictation)
        case .chat(let s):
            lastUseful = Date(); log("question")
            if waitsItsTurn(s) { return }
            asked = true; spoken = s
            begin("\(s)\n(Probably a question or remark for you: answer in text, and do not operate the Mac unless the answer needs it. If they are only describing or explaining something and ask for nothing yet, type nothing and send nothing: answer in a word or two and wait, because they often say next what to do with it.)", shown: s)
        case .answer(let yes): lastUseful = Date(); log(yes ? "approved by voice" : "declined by voice"); overlay.answer(yes)
        case .unfinished(let s): log("unfinished"); if !busy { overlay.show(.listening, s, "Go on…") }
        case .noted(let s): log("noted"); if !busy { overlay.show(.listening, s, "Noted. Say what to do with it.") }
        case .ignored: log("ignored"); if busy { if !overlay.state.detail.hasPrefix("Not for me") { overlay.show(.busy, request, "\(doing)   ·   Esc to stop") } } else { rest(); await desktop.screen.end() }
        case .stranger(let unclear, let over):
            stranger = true
            guard over else { return }
            log(unclear ? "voice unclear" : "another voice")
            if !busy {
                if unclear { overlay.show(.listening, "Didn’t recognise your voice", "Say it again, a little longer", hideAfter: 2.5) }
                await desktop.screen.end()
            } else if unclear, !overlay.isConfirming { unheard("Didn’t recognise your voice") }
        case .goOn: lastUseful = Date(); log("go on"); startNext(queue.resume())
        case .stop: lastUseful = Date(); if !queue.isEmpty { forget() }; if busy { agent.stopFlag.set(); await halt() } else { rest() } // waits, so that it cannot hit the request that follows
        }
    }

    // MARK: What waits its turn

    /// A new instruction said while something runs. It is done afterwards, on its own, so the model cannot take it for the task it is just finishing.
    func waitsItsTurn(_ words: String, draft: Bool = false, open: Bool = false) -> Bool {
        let said = String(words.prefix { !$0.isNewline })
        guard busy, !overlay.isConfirming else { waits = false; return false }
        // "The browser. No, Safari": the slip is in what was just asked for, not in what is running.
        let next = draft || Turn.isNext(said, after: waits ? queue.items.last?.words ?? spoken : spoken)
        if !next {
            // The text of a message that is itself still waiting must not go into the one being written now.
            if waits, queue.isFresh() || Turn.awaitsText(queue.items.last?.words ?? "") { return carriesOn(said, open: open) }
            waits = false; return false
        }
        queue.add(said, draft: draft, open: open); waits = true
        log("queued"); showQueue()
        return true
    }
    /// More of something that is still waiting.
    func carriesOn(_ words: String, replacing: Bool = false, open: Bool = false) -> Bool {
        guard waits, !queue.isEmpty else { waits = false; return false }
        queue.extend(words, replacing: replacing, open: open)
        showQueue()
        return true
    }
    func startNext(_ item: TaskQueue.Item?) {
        showQueue()
        guard let item else { return }
        let last = queue.isEmpty; if last { waits = false } // what the user says next belongs to this one now
        spoken = item.words; asked = item.words.hasSuffix("?"); log("next from the queue")
        let text = item.draft ? Agent.promptRequest(item.words, continuing: false) : item.words + (item.open && last && isTalking ? "\n(Heard so far; the user is still talking and may add to this.)" : "")
        begin(text, shown: item.words, drafting: item.draft, fromQueue: true)
    }
    /// Nothing that waited behind a question may start much later, when the user has moved on.
    func holdQueue() {
        guard let since = queue.pausedAt else { return }
        log("queue held"); lastUseful = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in if let self, self.queue.pausedAt == since { self.forget() } }
    }
    func forget() {
        let n = queue.items.count; queue.clear(); waits = false; showQueue()
        if n > 0, !busy { overlay.show(.done, "Nothing is waiting now", n == 1 ? "One task was dropped" : "\(n) tasks were dropped", hideAfter: 2.5) }
    }
    func showQueue() { overlay.showQueue(queue.items.map(\.words), held: queue.isPaused) }
    var isTalking: Bool { talking && !stranger }
    /// Said while a task runs and taken as not meant for Freehand. Shown, so that nobody waits for something that was never passed on.
    func dropped(_ words: String) {
        guard busy else { return }
        unheard("Not for me: “\(words)”")
    }
    func unheard(_ note: String) {
        overlay.show(.busy, request, "\(note.replacingOccurrences(of: "·", with: " "))   ·   Esc to stop"); let shown = overlay.state.detail
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in if let self, self.busy, self.overlay.state.detail == shown { self.overlay.show(.busy, self.request, "\(self.doing)   ·   Esc to stop") } }
    }

    // MARK: Running

    func ready() -> Bool {
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else {
            if oneShot != nil { log("missing permissions"); exit(2) }
            overlay.show(.error, "Freehand needs Screen Recording and Accessibility", "The setup window shows what is missing", hideAfter: 6); openSetup()
            return false
        }
        startMonitor()
        guard monitor.isLive else { overlay.show(.error, "Can’t watch for Esc, so I won’t start", "Re-add Freehand under Accessibility", hideAfter: 8); if oneShot != nil { exit(2) }; return false }
        return true
    }
    func begin(_ text: String, shown: String? = nil, dictation: Bool = false, whole: String? = nil, drafting: Bool = false, fromQueue: Bool = false) {
        guard ready() else { return }
        pieces += 1
        if overlay.isConfirming { Task { await agent.submit(text, drafting: drafting) }; return } // passed on; approving takes a clear yes (Gate.reply), ⌃⌥Y or the button
        if !busy { queue.release(); if !fromQueue { overlay.clearNote() }; showQueue(); tokens = (0, 0, 0); t0 = Date(); doing = "thinking" }
        request = shown ?? text; busy = true
        overlay.show(.busy, request, "Thinking   ·   Esc to stop")
        monitor.arm(true)
        Task { await agent.submit(text, dictation: dictation, whole: whole, drafting: drafting) }
    }
    func stop() { Task { await halt() } }
    func halt() async {
        overlay.answer(false); monitor.arm(false)
        let ended = StopFlag(), limit = Date().addingTimeInterval(1)
        Task { await agent.stop(); ended.set() }
        // Not longer: the task being stopped may itself be waiting for the words that are being handled here.
        while !ended.isSet, Date() < limit { try? await Task.sleep(for: .milliseconds(10)) }
    }
    func log(_ s: String) { if oneShot != nil { print(String(format: "%6.2fs  ", Date().timeIntervalSince(t0)) + s); fflush(stdout) } else { NSLog("Freehand: %@", s) } }

    func handle(_ e: AgentEvent) {
        var code: Int32?
        switch e {
        case .thinking: return
        case .acting(let s): overlay.show(.busy, request, "\(s)   ·   Esc to stop"); doing = s; log("act: \(s)"); return
        case .message: return // the last one arrives again with .done
        case .tokens(let input, let cached, let output):
            if ProcessInfo.processInfo.environment["FREEHAND_TRACE"] != nil { log("tokens in \(input) (cached \(cached)) out \(output)") }
            tokens.all += input + output; tokens.fresh += input - cached + output; tokens.calls += 1; session += input + output
            tokenItem?.title = "Terra: \(session.formatted()) tokens this session"; return
        case .trace(let s): if ProcessInfo.processInfo.environment["FREEHAND_TRACE"] != nil { log(s) }; return
        case .done(let s): overlay.show(.done, s.isEmpty ? "Done" : s, hideAfter: 3)
            if asked || s.count > 60 { overlay.show(.done, "Done", hideAfter: 1.5); overlay.write(s) }
            said = s; asked = false
            log("done: \(oneShot == nil ? "" : s)"); log("terra: \(tokens.calls) calls, \(tokens.all) tokens, \(tokens.fresh) not cached"); code = 0
        case .stopped:
            let n = queue.items.count; queue.clear(); waits = false; showQueue()
            overlay.show(.error, "Stopped", n == 0 ? "You have control" : "You have control  ·  \(n == 1 ? "the task" : "the \(n) tasks") waiting dropped too", hideAfter: 2.5); log("stopped"); code = 3
        case .failed(let s): overlay.show(.error, "Something went wrong", s, hideAfter: 8); log("failed: \(s)"); code = 1
        }
        busy = false; monitor.arm(false); overlay.restPointer(); talk.worked()
        if !queue.isEmpty, oneShot == nil {
            var ended = "", failed = false
            if case .done(let s) = e { ended = s } else { failed = true }
            if let item = queue.next(after: ended, failed: failed) { return startNext(item) }
            showQueue(); holdQueue()
        }
        Task {
            await desktop.screen.end()
            if oneShot != nil, let code { await agent.shutdown(); exit(code) }
        }
    }
    /// The model wants to end a task that may have begun on half a sentence: wait for the rest of it to be heard and understood.
    func settled() async {
        guard live else { return }
        let limit = Date().addingTimeInterval(20) // a television must not hold it up for ever
        while live, Date() < limit, !agent.stopFlag.isSet, (talking && !stranger) || Date().timeIntervalSince(lastSpeech) < 0.6 { try? await Task.sleep(for: .milliseconds(50)) }
        await talk.finish()
    }
    /// Whether the user is done talking and added nothing: what they say next may change what should be sent.
    func finished() async -> Bool {
        guard live else { return true }
        let before = pieces, limit = Date().addingTimeInterval(45) // a television must not hold it up for ever
        while live, Date() < limit, !agent.stopFlag.isSet, (talking && !stranger) || Date().timeIntervalSince(lastSpeech) < 2 { try? await Task.sleep(for: .milliseconds(50)) }
        if agent.stopFlag.isSet { return false }
        await talk.finish() // the last words may still be on their way from sound to text
        if pieces != before { log("not yet: still talking"); return false }
        return true
    }
    func confirm(_ reason: String) async -> Bool? {
        let done = await finished() // never interrupt someone mid-sentence with a question
        if agent.stopFlag.isSet { return false }
        if !done { return nil }
        tooEarly = false
        log("confirm\(oneShot == nil ? "" : ": \(reason)")") // the system log must not hold what is on the screen
        if ProcessInfo.processInfo.environment["FREEHAND_AUTO_DENY"] != nil { return false }
        monitor.arm(false, escape: true) // moving the mouse to the buttons is not a takeover; Esc still stops
        question = (reason, Date())
        let yes = await overlay.confirm(reason, voice: live)
        question = nil
        monitor.arm(!agent.stopFlag.isSet)
        if tooEarly { tooEarly = false; return nil }
        return yes
    }
}

struct Bridge: AgentUI, @unchecked Sendable {
    let app: App
    func show(_ event: AgentEvent) { DispatchQueue.main.async { app.handle(event) } }
    func confirm(_ reason: String) async -> Bool? { await app.confirm(reason) }
    func finished() async -> Bool { await app.finished() }
    func settled() async { await app.settled() }
}
