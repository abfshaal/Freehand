import Foundation

/// A model copies by reading the screen and writing the text out again, and in a long address or code it gets a character wrong.
/// The text that is really on screen is the authority: when what the model wrote is one word and a word on screen is nearly the same, that word is what gets copied.
public enum Exact {
    public static func match(_ wanted: String, in screen: String) -> String? {
        let w = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard w.count >= 6, !w.contains(where: \.isWhitespace), !screen.contains(w) else { return nil }
        let allowed = max(1, w.count / 8), mine = Array(w)
        var best: (text: String, distance: Int)?, tie = false
        for piece in Set(screen.split(whereSeparator: \.isWhitespace).map(String.init)) {
            for c in Set([piece, piece.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()[]{}<>.,;:"))]) where abs(c.count - w.count) <= allowed {
                let d = distance(mine, Array(c), limit: allowed)
                guard d <= allowed else { continue }
                if let b = best, d >= b.distance { if d == b.distance, c != b.text { tie = true }; continue }
                best = (c, d); tie = false
            }
        }
        return tie ? nil : best?.text
    }
    /// Edits needed to turn one into the other; anything above the limit comes back as limit + 1.
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(1, a.count) where i <= a.count {
            var last = row[0]; row[0] = i; var least = row[0]
            for j in 1...max(1, b.count) where j <= b.count {
                let keep = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, last + (a[i - 1] == b[j - 1] ? 0 : 1)); last = keep; least = min(least, row[j])
            }
            if least > limit { return limit + 1 }
        }
        return row[b.count]
    }
}
