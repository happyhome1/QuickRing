import Foundation
import QuickRingCore

private func vaultCall(_ row: Object) -> Object {
    ["space": space, "id": row["id"]!, "version": row["version"]!]
}
private func currentTasks() throws -> [Object] {
    try exec("tasks", ["day": "2026-12-25"])["items"] as! [Object]
}
private func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }
private func writeTest(_ value: String, to url: URL) throws {
    try Data(value.utf8).write(to: url, options: .atomic)
}
private func invalidWire(_ payload: Object, _ label: String) throws {
    try throwsCode("DENIED", label) { _ = try LocalProtocol.decode(LocalProtocol.encode(payload)) }
}
func checkIntegration() throws {
    let sandbox = temp.appendingPathComponent("new-user")
    app = try engine(sandbox)
    try select("personal")
    let privateDraft = "{\"title\":\"本机草稿\"}"
    _ = try exec("draft.set", ["key": "task", "value": privateDraft])
    _ = try save("capture", ["body": "本机原件"])
    try throwsCode("SPACE", "fake vault without grant") { try select("vault") }
    let notes = temp.appendingPathComponent("资料 100% & ", isDirectory: true)
    let dir = notes.appendingPathComponent("QuickRing", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try throwsCode("VAULT", "entire vault refused") { _ = try VaultRoot(notes) }
    let foreign = notes.appendingPathComponent("outside.md")
    try writeTest("不变", to: foreign)
    let root = try VaultRoot(dir)
    let plan = try root.overview()
    try expect((plan["missing"] as? [String])?.count == 4, "non-mutating preflight")
    try expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty, "nothing before authorization")
    _ = try app.attachVault(root, createFolders: true)
    space = "vault"
    let scope = try VaultRoot(dir)
    let entries = try fm.contentsOfDirectory(atPath: dir.path)
    try expect(Set(entries) == Set(["待办", "快速收录", "收藏", "调度提示词"]), "only four child folders")
    try expect(try items("captures").isEmpty, "no implicit transfer")
    let promptFiles = dir.appendingPathComponent("调度提示词")
    try expect(try fm.contentsOfDirectory(atPath: promptFiles.path).isEmpty, "no starter files in a vault")
    try expect(try items("skills").count == 12, "built-ins available without writing")
    let prompt = try items("skills")[0]
    try expect(try !app.clipboard(vaultCall(prompt)).isEmpty, "copy immutable built-in")
    let override = promptFiles.appendingPathComponent((prompt["title"] as! String) + ".md")
    try writeTest("---\nqr_order: 0\n---\n自定义技能", to: override)
    let custom = try items("skills").first { $0["id"] as? String == prompt["id"] as? String }!
    try expect(try app.clipboard(vaultCall(custom)) == "自定义技能", "same name vault prompt overrides bundle")
    try expect(try items("skills").count == 12, "no doubled prompts")
    let t = try save("task", ["day": "2026-12-25", "quick": "23:30-01:00 跨年剪片"])
    let file = try app.obsidianNote(vaultCall(t))
    try expect(file.deletingLastPathComponent().path == dir.appendingPathComponent("待办").path, "note path scoped")
    let initial = try text(file)
    let changed =
        "\u{FEFF}"
        + initial.replacingOccurrences(of: "qr_title: \"跨年剪片\"", with: "qr_title: 片尾校对 # 原题")
        .replacingOccurrences(of: "qr_done: false", with: "qr_done: false # 勾选")
        .replacingOccurrences(
            of: "qr_schema: 1", with: "qr_schema: 1\n# 备注\n作者: '甲'\n自定义:\n  选项: [a, b]\n链接: \"[[原笔记]]\""
        )
        .replacingOccurrences(of: "qr_calendar_targets: []", with: "qr_calendar_targets: [feishu, apple]")
        .replacingOccurrences(of: "\n", with: "\r\n") + "正文与 [[引用]] \r\n\r\n"
    try writeTest(changed, to: file)
    try throwsCode("CONFLICT", "external revision blocks save") { _ = try save("task", ["value": true], t, "done") }
    try expect(try text(file) == changed, "conflict leaves bytes untouched")
    try app.refreshVault()
    let refreshed = try currentTasks()[0]
    try expect(refreshed["title"] as? String == "片尾校对", "plain YAML and comment")
    let complete = try save("task", ["value": true], refreshed, "done")
    let saved = try text(file)
    try expect(saved.hasPrefix("\u{FEFF}---\r\n"), "BOM and CRLF")
    try expect(
        saved.contains("qr_done: true # 勾选") && saved.contains("qr_completed: 2026-12-25"), "patch one field")
    try expect(saved.contains("作者: '甲'\r\n自定义:\r\n  选项: [a, b]"), "nested foreign properties untouched")
    try expect(
        saved.contains("qr_calendar_targets: [feishu, apple]") && saved.contains("qr_title: 片尾校对 # 原题"),
        "ignored external targets and title untouched")
    try expect(saved.hasSuffix("正文与 [[引用]] \r\n\r\n"), "body byte preservation")
    let versions = try app.folder(["space": space, "versions": true])
    let copy = try fm.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil).first!
    try expect(
        !versions.path.hasPrefix(notes.path) && (try text(copy)) == changed, "previous revision held privately")
    let moved = file.deletingLastPathComponent().appendingPathComponent("备注 改名 & 试验.md")
    try fm.moveItem(at: file, to: moved)
    try app.refreshVault()
    try expect(try app.obsidianNote(vaultCall(complete)).path == moved.path, "stable ID survives rename")
    let duplicate = moved.deletingLastPathComponent().appendingPathComponent("重复.md")
    try fm.copyItem(at: moved, to: duplicate)
    try app.refreshVault()
    try expect(
        try currentTasks().isEmpty && app.info()["skipped"] as? Int == 2, "both duplicate records quarantined")
    try throwsCode("MISSING", "no edit of duplicate id") {
        _ = try save("task", ["value": false], complete, "done")
    }
    try fm.removeItem(at: duplicate)
    try app.refreshVault()
    _ = try exec("trash", complete)
    try expect(!fm.fileExists(atPath: moved.path) && (try items("trash").count) == 1, "private trash")
    _ = try exec("restore", complete)
    try expect(try text(moved) == saved, "restore byte-for-byte")
    let capture = try save("capture", ["body": "收录\n[[片尾]]  ", "tags": ["分镜"]])
    let note = try app.obsidianNote(vaultCall(capture))
    let props = try text(note).replacingOccurrences(
        of: "tags: [\"QuickRing/分镜\"]", with: "tags:\n  - 项目 # 保留\n  - QuickRing/分镜\naliases:\n  - 文案\n  - 收尾")
    try writeTest(props, to: note)
    try app.refreshVault()
    let other = try items("captures")[0]
    try expect(other["tags"] as? [String] == ["分镜"], "read managed tags only")
    _ = try save("capture", ["body": "收录\n[[片尾]]  ", "tags": ["成片"]], other)
    let final = try text(note)
    try expect(
        final.contains("项目") && final.contains("# 保留") && final.contains("QuickRing/成片")
            && !final.contains("QuickRing/分镜"), "edit namespaced tags")
    try expect(
        final.contains("aliases:\n  - 文案\n  - 收尾") && final.hasSuffix("收录\n[[片尾]]  "), "list and body preservation")
    let fav = try save(
        "favorite", ["title": "资料", "source": "https://example.com/plan", "format": "网页", "body": "私人备注"])
    let favPath = try app.obsidianNote(vaultCall(fav))
    let bad = try text(favPath).replacingOccurrences(
        of: "qr_pinned: false", with: "qr_pinned: false\nqr_pinned: true")
    try writeTest(bad, to: favPath)
    let link = dir.appendingPathComponent("收藏/链接.md")
    try fm.createSymbolicLink(at: link, withDestinationURL: foreign)
    try app.refreshVault()
    try expect(try items("favorites").isEmpty && app.info()["skipped"] as? Int == 2, "unsafe records skipped")
    try expect(try text(foreign) == "不变" && text(favPath) == bad, "invalid notes preserved")
    _ = try exec("draft.set", ["key": "capture", "value": "{\"body\":\"临时内容\"}"])
    app = try engine(sandbox)
    try expect(app.info()["space"] as? String == "", "fail closed without restored grant")
    try app.restoreVault(scope)
    try expect((try exec("boot")["drafts"] as? [String: String])?["capture"] != nil, "vault draft restored")
    try checkCalendars(sandbox, scope, moved)
    let movedDir = dir.appendingPathComponent("待办")
    let old = dir.appendingPathComponent("旧待办")
    try fm.moveItem(at: movedDir, to: old)
    try fm.createDirectory(at: movedDir, withIntermediateDirectories: false)
    try throwsCode("VAULT_MISSING", "subdirectory replaced") { try app.refreshVault() }
    try fm.removeItem(at: movedDir)
    try fm.createSymbolicLink(at: movedDir, withDestinationURL: notes)
    try throwsCode("VAULT", "linked directory") { _ = try VaultRoot(dir) }
    try fm.removeItem(at: movedDir)
    try fm.moveItem(at: old, to: movedDir)
    let parked = notes.appendingPathComponent("Old")
    try fm.moveItem(at: dir, to: parked)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    try throwsCode("VAULT_MISSING", "vault root replaced") { try app.refreshVault() }
    try expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty, "did not reinitialize missing tree")
    _ = try app.detachVault()
    space = "personal"
    try expect(
        (try exec("boot")["drafts"] as? [String: String])?["task"] == privateDraft,
        "disconnect restores private drafts")
    try expect(try items("captures").count == 1, "old space unaffected")
    try expect(
        fm.fileExists(atPath: parked.appendingPathComponent("待办/备注 改名 & 试验.md").path),
        "disconnect retains vault files")
    try throwsCode("SPACE", "cannot select detached vault") { try select("vault") }
}

