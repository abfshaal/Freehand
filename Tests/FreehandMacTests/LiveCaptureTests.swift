import AppKit
import XCTest
import FreehandCore
@testable import FreehandMac

final class LiveCaptureTests: XCTestCase {
    /// Opt-in only. Capture is filtered to the test runner. No input, files or model.
    @MainActor func testLiveWindowChange() async throws {
        guard ProcessInfo.processInfo.environment["FREEHAND_ONLY_APP"] == "xctest" else { throw XCTSkip("Run with FREEHAND_ONLY_APP=xctest in an unlocked Mac session") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen Recording permission is missing") }
        _ = NSApplication.shared
        let screen = Screen(), display = try XCTUnwrap(NSScreen.screens.first)
        let rect = CGRect(x: display.frame.midX - 60, y: display.frame.midY - 60, width: 120, height: 120)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating; panel.hidesOnDeactivate = false; panel.ignoresMouseEvents = true
        panel.backgroundColor = .black; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let click = try Action.parse(["type": "click", "x": screen.map.image.width / 2, "y": screen.map.image.height / 2])
        do {
            _ = try await screen.jpeg(region: nil)
            XCTAssertNil(screen.change(for: click, map: screen.map))
            panel.backgroundColor = .white
            let limit = Date().addingTimeInterval(2)
            while screen.change(for: click, map: screen.map) == nil, Date() < limit { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(screen.change(for: click, map: screen.map), "the screen changed at the click target")
            _ = try await screen.jpeg(region: nil)
            XCTAssertNil(screen.change(for: click, map: screen.map))
        } catch { await screen.end(); throw error }
        await screen.end()
    }
}
