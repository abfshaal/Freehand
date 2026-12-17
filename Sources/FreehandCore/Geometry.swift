import CoreGraphics

/// Maps model screenshot pixels to global display points and back.
public struct ScreenMap: Equatable, Sendable {
    public var display: CGRect      // global points, top-left origin
    public var image: CGSize        // pixels sent to the model
    public init(display: CGRect, image: CGSize) { self.display = display; self.image = image }

    /// grid: make both sides a multiple of this. The picture is stretched by a percent or so, which toScreen undoes.
    public static func fit(display: CGRect, maxWidth: CGFloat, grid: CGFloat = 1) -> ScreenMap {
        let k = min(1, maxWidth / display.width)
        func side(_ v: CGFloat) -> CGFloat { max(1, (v * k / grid).rounded()) * grid }
        return ScreenMap(display: display, image: CGSize(width: side(display.width), height: side(display.height)))
    }
    /// Clamped inside the display, so a bad coordinate cannot leave it.
    public func toScreen(_ x: Double, _ y: Double) -> CGPoint {
        let px = min(max(x, 0), image.width - 1), py = min(max(y, 0), image.height - 1)
        return CGPoint(x: display.minX + px * display.width / image.width, y: display.minY + py * display.height / image.height)
    }
    public func toImage(_ r: CGRect) -> CGRect {
        let kx = image.width / display.width, ky = image.height / display.height
        return CGRect(x: (r.minX - display.minX) * kx, y: (r.minY - display.minY) * ky, width: r.width * kx, height: r.height * ky)
    }
}