private func checkCalendars(_ sandbox: URL, _ scope: VaultRoot, _ note: URL) throws {
    let fei = CalendarTarget(.feishu, account: "demo-user", id: "A1", label: "私人安排", accountLabel: "测试账号")
    let apple = CalendarTarget(.apple, account: "iCloud-demo", id: "C2", label: "个人", accountLabel: "iCloud")
    let second = CalendarTarget(.feishu, account: "another-user", id: "A1", label: "私人安排", accountLabel: "测试账号")
    func request(_ row: Object, _ target: CalendarTarget, _ action: CalendarAction) -> Object {
        var args = vaultCall(row)
        args["service"] = target.service.rawValue
        args["key"] = target.key
        args["action"] = action.rawValue
        return args
    }
    func current(_ row: Object, _ target: CalendarTarget) throws -> Object {
        let info = try app.calendarInfo(vaultCall(row))
        return (info["targets"] as! [Object]).first { $0["service"] as? String == target.service.rawValue }!
    }
    let row = try currentTasks()[0]
    try expect(try current(row, fei)["connected"] as? Bool == false, "frontmatter cannot authorize uploads")
    try expect(fei.key != second.key, "account scoped keys")
    try throwsCode("ACCOUNT_CHANGED", "unconnected calendar") {
        _ = try app.proposeCalendar(request(row, fei, .create))
    }
    try app.selectCalendar(fei)
    try app.selectCalendar(apple)
    try expect(try current(row, fei)["action"] as? String == "create", "local choice does not send")
    try expect(try app.selectedCalendar(.google) == nil, "no implicit Google")
    try invalidWire(
        ["v": 1, "op": "calendar.perform", "id": "x", "accessToken": "x"], "no arbitrary calendar credentials")
    try invalidWire(["v": 1, "op": "calendar.perform", "service": "apple", "attendees": []], "no arbitrary guests")
    try invalidWire(["v": 1, "op": "vault.pick", "path": "/"], "no arbitrary folder via bridge")
    try invalidWire(["v": 1, "op": "calendar.select", "key": 12], "strict types on calendar picker")
    try throwsCode("DENIED", "engine cannot invoke adapter") {
        _ = try exec("calendar.perform", request(row, fei, .create))
    }
    let basic = try save("task", ["day": "2026-12-25", "quick": "普通待办"])
    try throwsCode("LOCAL_ONLY", "undated task cannot be sent") {
        _ = try app.proposeCalendar(request(basic, fei, .create))
    }
    let capture = try items("captures").first!
    try throwsCode("MISSING", "capture cannot be sent") {
        _ = try app.proposeCalendar(request(capture, apple, .create))
    }
    let preview = try app.proposeCalendar(request(row, fei, .create))
    try expect(preview.job.event.title == "✓ 片尾校对", "done title shown in exact consent")
    try expect(
        preview.confirmation.contains(fei.name) && preview.confirmation.contains("America/New_York"),
        "target and zone in native prompt")
    let wire = String(decoding: try JSONEncoder().encode(preview.job), as: UTF8.self)
    try expect(
        !wire.contains("正文") && !wire.contains("引用") && !wire.contains("作者") && !wire.contains(note.path),
        "minimal wire model")
    let payload = preview.job.event.feishuFields(creating: true)
    try expect(
        payload["need_notification"] as? Bool == false && payload["attendees"] == nil
            && payload["description"] == nil
            && (payload["vchat"] as? Object)?["vc_type"] as? String == "no_meeting", "no guests, notes, conference")
    try expect(preview.job.event.matchesFeishu(payload), "Feishu time round-trip")
    let daylight = try CalendarEvent(title: "整天", day: "2027-03-14", endDay: "2027-03-14")
    try expect(
        (daylight.feishuFields(creating: true)["end_time"] as? Object)?["date"] as? String == "2027-03-14",
        "Feishu single inclusive day")
    try expect(daylight.nextDay == "2027-03-15", "EventKit all-day boundary across DST")
    let (springA, springB, allZone) = try daylight.eventKitRange(local: zone)
    try expect(
        allZone == nil && springB.timeIntervalSince(springA) == 23 * 3600, "EventKit preserves 23-hour all day")
    let november = try CalendarEvent(title: "回拨", day: "2027-11-07", endDay: "2027-11-07")
    let (fallA, fallB, _) = try november.eventKitRange(local: zone)
    try expect(fallB.timeIntervalSince(fallA) == 25 * 3600, "EventKit preserves 25-hour all day")
    let (timeA, timeB, realZone) = try preview.job.event.eventKitRange(
        local: TimeZone(identifier: "Asia/Shanghai")!)
    try expect(
        timeB.timeIntervalSince(timeA) == 90 * 60 && realZone?.identifier == "America/New_York",
        "EventKit original zone and elapsed time")
    let holidays = try CalendarEvent(title: "跨年", day: "2026-12-31", endDay: "2027-01-02")
    let google = holidays.googleFields(marker: preview.job.marker, creating: true)
    try expect(
        holidays.nextDay == "2027-01-03" && holidays.matchesGoogle(google),
        "future Google calendar field mapping, no login")
    try expect(
        (holidays.feishuFields(creating: true)["end_time"] as! Object)["date"] as? String == "2027-01-02",
        "Feishu inclusive multiday")
    try expect(
        preview.job.appleMarker.hasPrefix("quickring-event://local/") && !preview.job.appleMarker.contains("片尾"),
        "opaque event URL")
    try app.selectCalendar(second)
    try throwsCode("ACCOUNT_CHANGED", "account changed during sheet") { try app.beginCalendar(preview) }
    try app.selectCalendar(fei)
    let original = try text(note)
    try writeTest(original + "另一个版本", to: note)
    try throwsCode("CONFLICT", "disk changed during sheet") { try app.beginCalendar(preview) }
    try expect(try text(note) == original + "另一个版本", "did not restore stale disk")
    try writeTest(original, to: note)
    let competing = try app.proposeCalendar(request(row, fei, .create))
    try app.beginCalendar(competing)
    try throwsCode("UNCERTAIN", "cannot double create") { try app.beginCalendar(preview) }
    try app.failCalendar(competing, definitelyNotWritten: true)
    try expect(try current(row, fei)["action"] as? String == "create", "pre-send failure can be retried")
    let sent = try app.proposeCalendar(request(row, fei, .create))
    try app.beginCalendar(sent)
    try app.failCalendar(sent, definitelyNotWritten: false)
    app = try engine(sandbox)
    try app.restoreVault(scope)
    try expect(try current(row, fei)["action"] as? String == "check", "crash / timeout leaves only read-only check")
    try throwsCode("UNCERTAIN", "no automatic retry after reboot") {
        _ = try app.proposeCalendar(request(row, fei, .create))
    }
    let reconcile = try app.proposeCalendar(request(row, fei, .check))
    try expect(
        reconcile.job.marker == sent.job.marker && reconcile.job.pending == .create,
        "reconciliation uses original key")
    try app.beginCalendar(reconcile)
    let receipt = RemoteReceipt(id: "event", revision: "r1")
    try app.finishCalendar(reconcile, receipt: receipt)
    try expect(try current(row, fei)["action"] as? String == "same", "receipt prevents duplicate")
    try expect(try current(row, apple)["action"] as? String == "create", "different selected providers independent")
    try throwsCode("UNCHANGED", "resend without edits") { _ = try app.proposeCalendar(request(row, fei, .update)) }
    try expect(try text(note) == original, "calendar receipt never modifies vault file")
    try app.unlinkCalendar(.feishu)
    try expect(try current(row, fei)["connected"] as? Bool == false, "disconnect")
    try app.selectCalendar(second)
    try expect(
        try current(row, second)["action"] as? String == "create", "different account cannot update prior account")
    try app.selectCalendar(fei)
    try expect(try current(row, fei)["action"] as? String == "same", "mapping survives disconnect")
    let changed = try save("task", ["value": false], row, "done")
    try expect(
        try current(changed, fei)["action"] as? String == "update", "local uncheck requires new manual action")
    try expect(
        try currentTasks().first(where: { $0["id"] as? String == row["id"] as? String })?["calendarState"]
            as? String == "日程有差异", "changed indicator")
    let update = try app.proposeCalendar(request(changed, fei, .update))
    try expect(
        update.job.event.title == "片尾校对" && update.job.receipt == receipt,
        "update original; no prefix in stored title")
    try app.beginCalendar(update)
    try app.finishCalendar(update, receipt: RemoteReceipt(id: "event", revision: "r2"))
    let simple = try save("task", ["title": "片尾校对", "plan": ["mode": "task", "day": "2026-12-25"]], changed)
    try expect(try current(simple, fei)["action"] as? String == "local", "downgrade does not erase remote")
    let remove = try app.proposeCalendar(request(simple, fei, .remove))
    try expect(
        remove.job.event == update.job.event && remove.job.receipt?.revision == "r2", "revoke uses last sent values"
    )
    try app.beginCalendar(remove)
    try app.finishCalendar(remove, receipt: nil)
    try expect(
        try current(simple, fei)["bound"] as? Bool == false && fm.fileExists(atPath: note.path),
        "manual revoke leaves note intact")
    try select("example")
    let demo = try currentTasks()[0]
    try throwsCode("EXAMPLE", "never send examples") { _ = try app.proposeCalendar(request(demo, apple, .create)) }
    try select("vault")
}
