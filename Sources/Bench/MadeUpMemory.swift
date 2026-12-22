import FreehandCore
import Foundation

/// What a made-up user had open before the simulated morning of 17 December 2026. Nothing here is real.
func madeUpMemory() -> Memory {
    let m = Memory(url: nil)
    func day(_ s: String) -> Date { let p = s.split(separator: " "), t = p[1].split(separator: ":"); return Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: Int(p[0]), hour: Int(t[0]), minute: Int(t[1])))! }
    func page(_ at: String, _ title: String, _ address: String, _ said: String? = nil) { m.saw(Place(app: "Safari", window: title, bundleID: "com.apple.Safari", address: "https://" + address), said: said, now: day(at)) }
    page("16 17:05", "Flat in Millbrook, 2 bedrooms", "homes.example/listing/5521")
    page("16 18:30", "Q1 budget planning", "docs.example/d/83kd92")
    page("16 20:10", "Loom & Thread – new arrivals", "loomthread.example/new")
    page("17 08:40", "LS | Projects", "lantern.example/projects", "open safari and go to the lantern studio")
    page("17 08:55", "Q4 budget review", "docs.example/d/10xk47")
    m.saw(Place(app: "Mail", window: "Inbox", bundleID: "com.apple.mail"), now: day("17 09:02"))
    page("17 09:10", "Kaveh Samadi – physiotherapist", "kaveh.example/booking")
    m.saw(Place(app: "Notes", window: "Shopping", bundleID: "com.apple.Notes"), now: day("17 09:15"))
    page("17 09:20", "Orders", "orders.example")
    return m
}
