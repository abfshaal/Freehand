import SQLite3
import XCTest
@testable import FreehandCore

struct FakeMac: LearnMac {
    func apps() async -> String {
        "Google Chrome, open now, last used 2026-12-22, opened 412 times\nTerminal, open now, last used 2026-12-22, opened 388 times\nFigma, last used 2026-12-20, opened 95 times\nNotes, last used 2026-12-19, opened 31 times\nChess, last used 2025-02-02, opened 2 times"
    }
    func controls(app: String, pages: Bool) async -> String {
        switch app {
        case "Terminal": "Window 1:\n3 tabs\nShortcuts in its menus:\nShell > New Tab: cmd+t\nWindow > Show Next Tab: ctrl+tab\nEdit > Clear to Start: cmd+k"
        case "Google Chrome": "Window 1:\nbutton \"New Tab\" at the top, left\nfield \"Address and search bar\" at the top, centre\ntext box \"Reply to a guest\" at the bottom, right\nbutton \"Send reply\" at the bottom, far right\nbutton \"Bookings\" at the upper part, far left\nbutton \"Rooms\" at the upper part, far left\n14 tabs\nShortcuts in its menus:\nTab > Search Tabs…: cmd+shift+a"
        default: "\(app) is not open now, so its controls cannot be read."
        }
    }
}

final class LearnerTests: XCTestCase {
    /// The home folder of someone who does not exist: they run a small hotel's site.
    private func home() throws -> URL {
        let h = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fm = FileManager.default
        for d in [".claude", ".codex", "Library/Application Support/Google/Chrome/Default"] { try fm.createDirectory(at: h.appendingPathComponent(d), withIntermediateDirectories: true) }
        let day = 1_797_800_000.0
        let claude: [(String, String, String)] = [("s1", "/w/palmgarden", "the bookings page of palm garden shows the wrong total for two nights"), ("s1", "/w/palmgarden", "/clear"), ("s1", "/w/palmgarden", "good, now push it to staging, that is staging.palmgarden.example"),
            ("s2", "/w/palmgarden", "write the reply box so that a guest sees who answered. Use sk-proj-9fK2mX7Qz81LwEr55TyUiOp for now"), ("s3", "/w/seaglass", "seaglass is the new booking engine, read the readme first"), ("s3", "/w/seaglass", "ok run seaglass with the palm garden rooms")]
        try claude.enumerated().map { i, c in String(decoding: try JSONSerialization.data(withJSONObject: ["display": c.2, "project": c.1, "sessionId": c.0, "timestamp": (day + Double(i) * 3600) * 1000]), as: UTF8.self) }.joined(separator: "\n").write(to: h.appendingPathComponent(".claude/history.jsonl"), atomically: true, encoding: .utf8)
        try #"{"session_id":"x1","ts":1797810000,"text":"compare the two price lists in the seaglass folder"}"#.write(to: h.appendingPathComponent(".codex/history.jsonl"), atomically: true, encoding: .utf8)
        try #"{"id":"x1","thread_name":"Seaglass price lists","updated_at":"2026-12-21"}"#.write(to: h.appendingPathComponent(".codex/session_index.jsonl"), atomically: true, encoding: .utf8)
        var db: OpaquePointer?; XCTAssertEqual(sqlite3_open(h.appendingPathComponent("Library/Application Support/Google/Chrome/Default/History").path, &db), SQLITE_OK)
        let t = Int64((day + 11_644_473_600) * 1_000_000)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE urls(url TEXT, title TEXT, last_visit_time INTEGER); INSERT INTO urls VALUES('https://chatgpt.com/c/abc','Names for the palm garden bar',\(t)),('https://claude.ai/chat/def','Winter menu',\(t + 1_000_000)),('https://bank.example/account','My account',\(t + 2_000_000));", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db); return h
    }
    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testOnlyTheUsersOwnWordsAndNoKeys() throws {
        let c = Chats(home: try home()), own = c.all(.claudeCode)
        XCTAssertEqual(own.map(\.id), ["s3", "s2", "s1"]); XCTAssertEqual(own.last?.said.count, 2) // a command is not a message
        XCTAssertEqual(own.last?.folder, "palmgarden"); XCTAssertTrue(own[1].said[0].contains("Use ••• for now"))
        XCTAssertEqual(c.all(.codex).map(\.title), ["Seaglass price lists"])
        XCTAssertEqual(c.all(.webChats).map(\.title), ["Winter menu", "Names for the palm garden bar"]) // nothing else of the history
        XCTAssertEqual(c.all(.webChats).map(\.folder), ["Claude", "ChatGPT"])
        XCTAssertEqual(Chats(home: folder()).all(.claudeCode), []); XCTAssertEqual(Chats(home: folder()).all(.webChats), [])
        XCTAssertEqual(Chats.clean("ask sam.lee+x@palmgarden.example about it"), "ask ••• about it")
        XCTAssertEqual(Chats.clean("see ~/projects/a-rather-long-folder-name/v2 and https://staging.palmgarden.example/rooms"), "see ~/projects/a-rather-long-folder-name/v2 and https://staging.palmgarden.example/rooms")
    }

