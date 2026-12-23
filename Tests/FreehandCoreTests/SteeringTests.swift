import XCTest
@testable import FreehandCore

private final class Inference: URLProtocol {
    static var respond: (() -> String)?
    override class func canInit(with r: URLRequest) -> Bool { r.url?.host == "inference.invalid" }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        DispatchQueue.global().async { [self] in answer() } // one slow answer must not hold up the next request
    }
    private func answer() {
        guard let data = Self.respond.map({ Data($0().utf8) }) else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class SteeringTests: XCTestCase {
    func testRejectedActionInvalidatesLaterGroupsInSameReply() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Inference.self))
        defer { URLProtocol.unregisterClass(Inference.self); Inference.respond = nil }
        let model = LocalClient(url: URL(string: "https://inference.invalid/v1")!) { CGSize(width: 800, height: 600) }
        let done = expectation(description: "replanned")
        var first = true, actions = 0
        Inference.respond = {
            defer { first = false }
            if first {
                return #"{"choices":[{"message":{"tool_calls":[{"id":"1","function":{"name":"click","arguments":"{\"x\":1,\"y\":2}"}},{"id":"2","function":{"name":"read_ui","arguments":"{}"}},{"id":"3","function":{"name":"key","arguments":"{\"keys\":\"return\"}"}}]}}]}"#
            }
            return #"{"choices":[{"message":{"content":"Stopped"}}]}"#
        }
        model.onToolCall = { p, reply in
            if p["tool"] as? String == "act" { actions += 1; reply(Agent.result("NOT RUN: target changed", image: Data([1]), ok: false)) }
            else { reply(Agent.result("UI")) }
        }
        model.onNotification = { method, _ in if method == "turn/completed" { done.fulfill() } }
        _ = try await model.request("thread/start", [:])
        _ = try await model.request("turn/start", ["input": [["text": "Click and submit"]]])
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(actions, 1)
    }
    func testCorrectionDuringControlLookupCancelsRepairAndDispatch() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Inference.self))
        defer { URLProtocol.unregisterClass(Inference.self); Inference.respond = nil }
        var profile = LocalProfile(); profile.help.lenient = true
        let model = LocalClient(url: URL(string: "https://inference.invalid/v1")!, profile: profile) { CGSize(width: 800, height: 600) }
        let done = expectation(description: "replanned"), lookup = expectation(description: "reading menu")
        let steered = StopFlag()
        var first = true
        Inference.respond = {
            defer { first = false }
            if first { return #"{"choices":[{"message":{"tool_calls":[{"id":"1","function":{"name":"set_value","arguments":"{\"element\":\"e1\",\"text\":\"Blue\"}"}}]}}]}"# }
            return #"{"choices":[{"message":{"content":"Stopped"}}]}"#
        }
        model.onToolCall = { p, reply in
            if p["tool"] as? String == "act" { XCTFail("Obsolete action dispatched during repair"); reply(Agent.result("failed", ok: false)); return }
            Task {
                if !steered.isSet {
                    steered.set()
                    _ = try await model.request("turn/steer", ["input": [["text": "Leave it alone"]]])
                    lookup.fulfill()
                }
                reply(Agent.result("e1 PopUpButton \"Color\" = Red at 20,40"))
            }
        }
        model.onNotification = { method, _ in if method == "turn/completed" { done.fulfill() } }
        _ = try await model.request("thread/start", [:])
        _ = try await model.request("turn/start", ["input": [["text": "Change to blue"]]])
        await fulfillment(of: [lookup, done], timeout: 3)
        model.onToolCall = nil
    }
    func testCorrectionDuringInferenceDiscardsOldTools() async throws {
        XCTAssertTrue(URLProtocol.registerClass(Inference.self))
        defer { URLProtocol.unregisterClass(Inference.self); Inference.respond = nil }
        let model = LocalClient(url: URL(string: "https://inference.invalid/v1")!) { CGSize(width: 800, height: 600) }
        let started = expectation(description: "planning"), done = expectation(description: "corrected response")
        let release = DispatchSemaphore(value: 0)
        var first = true
        Inference.respond = {
            if first {
                first = false; started.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                return #"{"choices":[{"message":{"tool_calls":[{"id":"1","function":{"name":"type","arguments":"{\"text\":\"stale\"}"}}]}}]}"#
            }
            return #"{"choices":[{"message":{"content":"Cancelled"}}]}"#
        }
        model.onToolCall = { _, reply in XCTFail("An obsolete action reached the desktop"); reply([:]) }
        model.onNotification = { method, p in
            if method == "item/completed", (p["item"] as? [String: Any])?["text"] as? String == "Cancelled" { done.fulfill() }
        }
        _ = try await model.request("thread/start", [:])
        _ = try await model.request("turn/start", ["input": [["text": "Type stale"]]])
        await fulfillment(of: [started], timeout: 3)
        _ = try await model.request("turn/steer", ["input": [["text": "Don't type anything"]]])
        release.signal()
        await fulfillment(of: [done], timeout: 3)
    }
    /// Answers each request in turn; the user says the given words while the first one is being answered.
    private func play(_ replies: [String], saying: String, hold: Bool = false) async throws -> (asked: Int, acts: Int, waited: Double) {
        XCTAssertTrue(URLProtocol.registerClass(Inference.self))
        defer { URLProtocol.unregisterClass(Inference.self); Inference.respond = nil }
        let model = LocalClient(url: URL(string: "https://inference.invalid/v1")!) { CGSize(width: 800, height: 600) }
        let done = expectation(description: "finished"), box = Counter(), said = expectation(description: "said")
        Inference.respond = {
            let n = box.next()
            if n == 0 {
                Task { _ = try await model.request("turn/steer", ["input": [["text": saying]]]); said.fulfill() }
                if hold { Thread.sleep(forTimeInterval: 1.5) } else { Thread.sleep(forTimeInterval: 0.2) }
            }
            return replies[min(n, replies.count - 1)]
        }
        model.onToolCall = { p, reply in if p["tool"] as? String == "act" { box.act() }; reply(Agent.result("ok", image: Data([1]))) }
        model.onNotification = { method, _ in if method == "turn/completed" { done.fulfill() } }
        _ = try await model.request("thread/start", [:]); let t = Date()
        _ = try await model.request("turn/start", ["input": [["text": "Open the notes"]]])
        await fulfillment(of: [said, done], timeout: 5)
        return (box.asked, box.acts, Date().timeIntervalSince(t))
    }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private(set) var asked = 0, acts = 0
        func next() -> Int { lock.withLock { defer { asked += 1 }; return asked } }
        func act() { lock.withLock { acts += 1 } }
    }
    private let answer = #"{"choices":[{"message":{"tool_calls":[{"id":"1","function":{"name":"answer","arguments":"{\"content\":\"Done.\"}"}}]}}]}"#
    private let click = #"{"choices":[{"message":{"tool_calls":[{"id":"2","function":{"name":"click","arguments":"{\"x\":1,\"y\":2}"}}]}}]}"#
    func testAnAnswerThatPassesOverNewWordsIsSentBackOnce() async throws {
        let r = try await play([click, answer, click, answer], saying: "No, the calendar")
        XCTAssertEqual(r.acts, 1); XCTAssertEqual(r.asked, 4)
        let stubborn = try await play([click, answer], saying: "That's nice")
        XCTAssertEqual(stubborn.asked, 3, "asked once more, then taken at its word"); XCTAssertEqual(stubborn.acts, 0)
    }
    func testAQuestionMayBeAnsweredInWords() async throws {
        let r = try await play([click, answer], saying: "Do you see it?\n(Probably a question or remark for you: answer in text)")
        XCTAssertEqual(r.asked, 2)
    }
    func testNewWordsDoNotWaitForTheOldAnswer() async throws {
        let r = try await play([click, click, answer], saying: "No, the calendar", hold: true)
        XCTAssertLessThan(r.waited, 1.4); XCTAssertEqual(r.acts, 1)
    }
}
