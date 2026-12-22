import XCTest
@testable import FreehandCore

private final class LongServer: URLProtocol {
    static var respond: (() -> String)?
    override class func canInit(with r: URLRequest) -> Bool { r.url?.host == "long.invalid" }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.respond!().utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LongTaskTests: XCTestCase {
    /// Plays `count` identical steps and then an answer. Returns how many reached the desktop, and how the request ended.
    private func play(_ call: String, count: Int, changes: Bool) async throws -> (ran: Int, reply: String) {
        XCTAssertTrue(URLProtocol.registerClass(LongServer.self))
        defer { URLProtocol.unregisterClass(LongServer.self); LongServer.respond = nil }
        var profile = LocalProfile(); profile.help.notice = true
        let model = LocalClient(url: URL(string: "https://long.invalid/v1")!, profile: profile) { CGSize(width: 800, height: 600) }
        let done = expectation(description: "finished")
        var asked = 0, ran = 0, reply = ""
        LongServer.respond = {
            asked += 1
            return asked <= count ? #"{"choices":[{"message":{"tool_calls":[{"id":"1","function":\#(call)}]}}]}"# : #"{"choices":[{"message":{"tool_calls":[{"id":"2","function":{"name":"answer","arguments":"{\"content\":\"All done\"}"}}]}}]}"#
        }
        model.onToolCall = { p, send in
            guard p["tool"] as? String == "act" else { return send(Agent.result("ok")) }
            ran += 1
            var r = Agent.result("1. click: ok -> Button \"Archive\" in Mail", image: Data([1])); r["unchanged"] = !changes
            send(r)
        }
        model.onNotification = { method, p in
            if method == "item/completed", let t = (p["item"] as? [String: Any])?["text"] as? String { reply = t }
            if method == "turn/completed" { if reply.isEmpty { reply = String(describing: p) }; done.fulfill() }
        }
        _ = try await model.request("thread/start", [:])
        _ = try await model.request("turn/start", ["input": [["text": "Go"]]])
        await fulfillment(of: [done], timeout: 5)
        return (ran, reply)
    }
    let click = #"{"name":"click","arguments":"{\"x\":5,\"y\":5}"}"#, wait = #"{"name":"wait","arguments":"{\"value\":5}"}"#

    func testTheSameClickMayWorkManyTimes() async throws {
        let r = try await play(click, count: 9, changes: true) // a list that moves up under the pointer
        XCTAssertEqual(r.ran, 9); XCTAssertEqual(r.reply, "All done")
    }
    func testTheTrueNumberIsShownOnceBeforeTheEnd() {
        XCTAssertNil(LocalClient.tally([:], "")); XCTAssertNil(LocalClient.tally(["Button \"Save\"": 2], ""))
        let t = LocalClient.tally(["Button \"Next\"": 2, "Button \"Accept\"": 14], "Accept the first twenty")
        XCTAssertEqual(t?.times, 14); XCTAssertEqual(t?.text.contains("asked: \"Accept the first twenty\" You have used Button \"Accept\" 14 times so far"), true)
    }
    func testAClickThatDoesNothingIsStillStopped() async throws {
        let r = try await play(click, count: 9, changes: false)
        XCTAssertLessThan(r.ran, 4); XCTAssertNotEqual(r.reply, "All done")
    }
    func testWaitingForSomethingLongIsNotRepeating() async throws {
        let r = try await play(wait, count: 45, changes: false)
        XCTAssertEqual(r.ran, 45); XCTAssertEqual(r.reply, "All done")
    }
    func testWaitingEndsAtSomePoint() async throws {
        let r = try await play(wait, count: 500, changes: false)
        XCTAssertEqual(r.ran, 60); XCTAssertNotEqual(r.reply, "All done")
    }
    func testCountsRepeatedUseOfAControl() {
        var used: [String: Int] = [:]
        let l = "1. click: ok -> Button \"Accept\" in Google Chrome\n2. click: ok -> TextField \"Name\" in Google Chrome\n3. click: ok -> unidentified control in Notes\n4. click FAILED: no"
        XCTAssertEqual(LocalClient.counted(l, &used), l)
        XCTAssertEqual(LocalClient.counted("1. press: ok -> Button \"Accept\" in Google Chrome\n2. click: ok -> Button \"Next\" in Google Chrome\n3. click: ok -> TextField \"Name\" in Google Chrome", &used),
                       "1. press: ok -> Button \"Accept\" in Google Chrome (2nd time in this request)\n2. click: ok -> Button \"Next\" in Google Chrome\n3. click: ok -> TextField \"Name\" in Google Chrome")
        for n in 3...22 {
            let end = [3: "rd", 21: "st", 22: "nd"][n] ?? "th"
            XCTAssertEqual(LocalClient.counted("1. click: ok -> Button \"Accept\" in Google Chrome", &used), "1. click: ok -> Button \"Accept\" in Google Chrome (\(n)\(end) time in this request)")
        }
    }
}