    /// Plays the model's side: the given tool calls, then the end.
    private final class Script: Backend, @unchecked Sendable {
        var onNotification: ((String, [String: Any]) -> Void)?, onToolCall: (([String: Any], @escaping ([String: Any]) -> Void) -> Void)?, onExit: ((String) -> Void)?
        let calls: [(String, [String: Any])]; var offered = "", answers: [String] = [], models: [[String: Any]] = [["model": Learner.model]], asked = "", hangs = false, closed = false
        init(_ c: [(String, [String: Any])]) { calls = c }
        func start(cwd: URL) async throws {}
        func terminate() { closed = true }
        func request(_ m: String, _ p: [String: Any]) async throws -> [String: Any] {
            switch m {
            case "model/list": return ["data": models]
            case "thread/start": offered = (p["dynamicTools"] as! [[String: Any]]).map { $0["name"] as! String }.joined(separator: " "); asked = p["model"] as! String; return ["thread": ["id": "t"]]
            case "turn/start":
                if !hangs { Task { [self] in
                    try? await Task.sleep(for: .milliseconds(10))
                    for (i, c) in calls.enumerated() {
                        let r: [String: Any] = await withCheckedContinuation { k in onToolCall!(["threadId": "t", "turnId": "u", "callId": "c\(i)", "tool": c.0, "arguments": c.1]) { k.resume(returning: $0) } }
                        answers.append((r["contentItems"] as! [[String: Any]])[0]["text"] as! String)
                    }
                    onNotification?("item/completed", ["threadId": "t", "item": ["type": "agentMessage", "id": "m", "text": "I know your hotel now."]])
                    onNotification?("turn/completed", ["threadId": "t", "turn": ["id": "u", "status": "completed"]])
                } }
                return ["turn": ["id": "u"]]
            default: return [:]
            }
        }
    }
    private final class Seen: @unchecked Sendable { private let lock = NSLock(); private var all: [LearnEvent] = []; func add(_ e: LearnEvent) { lock.withLock { all.append(e) } }; var events: [LearnEvent] { lock.withLock { all } } }
    private func until(_ s: Seen, _ limit: Double = 3) async { let end = Date().addingTimeInterval(limit); while Date() < end { if s.events.contains(where: { if case .finished = $0 { true } else if case .failed = $0 { true } else { $0 == .stopped } }) { return }; try? await Task.sleep(for: .milliseconds(20)) } }

