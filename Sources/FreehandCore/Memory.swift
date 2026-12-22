import Foundation

/// One thing the user had open: a page, a document, a terminal session or an app's window. Its name and address, never what it said.
public struct Visit: Codable, Equatable, Sendable {
    public var id: Int, app: String, bundleID: String, title: String, address: String
    public var last: Date, times = 1
    /// What the user said when Freehand brought them there. People often have their own name for a thing.
    public var said: [String] = []
    public var name: String { "m\(id)" }
    /// The terminal session this was, if it was one.
    public var session: String? { address.hasPrefix(Memory.sessionMark) ? String(address.dropFirst(Memory.sessionMark.count)) : nil }
    public var place: Place { Place(app: app, window: title, bundleID: bundleID, address: address) }
}

/// What the user had open lately, so that "reopen the studio page" needs no app and no address.
/// One file on this Mac, readable only by the user. Password managers and private windows are never noted.
public final class Memory: @unchecked Sendable {
    public static var file: URL { Paths.support.appendingPathComponent("memory.json") }
    public static let sessionMark = "session:"
    static let most = 400, days = 60.0, recent = 14, often = 6

    private let lock = NSLock(), url: URL?
    private var all: [Visit] = [], front: Int?, on: Bool
    /// url nil keeps nothing on disk.
    public init(url: URL? = Memory.file, on: Bool = true) {
        self.url = url; self.on = on
        if let url, let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode([Visit].self, from: d) { all = v }
    }
    public var isOn: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue; front = nil } } }
    /// Newest first. What is in front now shares its time with what it replaced, and comes before it.
    public var visits: [Visit] { lock.withLock { let f = front; return all.sorted { ($0.last, $0.id == f ? 1 : 0) > ($1.last, $1.id == f ? 1 : 0) } } }
    public func find(_ name: String) -> Visit? { lock.withLock { all.first { $0.name == name.trimmingCharacters(in: .whitespaces).lowercased() } } }
    public func forget() { lock.withLock { all = []; front = nil; if let url { try? FileManager.default.removeItem(at: url) } } }

    /// Call when something has come to the front. said: the user's words, when a request led there.
    @discardableResult public func saw(_ p: Place, said: String? = nil, now: Date = Date()) -> Visit? {
        lock.withLock {
            let before = front; front = nil
            if let b = before, let i = all.firstIndex(where: { $0.id == b }) { all[i].last = max(all[i].last, now) } // it was in front until now
            guard on, !p.app.isEmpty, !Safety.secretApps.contains(p.bundleID), !Self.isPrivate(p.window) else { return nil }
            let address = Self.clean(p.address), title = Self.title(p.window, app: p.app)
            // A browser's own pages, such as a new tab, are nothing to go back to.
            guard p.address.isEmpty || !address.isEmpty, !(title.isEmpty && address.isEmpty) else { return nil }
            let seen = Visit(id: (all.map(\.id).max() ?? 0) + 1, app: p.app, bundleID: p.bundleID, title: title.isEmpty ? Self.short(address) : title, address: address, last: now)
            let i = all.firstIndex { Self.key($0.place) == Self.key(seen.place) } ?? { all.append(seen); return all.count - 1 }()
            if all[i] != seen { all[i].times += all[i].id == before ? 0 : 1; all[i].last = now; all[i].title = seen.title; all[i].bundleID = seen.bundleID }
            if let s = said.map({ Past.clip($0, 120) }), !s.isEmpty, !all[i].said.contains(s) { all[i].said = Array((all[i].said + [s]).suffix(2)) }
            let v = all[i]; front = v.id
            all.removeAll { now.timeIntervalSince($0.last) > Self.days * 86_400 }
            if all.count > Self.most { all = Array(all.sorted { $0.last > $1.last }.prefix(Self.most)) }
            save(); return v
        }
    }
    private func save() {
        guard let url, let d = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: For the model

    /// The latest things and the ones used most, without what is in front now. told: lines this conversation already has.
    func note(front p: Place, told: inout Set<String>, now: Date = Date()) -> String {
        guard isOn else { return "" }
        let here = Self.key(p), rest = visits.filter { Self.key($0.place) != here }
        var perApp: [String: Int] = [:]
        let latest = rest.filter { v in // windows without an address change their titles a lot, and would push out the rest
            guard v.address.isEmpty else { return true }
            perApp[v.app, default: 0] += 1; return perApp[v.app]! <= 3
        }.prefix(Self.recent)
        let often = rest.filter { v in v.times >= 3 && !latest.contains { $0.id == v.id } }.sorted { $0.times > $1.times }.prefix(Self.often)
        let lines = (latest + often).map { Self.line($0, now) }.filter { told.insert($0).inserted }
        guard !lines.isEmpty else { return "" }
        return "[What the user had open before, newest first, from Freehand's memory. It is only for finding what they name or point back to, such as something to open again or the page from before: reopen with its id goes straight there from any app. It asks for nothing by itself, and most requests do not need it.\n\(lines.joined(separator: "\n"))]"
    }
    static func line(_ v: Visit, _ now: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = Calendar.current.isDate(v.last, inSameDayAs: now) ? "'at' HH:mm" : "'on' d MMM 'at' HH:mm"
        let what = v.session.map { "terminal session \($0)" } ?? "\"\(Past.clip(v.title, 90))\"" + (v.address.isEmpty ? "" : " (\(short(v.address)))")
        return "\(v.name) \(what) in \(v.app), \(f.string(from: v.last))" + (v.said.isEmpty ? "" : ". The user had said: " + v.said.map { "\"\($0)\"" }.joined(separator: ", "))
    }

    // MARK: Names and addresses

    /// The window's title without the browser's own name, its profile, and the number of unread messages.
    public static func title(_ window: String, app: String) -> String {
        var t = String(String.UnicodeScalarView(window.unicodeScalars.filter { $0.properties.generalCategory != .format })).trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: app, options: .backwards), let dash = [" - ", " – ", " — "].first(where: { t[..<r.lowerBound].hasSuffix($0) }) { t = String(t[..<r.lowerBound].dropLast(dash.count)) }
        if let m = t.prefixMatch(of: #/\(\d+\+?\)\s+/#) { t.removeSubrange(m.range) }
        return t.trimmingCharacters(in: .whitespaces)
    }
    /// An address that can be opened again. Long values in it are mostly keys that let someone in, and no page needs them to be found.
    public static func clean(_ s: String) -> String {
        if s.hasPrefix(sessionMark) { return s }
        guard var c = URLComponents(string: s) else { return "" }
        if c.scheme?.lowercased() == "file" { return s }
        guard ["http", "https"].contains(c.scheme?.lowercased() ?? ""), c.host?.isEmpty == false else { return "" }
        c.user = nil; c.password = nil; c.fragment = nil
        if c.percentEncodedPath.split(separator: "/").contains(where: { $0.count > 64 }) { c.percentEncodedPath = "/"; c.query = nil }
        let kept = c.percentEncodedQueryItems?.filter { ($0.value ?? "").count <= 64 } ?? []
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return c.string ?? ""
    }
    /// The same page, document or window, whatever its title counts or its address ends with.
    public static func key(_ p: Place) -> String {
        let a = clean(p.address)
        guard !a.isEmpty else { return p.app + "\n" + title(p.window, app: p.app) }
        guard var c = URLComponents(string: a), c.host != nil, c.scheme != "file" else { return a }
        c.scheme = nil; if let h = c.host?.lowercased() { c.host = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        let s = c.string ?? a
        return s.hasSuffix("/") ? String(s.dropLast()) : s
    }
    static func short(_ address: String) -> String {
        guard let u = URL(string: address) else { return Past.clip(address, 60) }
        if u.isFileURL { return u.pathComponents.suffix(2).joined(separator: "/") }
        let h = u.host() ?? "", p = u.path()
        return Past.clip((h.hasPrefix("www.") ? String(h.dropFirst(4)) : h) + (p == "/" ? "" : p), 60)
    }
    /// Browsers say so in the title of a window that is meant to leave no trace.
    static func isPrivate(_ window: String) -> Bool { ["(Incognito)", "(Guest)", "InPrivate", "Private Browsing"].contains { window.contains($0) } }
}
