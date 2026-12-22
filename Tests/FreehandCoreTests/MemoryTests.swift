import XCTest
@testable import FreehandCore

final class MemoryTests: XCTestCase {
    private func page(_ title: String, _ address: String, app: String = "Google Chrome") -> Place { Place(app: app, window: "\(title) - \(app) – Sam", bundleID: "com.google.Chrome", address: address) }
    private let day = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 4, hour: 16, minute: 20))!

    func testTitlesAndAddressesAreCleaned() {
        XCTAssertEqual(Memory.title("(67) Planner - Google Chrome – Sam", app: "Google Chrome"), "Planner")
        XCTAssertEqual(Memory.title("\u{200E}Messenger", app: "\u{200E}Messenger"), "Messenger")
        XCTAssertEqual(Memory.title("How Google Chrome works", app: "Google Chrome"), "How Google Chrome works")
        XCTAssertEqual(Memory.clean("https://sam:secret@a.example/x?v=12&token=\(String(repeating: "k", count: 80))#part"), "https://a.example/x?v=12")
        XCTAssertEqual(Memory.clean("https://a.example/reset/\(String(repeating: "k", count: 80))?x=1"), "https://a.example/")
        XCTAssertEqual(Memory.clean("chrome://newtab/"), "")
        XCTAssertEqual(Memory.key(page("A", "https://www.a.example/x/")), Memory.key(page("(2) A, changed", "http://a.example/x")))
    }
    func testSecretsPrivateWindowsAndNewTabsAreNotKept() {
        let m = Memory(url: nil)
        m.saw(Place(app: "Passwords", window: "Bank", bundleID: "com.apple.Passwords"))
        m.saw(Place(app: "Google Chrome", window: "Gift ideas - Google Chrome (Incognito)", address: "https://gifts.example"))
        m.saw(page("New Tab", "chrome://newtab/")); m.saw(Place())
        XCTAssertTrue(m.visits.isEmpty)
        m.isOn = false; m.saw(page("A", "https://a.example")); XCTAssertTrue(m.visits.isEmpty)
    }
    func testAPageIsKeptOnceWithTheUsersWordsAndWhenItWasLastInFront() {
        let m = Memory(url: nil)
        let a = m.saw(page("Studio", "https://studio.example/p"), said: "open the studio", now: day)!
        m.saw(page("Studio", "https://studio.example/p"), now: day.addingTimeInterval(5)) // still in front
        m.saw(page("B", "https://b.example"), now: day.addingTimeInterval(600))
        XCTAssertEqual(m.visits.map(\.title), ["B", "Studio"]); XCTAssertEqual(m.find(a.name)?.times, 1)
        XCTAssertEqual(m.find(a.name)?.last, day.addingTimeInterval(600)) // it was in front until B came
        m.saw(page("Studio, new", "https://studio.example/p/"), now: day.addingTimeInterval(700))
        XCTAssertEqual(m.visits.count, 2); XCTAssertEqual(m.find(a.name)?.times, 2); XCTAssertEqual(m.find(a.name)?.said, ["open the studio"])
        XCTAssertEqual(m.find(" M\(a.id) ")?.title, "Studio, new")
    }
    func testTheNoteLeavesOutWhatIsInFrontAndSaysEachThingOnce() {
        let m = Memory(url: nil); var told: Set<String> = []
        m.saw(page("Studio", "https://studio.example/p"), said: "open the studio", now: day); m.saw(page("B", "https://b.example"), now: day.addingTimeInterval(60))
        let n = m.note(front: page("B", "https://b.example"), told: &told, now: day.addingTimeInterval(120))
        XCTAssertTrue(n.contains("m1 \"Studio\" (studio.example/p) in Google Chrome, at 16:21. The user had said: \"open the studio\"")); XCTAssertFalse(n.contains("\"B\""))
        XCTAssertEqual(m.note(front: page("B", "https://b.example"), told: &told, now: day.addingTimeInterval(130)), "")
        XCTAssertTrue(m.note(front: page("C", "https://c.example"), told: &told, now: day.addingTimeInterval(130)).contains("\"B\""))
        XCTAssertEqual(Memory(url: nil).note(front: Place(), told: &told), "")
    }
    func testManyWindowsWithoutAnAddressDoNotPushOutTheRest() {
        let m = Memory(url: nil); var told: Set<String> = []
        m.saw(page("Studio", "https://studio.example"), now: day)
        for i in 1...30 { m.saw(Place(app: "Player", window: "Track \(i)"), now: day.addingTimeInterval(Double(i))) }
        let n = m.note(front: Place(), told: &told, now: day)
        XCTAssertTrue(n.contains("Studio")); XCTAssertEqual(n.components(separatedBy: "in Player").count - 1, 3)
    }
    func testItSurvivesARestartAndCanBeForgotten() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("memory.json")
        Memory(url: f).saw(page("Studio", "https://studio.example"))
        XCTAssertEqual(Memory(url: f).visits.map(\.title), ["Studio"])
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        Memory(url: f).forget(); XCTAssertFalse(FileManager.default.fileExists(atPath: f.path))
    }

    // MARK: With the agent

    private func ask(local: Bool, shares: Bool = false, _ m: Memory?) async throws -> (String, String) {
        let b = FakeBackend(); b.primes = local
        let a = Agent(desktop: FakeDesktop(), ui: FakeUI(), memory: m, shares: shares) { b }
        await a.submit("reopen the studio"); try await Task.sleep(for: .milliseconds(120))
        return (b.turns.first?.text ?? "", b.offered)
    }
    func testOnlyAServerTheUserRunsGetsItUnlessTheySaidOtherwise() async throws {
        let m = Memory(url: nil); m.saw(page("Studio", "https://studio.example"))
        let own = try await ask(local: true, m), cloud = try await ask(local: false, m), agreed = try await ask(local: false, shares: true, m), none = try await ask(local: true, nil)
        XCTAssertTrue(own.0.contains("studio.example")); XCTAssertTrue(own.1.contains("reopen{"))
        XCTAssertFalse(cloud.0.contains("studio.example")); XCTAssertFalse(cloud.1.contains("reopen{"))
        XCTAssertTrue(agreed.0.contains("studio.example")); XCTAssertFalse(none.1.contains("reopen{"))
    }
    func testWhereARequestLedIsKeptWithTheUsersWords() async throws {
        let m = Memory(url: nil), d = FakeDesktop(), b = FakeBackend(); b.primes = true
        d.at = page("Start", "https://start.example"); d.onPreview = { d.at = self.page("OMS", "https://studio.example") }
        let a = Agent(desktop: d, ui: FakeUI(), memory: m) { b }
        await a.submit("open the studio\n(Heard so far; the user is still talking and may add to this.)"); try await Task.sleep(for: .milliseconds(1400))
        XCTAssertEqual(m.visits.map(\.said), [["open the studio"]]); XCTAssertEqual(m.visits.first?.title, "OMS")
    }
    func testReopenIsParsedAndADocumentThatCanRunIsAskedAbout() throws {
        let a = try Action.parse(["type": "reopen", "element": "m3"]); XCTAssertEqual(a.element, "m3"); XCTAssertThrowsError(try Action.parse(["type": "reopen"]))
        XCTAssertEqual(Safety.assess(a, SafetyContext(targetLabel: "Studio")), .allow)
        guard case .confirm = Safety.assess(a, SafetyContext(targetLabel: "setup.command")) else { return XCTFail("a script must be asked about") }
        XCTAssertTrue(LocalClient.flatTools(memory: true).contains { ($0["function"] as? [String: Any])?["name"] as? String == "reopen" })
        XCTAssertFalse(LocalClient.flatTools().contains { ($0["function"] as? [String: Any])?["name"] as? String == "reopen" })
    }
}