    func testEveryStepIsShownAndMapsCanBeTakenBack() async throws {
        let dir = folder(), maps = Maps(dir: dir), seen = Seen()
        _ = try maps.write(name: "Terminal", app: "Terminal", window: "", text: "Mine.")
        let b = Script([("plan", ["steps": [["title": "Look at the apps", "status": "working"], ["title": "Write", "status": "pending"]]]), ("list_apps", ["why": "I start with your apps."]),
                        ("read_chat", ["id": "s1", "why": "Palm garden comes up often."]), ("write_map", ["name": "Terminal", "app": "Terminal", "text": "Three tabs.", "why": "w"]),
                        ("write_map", ["name": "About you", "app": "*", "text": "palmgarden is the hotel site.", "why": "w"]), ("write_map", ["name": "a/b", "app": "X", "text": "t", "why": "w"])])
        let l = Learner(sources: Set(LearnSource.allCases), mac: FakeMac(), chats: Chats(home: try home()), memory: Memory(url: nil), maps: maps, backend: b) { seen.add($0) }
        await l.run(); await until(seen)
        XCTAssertTrue(seen.events.contains(.plan([LearnStep("Look at the apps", .working), LearnStep("Write", .pending)])))
        XCTAssertTrue(seen.events.contains(.looking(id: "c1", what: "Looking at your apps", why: "I start with your apps."))); XCTAssertTrue(seen.events.contains(.found(id: "c1", what: "5 apps", ok: true)))
        XCTAssertTrue(seen.events.contains(.looking(id: "c2", what: "Reading your side of a Claude Code chat about palmgarden", why: "Palm garden comes up often.")))
        XCTAssertEqual(seen.events.last, .finished("I know your hotel now.")); XCTAssertTrue(b.closed)
        XCTAssertTrue(b.answers[5].contains("short name"))
        XCTAssertEqual(maps.maps(for: Place(app: "Terminal")).map(\.text), ["palmgarden is the hotel site.", "Three tabs."]) // what is true everywhere comes first, with any app
        XCTAssertEqual(maps.maps(for: Place(app: "Chess")).map(\.name), ["About you"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("old").path).count, 1)
        await l.undo()
        XCTAssertEqual(maps.files.map(\.name), ["Terminal"]); XCTAssertEqual(maps.maps(for: Place(app: "Terminal")).map(\.text), ["Mine."])
    }
    func testNothingTheUserDidNotTickIsOfferedOrAnswered() async throws {
        let seen = Seen(), b = Script([("list_chats", ["source": "claudeCode", "why": ""]), ("read_chat", ["id": "s1", "why": ""]), ("list_opened", ["why": ""])])
        let l = Learner(sources: [.apps], mac: FakeMac(), chats: Chats(home: try home()), memory: Memory(url: nil), maps: Maps(dir: folder()), backend: b) { seen.add($0) }
        await l.run(); await until(seen)
        XCTAssertEqual(b.offered, "plan list_apps read_controls read_maps write_map")
        XCTAssertFalse(b.answers.joined().contains("palm")); XCTAssertEqual(b.answers.count, 3)
        XCTAssertTrue(b.answers.allSatisfy { $0.contains("did not allow") || $0.contains("no chat") })
    }
    func testAnAccountWithoutTheModelGetsItsDefaultAndSilenceEnds() async throws {
        let seen = Seen(), b = Script([]); b.models = [["model": "small"], ["model": "usual", "isDefault": true]]; b.hangs = true
        let l = Learner(sources: [.apps], mac: FakeMac(), chats: Chats(home: folder()), maps: Maps(dir: folder()), backend: b, patience: 0.2) { seen.add($0) }
        await l.run(); await until(seen)
        XCTAssertEqual(b.asked, "usual"); XCTAssertTrue(b.closed)
        guard case .failed(let why)? = seen.events.last else { return XCTFail("it must say that nothing came back") }; XCTAssertTrue(why.contains("Nothing came back"))
    }
    func testStopEndsItAtOnce() async throws {
        let seen = Seen(), b = Script([]); b.hangs = true
        let l = Learner(sources: [.apps], mac: FakeMac(), chats: Chats(home: folder()), maps: Maps(dir: folder()), backend: b) { seen.add($0) }
        await l.run(); await l.stop()
        XCTAssertEqual(seen.events.last, .stopped); XCTAssertTrue(b.closed)
    }
    func testLongListsAreCutAtWholeLines() {
        XCTAssertEqual(Learner.cut(["aaaa", "bbbb", "cccc"], most: 10), "aaaa\nbbbb\n(1 more. Pass from 2 to go on.)"); XCTAssertEqual(Learner.cut(["a"]), "a")
    }
    func testACloudModelGetsNothingUntilTheUserSaysSo() {
        let d = UserDefaults(suiteName: UUID().uuidString)!, own = Brain.server(URL(string: "http://127.0.0.1:1/v1")!), cloud = Brain.terra(model: "m", effort: "low")
        XCTAssertTrue(AppSettings.remembers(own, d)); XCTAssertFalse(AppSettings.remembers(cloud, d))
        AppSettings.setRemembers(true, cloud, d); AppSettings.setRemembers(false, own, d)
        XCTAssertTrue(AppSettings.remembers(cloud, d)); XCTAssertFalse(AppSettings.remembers(own, d))
    }

    /// With the real model and the made-up person. FREEHAND_LEARN_LIVE=<folder> writes the maps and what the user would see there.
    func testLive() async throws {
        guard let out = ProcessInfo.processInfo.environment["FREEHAND_LEARN_LIVE"] else { throw XCTSkip("needs a ChatGPT sign-in") }
        let seen = Seen(), t0 = Date(), m = Memory(url: nil), dir = URL(fileURLWithPath: out)
        m.saw(Place(app: "Google Chrome", window: "Bookings · Palm Garden admin - Google Chrome – Lee", address: "https://staging.palmgarden.example/admin/bookings"), said: "open the hotel admin")
        m.saw(Place(app: "Terminal", window: "seaglass", bundleID: "com.apple.Terminal", address: "session:seaglass"))
        let log = Seen(); nonisolated(unsafe) var lines: [String] = []
        let l = Learner(sources: Set(LearnSource.allCases), mac: FakeMac(), chats: Chats(home: try home()), memory: m, maps: Maps(dir: dir.appendingPathComponent("maps"))) { e in
            seen.add(e); log.add(e); lines.append(String(format: "%6.1f  %@", Date().timeIntervalSince(t0), "\(e)"))
        }
        await l.run(); await until(seen, 420)
        try lines.joined(separator: "\n").write(to: dir.appendingPathComponent("events.txt"), atomically: true, encoding: .utf8)
        guard case .finished = seen.events.last else { return XCTFail("\(String(describing: seen.events.last))") }
    }
}
