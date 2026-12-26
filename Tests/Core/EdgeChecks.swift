import Foundation
import QuickRingCore

func checkEdges() throws {
    // Simulate different clocks by mounting the same private test workspace with new clock inputs.
    let dir = temp.appendingPathComponent("clock")
    let spaceName = "personal"
    func openAt(_ iso: String, _ whereInWorld: String = "America/New_York") throws -> LocalEngine {
        try LocalEngine(
            base: dir, skills: skills, now: ISO8601DateFormatter().date(from: iso)!,
            zone: TimeZone(identifier: whereInWorld)!)
    }
    var instance = try openAt("2026-12-26T04:45:00Z")
    func send(_ op: String, _ args: Object = [:]) throws -> Object {
        let body = args.merging(["op": op, "v": 1, "space": spaceName]) { a, _ in a }
        let decoded = try LocalProtocol.decode(LocalProtocol.encode(body))
        return try instance.execute(decoded)
    }
    func defaultPlan(_ day: String) throws -> Object { try send("task.default", ["day": day])["plan"] as! Object }
    func task(_ text: String, _ source: String = "") throws -> Object {
        try send(
            "save",
            [
                "action": "create", "requestId": UUID().uuidString, "kind": "task", "day": "2026-12-25",
                "quick": text, "sourceID": source,
            ])["item"] as! Object
    }
    func done(_ old: Object, _ value: Bool) throws -> Object {
        try send(
            "save",
            [
                "action": "done", "requestId": UUID().uuidString, "kind": "task", "id": old["id"]!,
                "version": old["version"]!, "value": value,
            ])["item"] as! Object
    }
    func pending(_ e: LocalEngine) -> Int { (e.info()["badge"] as! Object)["pending"] as! Int }

    try throwsCode("DENIED", "wrong API version") { _ = try LocalProtocol.decode(#"{"op":"boot","v":true}"#) }
    try throwsCode("DENIED", "unknown operation") { _ = try send("sync.start") }
    try throwsCode("DENIED", "extra top-level destination") {
        _ = try send("save", ["kind": "task", "action": "create", "quick": "task", "targets": ["apple"]])
    }
    try throwsCode("DENIED", "nested calendar field") {
        _ = try send(
            "task.preview",
            ["plan": ["mode": "task", "day": "2026-12-25", "qr_calendar_targets": ["google"]] as Object])
    }
    try throwsCode("DENIED", "missing toggle") { _ = try send("save", ["action": "done", "kind": "task"]) }
    try throwsCode("DENIED", "number not bool") {
        _ = try send("save", ["action": "urgent", "kind": "task", "value": 1])
    }
    try throwsCode("DENIED", "overlarge IPC") {
        _ = try LocalProtocol.decode(String(repeating: " ", count: 1_048_577))
    }
    try throwsCode("DENIED", "no direct callback path") { _ = try send("open", ["path": "/tmp/note"]) }
    try throwsCode("DENIED", "empty history item cannot clear all") { _ = try send("history.clear", ["id": ""]) }
    _ = try send("space.choose", ["name": spaceName])
    try expect(pending(instance) == 0, "fresh pending zero")
    let next = try defaultPlan("2026-12-25")
    try expect(next["day"] as? String == "2026-12-26" && next["start"] as? String == "00:00", "late default")
    try expect(try defaultPlan("2026-12-27")["start"] as? String == "09:00", "future default")
    try expect(try !instance.markMorning(), "no reminder by default")
    _ = try send("prefs.set", ["key": "morning", "value": true])
    _ = try send("prefs.set", ["key": "recap", "value": true])
    let capture =
        try send("save", ["kind": "capture", "action": "create", "requestId": UUID().uuidString, "body": "关联收录"])[
            "item"] as! Object
    let linked = try task("23:30-00:00 测试", capture["id"] as! String)
    try expect(try instance.markMorning(), "morning enabled")
    try expect(try !instance.markMorning(), "morning once")
    try expect(try instance.recapDue(), "recap after time")
    try expect(try !instance.recapDue(), "recap once")
    let completed = try done(linked, true)
    try expect(pending(instance) == 0, "badge after done")
    let second = try task("另一条", capture["id"] as! String)
    try throwsCode("LINKED", "one unfinished after undo") { _ = try done(completed, false) }
    _ = try done(second, true)
    let restored = try done(completed, false)
    try expect(pending(instance) == 1, "badge after undo")
    _ = try send("draft.set", ["key": "taskEdit", "value": #"{"title":"编辑"}"#])
    _ = try send("draft.set", ["key": "task", "value": #"{"title":"新建"}"#])
    _ = try send("rescan")
    instance = try openAt("2026-12-26T05:01:00Z")
    let drafts = try send("boot")["drafts"] as! [String: String]
    try expect(drafts.count == 2 && drafts["taskEdit"] != drafts["task"], "persist distinct drafts")
    let dayTwo = try send("tasks")["items"] as! [Object]
    try expect(
        dayTwo.count == 1 && dayTwo[0]["prior"] as? Bool == true,
        "midnight excludes end minute and carries unfinished")
    try expect(try instance.markMorning(), "second day")
    try expect(try !instance.recapDue(), "recap before time")
    instance = try openAt("2026-12-26T05:01:00Z", "Asia/Shanghai")
    let movedZone = try send("tasks")["items"] as! [Object]
    try expect(
        movedZone.first?["prior"] as? Bool == false
            && (movedZone.first?["period"] as? String)?.contains("12:30") == true,
        "zone changes visible day and clock")
    let version = restored["version"] as! String
    _ = try send("trash", ["id": restored["id"]!, "version": version])
    instance = try openAt("2026-12-27T00:45:00Z")
    try expect(try !instance.recapDue(), "no reminder with no unfinished")
    _ = try send("restore", ["id": restored["id"]!, "version": version])
    try expect(pending(instance) == 1, "restored after restart")
    let root = try instance.folder(["space": spaceName])
    let files = try fm.contentsOfDirectory(at: root.appendingPathComponent("待办"), includingPropertiesForKeys: nil)
    let copy = root.appendingPathComponent("待办/duplicate.md")
    try fm.copyItem(at: files.first!, to: copy)
    let rescanned = try send("rescan")
    try expect(rescanned["skipped"] as? Int == 2, "quarantine both duplicate IDs")
    try fm.removeItem(at: copy)
    let updated = try send("rescan")
    try expect(updated["skipped"] as? Int == 0, "recover duplicate")
    let prompts = try instance.folder(["space": spaceName, "skills": true])
    let invalid = prompts.appendingPathComponent("无效.md")
    try Data("  ".utf8).write(to: invalid)
    _ = try send("list", ["scope": "skills"])
    try expect(instance.info()["skipped"] as? Int == 1, "hot prompt error")
    try fm.removeItem(at: invalid)
    _ = try send("list", ["scope": "skills"])
    try expect(instance.info()["skipped"] as? Int == 0, "hot prompt recovered")
}
