import Foundation
import QuickRingCore

let fm = FileManager.default
let temp = fm.temporaryDirectory.appendingPathComponent("QuickRing-Test-" + UUID().uuidString, isDirectory: true)
let skills = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Assets/Skills")
let clock = ISO8601DateFormatter().date(from: "2026-12-25T22:15:00Z")!
let zone = TimeZone(identifier: "America/New_York")!
var space = ""
var checks = 0
func engine(_ folder: URL? = nil) throws -> LocalEngine {
    try LocalEngine(base: folder ?? temp, skills: skills, now: clock, zone: zone)
}
let cli = CommandLine.arguments.contains("--rpc")
var app = try engine()
defer { try? fm.removeItem(at: temp) }

func exec(_ operation: String, _ fields: Object = [:]) throws -> Object {
    var args = fields
    args["v"] = 1
    args["op"] = operation
    if args["space"] == nil { args["space"] = space }
    return try app.execute(args)
}
func expect(_ check: @autoclosure () throws -> Bool, _ name: String) throws {
    guard try check() else { throw RingError("FAIL", "FAIL \(name)") }
    checks += 1
}
func throwsCode(_ expected: String, _ name: String, _ body: () throws -> Void) throws {
    do {
        try body()
        throw RingError("FAIL", "Allowed \(name)")
    } catch let error as RingError where error.code == expected { checks += 1 }
}
func select(_ name: String) throws {
    _ = try exec("space.choose", ["name": name])
    space = name
}
func save(_ kind: String, _ data: Object, _ previous: Object? = nil, _ action: String = "edit", key: String? = nil)
    throws -> Object
{
    var message = data
    message["kind"] = kind
    message["action"] = previous == nil ? "create" : action
    message["requestId"] = key ?? UUID().uuidString
    message["id"] = previous?["id"]
    message["version"] = previous?["version"]
    return try exec("save", message)["item"] as! Object
}
func items(_ scope: String, _ more: Object = [:]) throws -> [Object] {
    var args = more
    args["scope"] = scope
    args["limit"] = args["limit"] ?? 100
    return try exec("list", args)["items"] as! [Object]
}
func preview(_ text: String, day: String = "2026-12-25", offset: String = "") throws -> Object {
    try exec("task.preview", ["day": day, "quick": text, "startOffset": offset])
}
func runChecks() throws {
    try expect(app.info()["space"] as? String == "", "fresh install")
    try select("example")
    try expect(try items("skills").count == 12, "prompt count")
    try expect(try items("captures").count == 3, "sample notes")
    try expect(try items("favorites", ["query": "达芬奇 #剪辑 #视频创作"]).count == 1, "CJK alias + tags")
    try expect(try items("favorites", ["query": "达芬奇 #剪辑 #工具"]).count == 0, "tag intersection")
    for s in try items("skills") {
        var arg = s
        arg["space"] = space
        let file = skills.appendingPathComponent((s["title"] as! String) + ".md")
        let body = String(decoding: try Data(contentsOf: file), as: UTF8.self).components(separatedBy: "---\n")
            .last!
        try expect(try app.clipboard(arg) == body, "prompt bytes")
    }
    try select("personal")
    try expect(try items("captures").isEmpty && items("favorites").isEmpty, "isolated")
    try throwsCode("SPACE", "stale workspace") { _ = try exec("list", ["space": "example", "scope": "skills"]) }
    try throwsCode("DENIED", "network") { _ = try exec("sync.retry") }
    try throwsCode("DENIED", "calendar target") { _ = try save("task", ["targets": ["apple"]]) }
    try throwsCode("DENIED", "traversal") { _ = try exec("files.read", ["path": "../file"]) }
    try expect(try preview("15:30 到店拍摄")["title"] as? String == "到店拍摄", "plain 到")
    try expect(try preview("12:00 至少剪一段")["minutes"] as? Int == 30, "plain 至")
    try expect(try preview("23：30－01：00 剪片")["minutes"] as? Int == 90, "fullwidth range")
    try expect(try preview("23:30 至 00:00 备份")["lastDay"] as? String == "2026-12-25", "exclusive end")
    try expect(try preview("23:30 - 次日 23:30 会议")["minutes"] as? Int == 1440, "explicit next day")
    try expect(
        try preview("23:30-01:00 剪片", day: "2026-12-31")["lastDay"] as? String == "2027-01-01", "year boundary")
    try throwsCode("RANGE", "same clock") { _ = try preview("10:00-10:00 事") }
    try throwsCode("TIME", "invalid minute") { _ = try preview("13:65 拍照") }
    try throwsCode("DATE", "invalid day") { _ = try preview("备份", day: "2026-02-29") }
    try throwsCode("GAP", "gap") { _ = try preview("02:30 剪片", day: "2027-03-14") }
    try expect(
        try preview("01:45 剪片", day: "2027-03-14")["period"] as? String == "01:45 – 03:15", "elapsed across spring")
    try throwsCode("AMBIGUOUS", "fall repeated clock") { _ = try preview("01:30 开会", day: "2027-11-07") }
    let fall = try preview("01:30 开会", day: "2027-11-07", offset: "-04:00")
    try expect((fall["plan"] as! Object)["endOffset"] as? String == "-05:00", "ambiguous elapsed")
    let all = try exec("task.preview", ["plan": ["day": "2026-12-31", "mode": "all_day", "endDay": "2027-01-02"]])
    try expect(all["minutes"] as? Int == 4320, "inclusive all day")
    let req = UUID().uuidString
    let fields: Object = ["body": "先听到声音。\n<img onerror=bad>\n正文  ", "tags": ["剪辑", "声音", "QuickRing/剪辑"]]
    let note = try save("capture", fields, key: req)
    let id = note["id"] as! String
    _ = try save("capture", fields, key: req)
    try expect(try items("captures").count == 1, "duplicate request")
    try expect((note["tags"] as! [String]).count == 2, "tag namespaces")
    let from: Object = ["day": "2026-12-25", "quick": "23:30-01:00 剪片", "sourceID": id]
    let task = try save("task", from)
    let duplicate = try save("task", from)
    try expect(task["id"] as? String == duplicate["id"] as? String, "single open task by source")
    try expect((try exec("tasks", ["day": "2026-12-26"])["items"] as! [Object]).count == 1, "overnight second day")
    let flagged = try save("task", ["value": true], task, "urgent")
    try throwsCode("CONFLICT", "stale patch") { _ = try save("task", ["value": true], task, "done") }
    let tomorrow = try save("task", ["to": "2026-12-26"], flagged, "move")
    try expect((tomorrow["plan"] as! Object)["endDay"] as? String == "2026-12-27", "move whole interval")
    let done = try save("task", ["value": true], tomorrow, "done")
    try expect(done["completed"] as? String == "2026-12-25", "completion clock")
    _ = try exec("draft.set", ["key": "quick", "value": "{\"day\":\"2026-12-26\"}"])
    app = try engine()
    let saved = try exec("boot")
    try expect((saved["drafts"] as! [String: String])["quick"] != nil, "cold draft recovery")
    try expect(try exec("detail", note)["body"] as? String == fields["body"] as? String, "note exact recovery")
    try expect(try exec("detail", task)["done"] as? Bool == true, "task completion recovery")
    try expect(try items("captures").first?["linkedID"] == nil, "completed relation")
    let undone = try save("task", ["value": false], done, "done")
    try expect(undone["completed"] as? String == "", "undo")
    try expect(try items("captures").first?["linkedID"] as? String == task["id"] as? String, "reverse relation")
    _ = try exec("trash", undone)
    try expect(try items("trash").count == 1, "trash")
    _ = try exec("restore", undone)
    try expect(try items("trash").isEmpty, "restore")
    let web = try save(
        "favorite", ["title": "故事分镜", "source": "https://EXAMPLE.com:443", "tags": ["配色"], "aliases": ["J-cut"]])
    try throwsCode("DUPLICATE", "canonical URL") {
        _ = try save("favorite", ["title": "旧", "source": "https://example.com/"])
    }
    try throwsCode("URL", "custom scheme") {
        _ = try save("favorite", ["title": "X", "source": "javascript:void(0)"])
    }
    try throwsCode("FILE", "unselected doc") {
        _ = try save("favorite", ["title": "X", "format": "文档", "source": "/tmp/private"])
    }
    try expect(try items("favorites", ["query": "分镜 #QuickRing/配色"]).count == 1, "two characters")
    try expect(try items("favorites", ["query": "镜 j-CUT"]).count == 1, "single char + alias")
    try expect(try items("favorites", ["query": "%' OR 1=1 --"]).isEmpty, "bound parameters")
    for i in 0..<21 {
        let row = try save("favorite", ["title": "参考 \(i)", "source": "https://example.com/\(i)"])
        _ = try exec("detail", ["id": row["id"]!, "visit": true])
    }
    _ = try exec("detail", ["id": web["id"]!, "visit": true])
    try expect(try items("history").count == 20, "history limit")
    try expect(try items("history").first?["id"] as? String == web["id"] as? String, "history order")
    _ = try exec("history.clear", web)
    try expect(try items("history").count == 19, "remove history")
    _ = try exec("history.clear")
    try expect(try items("history").isEmpty && items("favorites").count == 22, "clear does not remove originals")
    let folder = try app.folder(["space": space, "skills": true])
    let code = "# 标题\r\n\r\n```\r\na = 3  \r\n```\r\n"
    let file = folder.appendingPathComponent("正文.md")
    try Data(("\u{FEFF}---\r\nqr_order: 0\r\n---\r\n" + code).utf8).write(to: file)
    let skill = try items("skills").first!
    let copyArgs = skill.merging(["space": space]) { _, v in v }
    try expect(try app.clipboard(copyArgs) == code, "BOM and CRLF")
    try Data("编辑后".utf8).write(to: file)
    try throwsCode("CONFLICT", "stale clipboard") { _ = try app.clipboard(copyArgs) }
    let outside = temp.appendingPathComponent("sentinel.md")
    try Data("外部".utf8).write(to: outside)
    try fm.createSymbolicLink(at: folder.appendingPathComponent("越界.md"), withDestinationURL: outside)
    try Data("---\nbroken\n---\n正文".utf8).write(to: folder.appendingPathComponent("异常.md"))
    try expect(try items("skills").count == 13, "links and malformed excluded")
    try expect(try String(contentsOf: outside, encoding: .utf8) == "外部", "sentinel unchanged")
    let root = try app.folder(["space": space])
    let tasks = try fm.contentsOfDirectory(at: root.appendingPathComponent("待办"), includingPropertiesForKeys: nil)
    let bytes = try Data(contentsOf: tasks.first!)
    let text = String(decoding: bytes, as: UTF8.self)
    try expect(text.contains("qr_calendar_targets: []") && !text.contains("google"), "no sync targets")
    let modified = bytes + Data("别的编辑".utf8)
    try modified.write(to: tasks.first!)
    try throwsCode("CONFLICT", "external write") { _ = try save("task", ["value": true], undone, "done") }
    try expect(try Data(contentsOf: tasks.first!) == modified, "preserve newer file")
    try checkEdges()
    try checkIntegration()
    try checkLark()
    print("Passed \(checks) local checks.")
}
do {
    if CommandLine.arguments.contains("--bench") {
        try runBenchmark()
    } else if cli {
        while let line = readLine() {
            do {
                if line == "RESTART" {
                    app = try engine()
                    try SimulatedHost.restore()
                    print(LocalProtocol.reply([:], info: app.info()))
                    fflush(stdout)
                    continue
                }
                if line == "APPROVE_TEST" {
                    SimulatedHost.approveNext()
                    print(LocalProtocol.reply([:], info: app.info()))
                    fflush(stdout)
                    continue
                }
                if line == "TEST_DIRECTORY" {
                    let result = try SimulatedHost.request(["op": "tests.directory"]) ?? [:]
                    print(LocalProtocol.reply(result, info: app.info()))
                    fflush(stdout)
                    continue
                }
                let object = try LocalProtocol.decode(line)
                let value: Object
                switch object["op"] as? String {
                case "copy": value = ["testText": try app.clipboard(object)]
                case "close", "ready", "quit": value = [:]
                default: value = try SimulatedHost.request(object) ?? app.execute(object)
                }
                print(LocalProtocol.reply(value, info: app.info()))
            } catch { print(LocalProtocol.failure(error)) }
            fflush(stdout)
        }
    } else {
        try runChecks()
    }
} catch {
    fputs("Local check failed: \(error)\n", stderr)
    try? fm.removeItem(at: temp)
    exit(1)
}
