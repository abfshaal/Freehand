import XCTest
import CoreVideo
import FreehandCore
@testable import FreehandMac

final class AwarenessTests: XCTestCase {
    // A 2x display scaled down again for the model. No screen recording or desktop input.
    let map = ScreenMap(display: CGRect(x: 0, y: 0, width: 400, height: 300), image: CGSize(width: 200, height: 150))
    func frame(changed: CGRect = .zero) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 800, 600, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let px = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(px, [])
        defer { CVPixelBufferUnlockBaseAddress(px, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(px)), row = CVPixelBufferGetBytesPerRow(px)
        memset(base, 0, row * 600)
        for y in Int(changed.minY)..<Int(changed.maxY) {
            memset(base + y * row + Int(changed.minX) * 4, 255, Int(changed.width) * 4)
        }
        return px
    }

    func testWindowAndKeyboardFocusChanges() throws {
        let a = AXNode.app(101), b = AXNode.app(202)
        let initial = DesktopFocus(pid: 10, window: a, field: a)
        let dialog = DesktopFocus(pid: 10, window: b, field: a)
        let otherField = DesktopFocus(pid: 10, window: a, field: b)
        XCTAssertNotNil(initial.change(to: dialog, for: .click))
        XCTAssertNotNil(initial.change(to: otherField, for: .type))
        XCTAssertNil(initial.change(to: otherField, for: .click))
        XCTAssertNil(initial.change(to: initial, for: .key))
    }

    func testFocusFollowsTheAppThatWasClickedButNotAnIntruder() throws {
        let a = AXNode.app(101), b = AXNode.app(202)
        let early = DesktopFocus(pid: 10, window: a, field: a) // read straight after the click
        let field = DesktopFocus(pid: 10, window: a, field: b), other = DesktopFocus(pid: 20, window: b, field: b)
        XCTAssertNil(early.settled(into: field, aimedAt: 10).change(to: field, for: .type))
        XCTAssertNil(early.settled(into: other, aimedAt: 20).change(to: other, for: .type), "the click was on the other app's window")
        XCTAssertNotNil(early.settled(into: other, aimedAt: 10).change(to: other, for: .type), "something else came to the front")
    }

    func testMacDesktopStopsUsingLostCapture() async throws {
        let desktop = MacDesktop(), initial = try frame()
        desktop.screen.receive(initial, significant: true)
        try desktop.screen.remember(initial, map: desktop.screen.map)
        let click = try Action.parse(["type": "click", "x": 80, "y": 40])
        let stable = await desktop.changeSinceScreenshot(for: click)
        XCTAssertNil(stable)
        await desktop.screen.end()
        let missing = await desktop.changeSinceScreenshot(for: click)
        XCTAssertNotNil(missing)
    }

    func testDragChecksBothEndsWithoutResamplingTheDesktop() throws {
        let reference = VisualSnapshot(map: map, width: 800, height: 600) { _, _ in .zero }
        let drag = try Action.parse(["type": "drag", "x": 10, "y": 10, "to_x": 120, "to_y": 90])
        var reads = 0
        let reason = reference.change(for: drag, map: map, width: 800, height: 600) { x, y in
            reads += 1
            return x > 400 && y > 300 ? SIMD3(repeating: 255) : .zero
        }
        XCTAssertEqual(reason, "the drop target changed")
        XCTAssertLessThan(reads, 300)
    }

    func testLiveChangeAtClickButNotElsewhere() throws {
        let screen = Screen(), initial = try frame()
        screen.receive(initial, significant: true)
        try screen.remember(initial, map: map)
        let click = try Action.parse(["type": "click", "x": 150, "y": 50])
        screen.receive(try frame(changed: CGRect(x: 0, y: 0, width: 300, height: 300)), significant: true)
        XCTAssertNil(screen.change(for: click, map: map))
        screen.receive(try frame(changed: CGRect(x: 580, y: 180, width: 40, height: 40)), significant: false)
        XCTAssertNotNil(screen.change(for: click, map: map))
    }
}
