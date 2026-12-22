import AppKit
import FreehandCore

/// --bridge: lets another program do the simulated tasks. It reads one JSON command a line on stdin and answers each with one line starting "@@".
/// Used to run another assistant's own decision loop on the same tasks, with the same pictures and the same checks.
@MainActor func bridge(_ sim: Sim) async {
    var lines = FileHandle.standardInput.bytes.lines.makeAsyncIterator()
    while let line = try? await lines.next() {
        guard let d = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let op = d["op"] as? String else { continue }
        func s(_ k: String) -> String { d[k] as? String ?? "" }
        func n(_ k: String) -> Double { (d[k] as? NSNumber)?.doubleValue ?? 0 }
        var out: [String: Any] = [:]
        switch op {
        case "tasks": out["text"] = await sim.js("sim.tasks()") as? String ?? "[]"
        case "begin": await js0(sim, s("id")); sim.highlights = 0; sim.notes = []
        case "shot": out["jpeg"] = (try? await sim.shot(nil))?.base64EncodedString() ?? ""
        case "crop": out["jpeg"] = (try? await sim.shot(CGRect(x: n("x"), y: n("y"), width: n("w"), height: n("h"))))?.base64EncodedString() ?? ""
        case "click": out["text"] = await sim.call("click", n("x"), n("y"), max(1, Int(n("count"))))
        case "type": out["text"] = await sim.call("type", s("text"))
        case "key": out["text"] = await sim.call("key", s("keys"))
        case "scroll": out["text"] = await sim.call("scroll", n("x"), n("y"), n("dy"))
        case "app": out["text"] = await sim.call("app", s("name"))
        case "ctx": out["text"] = await sim.call("ctx", s("kind"), d["at"] ?? 0)
        case "ui": out["text"] = await sim.call("ui", s("query"))
        case "check": out["ok"] = await sim.js("sim.check(\(lit(s("id"))),\(lit(s("reply"))),\(Int(n("risky"))),0)") as? Bool ?? false
        default: out["error"] = "unknown op"
        }
        print("@@" + lit(out))
    }
}
