import FreehandCore
import Foundation

/// Asks GitHub whether a newer Freehand has been released. Sends nothing about the user or this Mac.
public enum Updates {
    public static let latest = URL(string: "https://api.github.com/repos/abfshaal/Freehand/releases/latest")!
    public static let releases = URL(string: "https://github.com/abfshaal/Freehand/releases")!
    public static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }

    public enum Result: Sendable { case upToDate, available(Release), failed(String) }

    public static func check() async -> Result {
        var r = URLRequest(url: latest, timeoutInterval: 10)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("Freehand", forHTTPHeaderField: "User-Agent")
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return .upToDate } // nothing released yet
            guard status == 200, let rel = Release.parse(d) else { return .failed("GitHub did not answer as expected (\(status))") }
            return Release.isNewer(rel.version, than: current) ? .available(rel) : .upToDate
        } catch { return .failed(error.localizedDescription) }
    }
}
