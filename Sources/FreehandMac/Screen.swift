import AppKit
import CoreImage
import FreehandCore
import ScreenCaptureKit

/// Live capture of the main display. Keeps only the newest frame, in memory.
public final class Screen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "screen"), ci = CIContext()
    private var stream: SCStream?, latest: CVPixelBuffer?, lastChange = Date.distantPast
    private var reference: VisualSnapshot?, generation = 0, filter: SCContentFilter?
    /// Widest screenshot to send. Codex gets 1440 to save tokens. An open model needs about one pixel per screen point:
    /// on a 2560-wide display, Inkling hit 52 of 72 small browser targets at 1440, and all 72 at 2560.
    public static let modelWidth: CGFloat = {
        let env = ProcessInfo.processInfo.environment
        if let w = env["FREEHAND_WIDTH"].flatMap(Double.init), w >= 640 { return w }
        return localModel ? 2560 : 1440
    }()
    /// A model server chosen in setup, or with FREEHAND_LOCAL_URL.
    private static var localModel: Bool { if case .server = Preferences.load().brain { return true }; return false }

    /// Inkling sees in blocks of 40 pixels. With part of a block left over at the edge, its clicks land half a block or a whole one to the side.
    private static let grid: CGFloat = localModel ? 40 : 1

    public var map: ScreenMap { ScreenMap.fit(display: CGDisplayBounds(CGMainDisplayID()), maxWidth: Self.modelWidth, grid: Self.grid) }

    public func begin() async throws {
        let (active, session) = lock.withLock { (stream != nil, generation) }
        if active { return }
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
        // The first complete frame can arrive before startCapture returns. A
        // static screen may never produce a second one. Claim the stream first.
        guard try lock.withLock({
            guard session == generation else { throw Stopped() }
            guard stream == nil else { return false }
            stream = s; self.filter = filter; return true
        }) else { return }
        do { try await s.startCapture() }
        catch { lock.withLock { if stream === s { clear() } }; throw error }
        if lock.withLock({ stream !== s }) { try? await s.stopCapture(); throw Stopped() }
    }
    private func clear() {
        generation += 1; stream = nil; filter = nil; latest = nil; reference = nil; lastChange = .distantPast
    }
    public func end() async {
        let s = lock.withLock { () -> SCStream? in defer { clear() }; return stream }
        try? await s?.stopCapture()
    }
    public func stream(_ s: SCStream, didStopWithError error: Error) { lock.withLock { if stream === s { clear() } } }

    public func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete, let px = b.imageBuffer else { return }
        // "complete" frames only arrive when something changed. A spinner or a blinking cursor never stops, so a small spot does not count as the screen changing.
        let full = Double(CVPixelBufferGetWidth(px) * CVPixelBufferGetHeight(px)), rects = info[.dirtyRects] as? [Any]
        let changed = rects.map { $0.reduce(0.0) { $0 + Self.area($1, full) } } ?? full
        receive(px, significant: changed > full * 0.004, from: s)
    }

    func receive(_ px: CVPixelBuffer, significant: Bool, from source: SCStream? = nil) {
        lock.withLock {
            guard source === stream else { return }
            latest = px
            if significant { lastChange = Date() }
        }
    }

    private func withPixels<T>(_ px: CVPixelBuffer, _ read: (Int, Int, (Int, Int) -> SIMD3<UInt8>) -> T) throws -> T {
        guard CVPixelBufferLockBaseAddress(px, .readOnly) == kCVReturnSuccess else { throw CodexError(message: "Cannot lock screen frame") }
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(px) else { throw CodexError(message: "Cannot read screen frame") }
        let stride = CVPixelBufferGetBytesPerRow(px)
        return read(CVPixelBufferGetWidth(px), CVPixelBufferGetHeight(px)) { x, y in
            let p = base.advanced(by: y * stride + x * 4).assumingMemoryBound(to: UInt8.self)
            return SIMD3(p[0], p[1], p[2])
        }
    }

    func remember(_ px: CVPixelBuffer, map: ScreenMap, session: Int = 0) throws {
        let view = try withPixels(px) { VisualSnapshot(map: map, width: $0, height: $1, pixel: $2) }
        try lock.withLock {
            guard session == generation else { throw Stopped() }
            reference = view
        }
    }

    /// One frame without the pointer, as a fingerprint.
    func bare() async -> VisualSnapshot? {
        guard let f = lock.withLock({ filter }) else { return nil }
        let m = map, c = SCStreamConfiguration()
        c.width = Int(m.display.width); c.height = Int(m.display.height); c.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: c) else { return nil }
        let w = img.width, h = img.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = data.withUnsafeMutableBytes { b -> Bool in
            guard let g = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            g.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard drawn else { return nil }
        return VisualSnapshot(map: m, width: w, height: h) { x, y in let i = (y * w + x) * 4; return SIMD3(data[i], data[i + 1], data[i + 2]) }
    }

    /// A sharp picture of the screen or a part of it (in points of the main display), without the pointer and Freehand's own drawings.
    func picture(of area: CGRect?) async throws -> CGImage {
        try await begin()
        guard let f = lock.withLock({ filter }) else { throw CodexError(message: "No screen image. Check Screen Recording permission") }
        let c = SCStreamConfiguration(), k = CGFloat(f.pointPixelScale), display = map.display
        c.width = Int(display.width * k); c.height = Int(display.height * k); c.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: c)
        guard let area else { return img }
        guard let r = Self.pixels(area, on: display, scale: k), let part = img.cropping(to: r) else { throw CodexError(message: "that area is off screen") }
        return part
    }
    static func pixels(_ area: CGRect, on display: CGRect, scale: CGFloat) -> CGRect? {
        let r = area.intersection(display)
        return r.width < 1 || r.height < 1 ? nil : CGRect(x: (r.minX - display.minX) * scale, y: (r.minY - display.minY) * scale, width: r.width * scale, height: r.height * scale).integral
    }

    func change(for action: Action, map: ScreenMap) -> String? {
        let (before, frame) = lock.withLock { (reference, latest) }
        guard let before, let frame else { return "the live screen is unavailable" }
        guard before.map == map else { return "the display geometry changed" }
        guard [.click, .drag].contains(action.kind) else { return nil }
        do { return try withPixels(frame) { before.change(for: action, map: map, width: $0, height: $1, pixel: $2) } }
        catch { return error.localizedDescription }
    }

    private static func area(_ r: Any, _ full: Double) -> Double {
        if let v = r as? NSValue, !(r is NSNumber) { return v.rectValue.width * v.rectValue.height }
        if CFGetTypeID(r as CFTypeRef) == CFDictionaryGetTypeID(), let c = CGRect(dictionaryRepresentation: r as! CFDictionary) { return c.width * c.height }
        return full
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

    public func jpeg(region: CGRect?, preview: Bool = false) async throws -> Data {
        try await begin()
        let t0 = Date(), session = lock.withLock { generation }; var px = lock.withLock { latest }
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
        let size = region == nil ? m.image : ScreenMap.fit(display: img.extent, maxWidth: 1440, grid: Self.grid).image
        let kx = size.width / img.extent.width, ky = size.height / img.extent.height
        if kx != 1 || ky != 1 { img = img.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": ky, "inputAspectRatio": kx / ky]) }
        img = img.cropped(to: CGRect(origin: .zero, size: size)) // rounding can add a row
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let d = ci.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [quality: 0.72]) else { throw CodexError(message: "Could not encode the screen") }
        if region == nil, !preview { try remember(px, map: m, session: session) }
        return d
    }
}
