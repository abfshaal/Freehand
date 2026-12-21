import XCTest
@testable import FreehandCore

private final class Inference: URLProtocol {
    static var respond: (() -> String)?
    override class func canInit(with r: URLRequest) -> Bool { r.url?.host == "inference.invalid" }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        let data = Data(Self.respond!().utf8)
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
}
