import XCTest
@testable import FreehandCore

final class MapsTests: XCTestCase {
    private func folder(_ files: [String: String]) throws -> Maps {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        for (n, t) in files { try t.write(to: d.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
        return Maps(dir: d)
    }
    private let files = ["Browser.md": "app: Google Chrome\n---\nTabs are on the left.", "Table.md": "app: Google Chrome\nwindow: Planner\n---\nThe input is at the bottom.",
                         "Chat.md": "app: Messenger\n---\nChats.", "NoApp.md": "window: x\n---\nWould go everywhere.", "Plain.md": "no header", "Long.md": "app: Google Chrome\n---\n" + String(repeating: "x", count: 5000)]

    func testOnlyTheMapsForWhatIsInFront() throws {
        let m = try folder(files)
        XCTAssertEqual(m.maps(for: Place(app: "Google Chrome", window: "(3) planner - Google Chrome")).map(\.name), ["Browser", "Table"])
        XCTAssertEqual(m.maps(for: Place(app: "Google Chrome", window: "Inbox")).map(\.name), ["Browser"])
        XCTAssertEqual(m.maps(for: Place(app: "\u{200E}Messenger")).map(\.name), ["Chat"]) // some apps have an invisible mark in their name
        XCTAssertEqual(m.maps(for: Place(app: "Finder")), []); XCTAssertEqual(m.maps(for: Place()), [])
        XCTAssertEqual(Maps(dir: URL(fileURLWithPath: "/nowhere")).maps(for: Place(app: "Finder")), [])
    }

    private func ask(_ maps: Maps?, app: String, local: Bool = true, times: Int = 1) async throws -> [String] {
        let d = FakeDesktop(), b = FakeBackend(), ui = FakeUI(); b.primes = local; b.hold = false; d.at = Place(app: app)
        let a = Agent(desktop: d, ui: ui, maps: maps) { b }
        for i in 0..<times {
            await a.submit("request \(i)")
            for _ in 0..<200 where await a.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        }
        return b.turns.map(\.text)
    }
    func testAnAppWithoutAMapGetsExactlyTheRequestItAlwaysGot() async throws {
        let m = try folder(files), with = try await ask(m, app: "Finder"), without = try await ask(nil, app: "Finder")
        XCTAssertEqual(with, without); XCTAssertEqual(with.count, 1)
    }
    func testAMapIsGivenOnceInAConversationAndOnlyToALocalModel() async throws {
        let m = try folder(files), t = try await ask(m, app: "Google Chrome", times: 2)
        XCTAssertEqual(t.count, 2); XCTAssertTrue(t[0].contains("Tabs are on the left.")); XCTAssertFalse(t[1].contains("Tabs are on the left."))
        let cloud = try await ask(m, app: "Google Chrome", local: false)
        XCTAssertEqual(cloud.count, 1); XCTAssertFalse(cloud[0].contains("Tabs are on the left."))
    }
    func testAStepThatLeadsToAnotherAppBringsItsMap() async throws {
        let d = FakeDesktop(), b = FakeBackend(); b.primes = true; d.at = Place(app: "Finder")
        let a = Agent(desktop: d, ui: FakeUI(), maps: try folder(files)) { b }
        try await a.warmUp()
        var r = await a.run(tool: "act", ["actions": [["type": "wait"]]]); XCTAssertNil(r["map"])
        d.at = Place(app: "Google Chrome")
        r = await a.run(tool: "act", ["actions": [["type": "wait"]]]); XCTAssertTrue((r["map"] as? String ?? "").contains("Tabs are on the left."))
        r = await a.run(tool: "act", ["actions": [["type": "wait"]]]); XCTAssertNil(r["map"])
    }
}
