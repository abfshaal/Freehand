import AppKit
import FreehandCore
import FreehandMac

let args = CommandLine.arguments
if args.count == 3, args[1] == "--transcribe" {
    Task {
        do {
            let t = Transcriber(); try await t.load()
            for _ in 0..<2 { let s = Date(); let text = try await t.transcribe(file: URL(fileURLWithPath: args[2])); print("\(Int(Date().timeIntervalSince(s) * 1000)) ms: \(text)") }
            exit(0)
        } catch { print("error: \(error)"); exit(1) }
    }
    RunLoop.main.run()
}
if args.count == 3, args[1] == "--mic-check" { // counts sound only; nothing is transcribed or kept
    Task {
        var n = 0, peak: Float = 0, phrases = 0, out = ""
        let l = Listener(), g = Gate(), o = OllamaServer()
        l.onLevel = { n += 1; peak = max(peak, $0) }; l.onPhrase = { _, _ in phrases += 1 }
        do {
            try await l.start(); try await Task.sleep(for: .seconds(5)); l.stop()
            out = "mic ok: \(n) blocks in 5 s, peak \(peak), phrases \(phrases)\n"
            // The microphone again at once, as when a voice is recorded in the middle of a conversation.
            for i in 1...15 {
                let again = Listener(); var m = 0; again.onLevel = { _ in m += 1 }
                try await l.start(); try await Task.sleep(for: .seconds(1.5)); l.stop()
                try await again.start(); try await Task.sleep(for: .seconds(4)); again.stop()
                out += "taken over \(i): \(m) blocks in 4 s\n"
            }
            var after = 0; l.onLevel = { _ in after += 1 }
            try await l.start(); try await Task.sleep(for: .seconds(1.5)); l.cutOff(); after = 0
            try await Task.sleep(for: .seconds(5)); l.stop(); out += "cut off: \(after) blocks in the 5 s after\n"
            after = 0; try await Task.sleep(for: .seconds(3)); out += "stopped: \(after) blocks in 3 s\n"
            let s = Date(); try await o.ensure(g); let k = await g.classify("open safari", doing: nil, assistantSaid: nil)
            out += "gate ok: \(k.rawValue), cold start \(Int(Date().timeIntervalSince(s) * 1000)) ms\n"
        } catch { out += "error: \(error)\n" }
        o.terminate(); try? out.write(toFile: args[2], atomically: true, encoding: .utf8); exit(0)
    }
    RunLoop.main.run()
}
if args.count == 3, args[1] == "--hear" { // plays a recording at normal speed and prints what live mode would do, and when
    Task {
        do {
            let t = Transcriber(), l = Listener(), g = Gate(), o = OllamaServer(), d = MacDesktop(); try await t.load(); try await o.ensure(g); try await l.load()
            _ = await g.classify("open the window", doing: nil, assistantSaid: nil)
            let c = Conversation(transcribe: { (try? await t.transcribe($0)) ?? "" }, classify: { await judge(g, d, $0, $1, $2, $3) }, follow: { await g.follow($0, dictating: $1, last: $2) }, asksMore: { await g.asksMore($0) })
            let v = VoiceGuard()
            if let f = ProcessInfo.processInfo.environment["FREEHAND_VOICE"] { // a recording of the only voice to listen to
                guard let p = try await v.learn(try AudioFile.samples(URL(fileURLWithPath: f))) else { print("not one clear voice"); exit(1) }
                await v.use(p); c.pick = { await v.pick($0, final: $1) }
            }
            let s = Date(); func say(_ x: String) { print(String(format: "%6.2fs  ", Date().timeIntervalSince(s)) + x) }
            c.onCue = { if case .caption = $0 { return }; say("\($0)") }
            l.onSpeech = { say($0 ? "-- speech starts" : "-- pause") }
            l.onPartial = { c.feed($0, final: false) }; l.onPhrase = { c.feed($0, final: true, cut: $1) }
            try await l.replay(try AudioFile.samples(URL(fileURLWithPath: args[2]))); await c.finish()
            o.terminate(); exit(0)
        } catch { print("error: \(error)"); exit(1) }
    }
    RunLoop.main.run()
}
if args.count == 3, args[1] == "--voices" { // how well voices are told apart: a folder of <speaker>_<n>.wav, number 0 being what each speaker read aloud
    Task {
        do {
            let g = VoiceGuard(); try await g.load()
            var prints: [String: VoicePrint] = [:], rest: [(who: String, sound: [Float])] = []
            for f in try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: args[2]), includingPropertiesForKeys: nil) where f.pathExtension == "wav" {
                let who = String(f.lastPathComponent.split(separator: "_")[0]), s = try AudioFile.samples(f)
                if !f.lastPathComponent.contains("_0.") { rest.append((who, s)) } else if let p = try await g.learn(s) { prints[who] = p; print(who, "limit", p.limit) } else { print(who, "was not taken") }
            }
            for seconds in [0.6, 1, 1.5, 2, 3] {
                var own = 0, blocked = 0, others = 0, passed = 0
                for r in rest where Double(r.sound.count) >= seconds * 16_000 {
                    let e = try await g.embed(Array(r.sound.prefix(Int(seconds * 16_000))))
                    for (name, p) in prints {
                        let mine = p.likeness(e) >= p.limit
                        if name == r.who { own += 1; blocked += mine ? 0 : 1 } else { others += 1; passed += mine ? 1 : 0 }
                    }
                }
                print("\(seconds) s: owner blocked \(blocked) of \(own), others let in \(passed) of \(others)")
            }
            exit(0)
        } catch { print("error: \(error)"); exit(1) }
    }
    RunLoop.main.run()
}
if args.count == 3, args[1] == "--install", let tool = ["ollama": Installer.ollama, "codex": Installer.codex][args[2]] { // what the setup window's buttons do
    Task {
        do {
            var shown = -1
            try await Installer.install(tool) { p in let n = Int(p * 10); if n != shown { shown = n; print("\(n * 10)%") } }
            print("installed \(Installer.path(tool))"); exit(0)
        } catch { print("error: \(error)"); exit(1) }
    }
    RunLoop.main.run()
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = App(oneShot: args.count == 3 && args[1] == "--run" ? args[2] : nil)
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
