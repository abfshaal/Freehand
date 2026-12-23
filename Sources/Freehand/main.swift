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
