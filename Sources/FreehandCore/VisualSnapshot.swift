import Foundation

/// Small local fingerprint of a full screenshot. Compare only the area the model
/// intends to touch; video or a blinking caret elsewhere shouldn't stall a task.
public struct VisualSnapshot: Sendable {
    public let map: ScreenMap
    private let columns: Int, rows: Int
    private let samples: [SIMD3<UInt8>]

    public init(map: ScreenMap, width: Int, height: Int, pixel: (Int, Int) -> SIMD3<UInt8>) {
        self.map = map
        let cols = max(1, Int(map.display.width / 3)), lines = max(1, Int(map.display.height / 3))
        columns = cols; rows = lines
        var colors = [SIMD3<UInt8>]()
        colors.reserveCapacity(cols * lines)
        for y in 0..<lines {
            let py = y * height / lines
            for x in 0..<cols { colors.append(pixel(x * width / cols, py)) }
        }
        samples = colors
    }

    /// How many sampled points differ from another view of the same screen. The menu bar is left out: its clock ticks.
    public func difference(from other: VisualSnapshot) -> Int? {
        guard map == other.map, samples.count == other.samples.count else { return nil }
        var n = 0
        for i in (min(rows, 12) * columns)..<samples.count {
            let a = samples[i], b = other.samples[i]
            if (0..<3).contains(where: { abs(Int(a[$0]) - Int(b[$0])) > 40 }) { n += 1 }
        }
        return n
    }

    public func change(for action: Action, map: ScreenMap, width: Int, height: Int, pixel: (Int, Int) -> SIMD3<UInt8>) -> String? {
        guard self.map == map else { return "the display geometry changed" }
        guard [.click, .drag].contains(action.kind), let x = action.x, let y = action.y else { return nil }
        func changed(_ x: Double, _ y: Double) -> Bool {
            let p = map.toScreen(x, y)
            let cx = Int((p.x - map.display.minX) * Double(columns) / map.display.width)
            let cy = Int((p.y - map.display.minY) * Double(rows) / map.display.height)
            var total = 0, different = 0
            for j in max(0, cy - 5)...min(rows - 1, cy + 5) {
                for i in max(0, cx - 5)...min(columns - 1, cx + 5) {
                    let a = samples[j * columns + i], b = pixel(i * width / columns, j * height / rows)
                    total += 1
                    if (0..<3).contains(where: { abs(Int(a[$0]) - Int(b[$0])) > 40 }) { different += 1 }
                }
            }
            // Allow small cursor/hover changes. A replaced or obscured control needs a fresh look.
            return different * 5 >= total
        }
        if changed(x, y) { return "the screen changed at the \(action.kind.rawValue) target" }
        if let x = action.toX, let y = action.toY, changed(x, y) { return "the drop target changed" }
        return nil
    }
}
