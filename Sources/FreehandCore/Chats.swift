import Foundation
import SQLite3

/// What may be looked at to get to know the user's Mac. The user ticks each one.
public enum LearnSource: String, CaseIterable, Sendable { case apps, pages, opened, claudeCode, codex, webChats }

/// What the user typed to their coding agents, from the files those keep on this Mac, and the titles of their chats on the web.
/// Only the user's own words: no answers, no code, no files. Anything that looks like a key or an email address is blanked out.
public struct Chats: Sendable {
    public struct Chat: Equatable, Sendable {
        public var id: String, source: LearnSource, title: String, folder: String, last: Date, said: [String]
    }
    let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }
    static let longest = 600 // characters of one message

    public func all(_ s: LearnSource) -> [Chat] {
        switch s {
        case .claudeCode: claudeCode()
        case .codex: codex()
        case .webChats: web()
        case .apps, .pages, .opened: []
        }
    }

    private func lines(_ path: String) -> [[String: Any]] {
        guard let s = try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    /// One chat for each id, newest first.
    private static func grouped(_ rows: [(id: String, at: Date, folder: String, text: String)], _ s: LearnSource, titles: [String: String] = [:]) -> [Chat] {
        var out: [String: Chat] = [:]
        for r in rows {
            let t = clean(r.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !(t.hasPrefix("/") && !t.contains(" ")) else { continue } // a command such as /clear
            var c = out[r.id] ?? Chat(id: r.id, source: s, title: titles[r.id] ?? "", folder: r.folder, last: r.at, said: [])
            c.said.append(Past.clip(t, longest)); c.last = max(c.last, r.at); out[r.id] = c
        }
        return out.values.sorted { $0.last > $1.last }
    }
    private func claudeCode() -> [Chat] {
        Self.grouped(lines(".claude/history.jsonl").compactMap { o in
            guard let text = o["display"] as? String, let ms = (o["timestamp"] as? NSNumber)?.doubleValue else { return nil }
            let folder = ((o["project"] as? String ?? "") as NSString).lastPathComponent, at = Date(timeIntervalSince1970: ms / 1000)
            return (o["sessionId"] as? String ?? "\(folder) \(Int(ms / 86_400_000))", at, folder, text)
        }, .claudeCode)
    }
    private func codex() -> [Chat] {
        let names = Dictionary(lines(".codex/session_index.jsonl").compactMap { o in (o["id"] as? String).map { ($0, o["thread_name"] as? String ?? "") } }, uniquingKeysWith: { $1 })
        return Self.grouped(lines(".codex/history.jsonl").compactMap { o in
            guard let id = o["session_id"] as? String, let text = o["text"] as? String, let ts = (o["ts"] as? NSNumber)?.doubleValue else { return nil }
            return (id, Date(timeIntervalSince1970: ts), "", text)
        }, .codex, titles: names)
    }
    /// ChatGPT and Claude keep web chats on their own servers. A browser's history knows their titles, and only those two sites are asked for.
    private func web() -> [Chat] {
        let root = home.appendingPathComponent("Library/Application Support"), fm = FileManager.default
        var out: [String: Chat] = [:]
        for b in ["Google/Chrome", "Arc/User Data", "BraveSoftware/Brave-Browser", "Microsoft Edge"] {
            for p in (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(b).path)) ?? [] {
                let f = root.appendingPathComponent("\(b)/\(p)/History")
                guard fm.fileExists(atPath: f.path) else { continue }
                for c in Self.titles(f) where out[c.id].map({ $0.last < c.last }) ?? true { out[c.id] = c }
            }
        }
        return out.values.sorted { $0.last > $1.last }
    }
    private static func titles(_ f: URL) -> [Chat] {
        var db: OpaquePointer?, q: OpaquePointer?, out: [Chat] = []
        defer { sqlite3_finalize(q); sqlite3_close(db) }
        // Read as it is: the browser has the file open and must not be held up.
        guard sqlite3_open_v2(f.absoluteString + "?immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT url, title, last_visit_time FROM urls WHERE (url LIKE 'https://chatgpt.com/c/%' OR url LIKE 'https://claude.ai/chat/%') AND title <> '' ORDER BY last_visit_time DESC LIMIT 300", -1, &q, nil) == SQLITE_OK else { return [] }
        while sqlite3_step(q) == SQLITE_ROW {
            guard let u = sqlite3_column_text(q, 0).flatMap({ URL(string: String(cString: $0)) }), let t = sqlite3_column_text(q, 1) else { continue }
            let at = Date(timeIntervalSince1970: Double(sqlite3_column_int64(q, 2)) / 1_000_000 - 11_644_473_600) // counted from the year 1601
            out.append(Chat(id: u.path(), source: .webChats, title: clean(String(cString: t)), folder: u.host() == "claude.ai" ? "Claude" : "ChatGPT", last: at, said: []))
        }
        return out
    }

    /// Keys and tokens are long runs of letters and digits; words, paths and web addresses are not.
    public static func clean(_ s: String) -> String {
        s.replacing(#/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/#, with: "•••").replacing(#/[A-Za-z0-9_\-+=]{20,}/#) { m in
            let t = m.output
            return t.contains(where: \.isNumber) && t.contains(where: \.isLetter) ? "•••" : String(t)
        }
    }
}
