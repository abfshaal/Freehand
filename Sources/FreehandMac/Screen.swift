import AppKit
import CoreImage
import FreehandCore
import ScreenCaptureKit

/// Live capture of the main display. Keeps only the newest frame, in memory.
public final class Screen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "screen"), ci = CIContext()
    private var stream: SCStream?, latest: CVPixelBuffer?, lastChange = Date.distantPast
    public static let modelWidth: CGFloat = 1440

    public var map: ScreenMap { ScreenMap.fit(display: CGDisplayBounds(CGMainDisplayID()), maxWidth: Self.modelWidth) }

    public func begin() async throws {
        if lock.withLock({ stream != nil }) { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { throw CodexError(message: "No display to capture") }
        let me = content.applications.filter { $0.processID == getpid() } // keep our own overlay out of the picture
        // Tests may go to a cloud model, so they see the app under test and nothing else on the screen.
        let only = ProcessInfo.processInfo.environment["FREEHAND_ONLY_APP"].map { n in content.applications.filter { $0.applicationName == n } }
        let filter = only.map { SCContentFilter(display: display, including: $0, exceptingWindows: []) } ?? SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let c = SCStreamConfiguration(), scale = CGFloat(filter.pointPixelScale)
        c.width = Int(CGFloat(display.width) * scale); c.height = Int(CGFloat(display.height) * scale)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 20); c.queueDepth = 4
        c.pixelFormat = kCVPixelFormatType_32BGRA; c.showsCursor = true
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        let extra: SCStream? = lock.withLock { if stream == nil { stream = s; return nil }; return s }
        if let extra { try? await extra.stopCapture() }
    }
    public func end() async {
        let s = lock.withLock { () -> SCStream? in defer { stream = nil; latest = nil }; return stream }
        try? await s?.stopCapture()
    }
    public func stream(_ s: SCStream, didStopWithError error: Error) { lock.withLock { if stream === s { stream = nil; latest = nil } } }

    public func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, let px = b.imageBuffer else { return }
        lock.withLock { latest = px; lastChange = Date() } // "complete" frames only arrive when something changed
    }

    /// Wait until the screen stops changing, but never long.
    public func settle(quiet: TimeInterval = 0.12, limit: TimeInterval = 1.2) async {
        let t0 = Date()
        try? await Task.sleep(for: .milliseconds(90)) // two frames, so a change that has just begun is seen
        while Date().timeIntervalSince(t0) < limit, Date().timeIntervalSince(lock.withLock { lastChange }) < quiet {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    static func menuIsOpen() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
    }
    /// A dismissed menu flashes, then fades, and its app throws away clicks until it is gone.
    static func waitForMenuToClose() async {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 0.9, menuIsOpen() { try? await Task.sleep(for: .milliseconds(15)) }
        try? await Task.sleep(for: .milliseconds(40))
    }

    public func jpeg(region: CGRect?) async throws -> Data {
        try await begin()
        let t0 = Date(); var px = lock.withLock { latest }
        while px == nil, Date().timeIntervalSince(t0) < 3 { try await Task.sleep(for: .milliseconds(15)); px = lock.withLock { latest } }
        guard let px else { throw CodexError(message: "No screen image. Check Screen Recording permission") }
        var img = CIImage(cvPixelBuffer: px)
        let full = img.extent, m = map
        if let region {
            let k = full.width / m.image.width
            let r = CGRect(x: region.minX * k, y: full.height - region.maxY * k, width: region.width * k, height: region.height * k).intersection(full)
            guard !r.isEmpty else { throw CodexError(message: "That region is off screen") }
            img = img.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        let target = region == nil ? m.image.width : min(img.extent.width, Self.modelWidth)
        let k = target / img.extent.width
        if k < 1 { img = img.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": k, "inputAspectRatio": 1.0]) }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let d = ci.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [quality: 0.72]) else { throw CodexError(message: "Could not encode the screen") }
        return d
    }
}
