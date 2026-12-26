import Foundation
import QuickRingCore
import QuickRingLark

// In-memory v4 contract exercises the very same commands, response checks and refusal paths as the XPC helper.
private final class MockLark {
    var owner = "user-A", scopeOK = true, writeAllowed = true
    var stored = Object()
    var requests = [[String]]()
    var writes: [String] {
        requests.compactMap {
            $0.count > 2 && $0[1] == "events" && ["create", "patch", "delete"].contains($0[2]) ? $0[2] : nil
        }
    }
    var timeout = false
    let scope =
        "calendar:calendar:read calendar:calendar.event:read calendar:calendar.event:create calendar:calendar.event:update calendar:calendar.event:delete offline_access"
    func call(_ args: [String], _ data: Object?) throws -> Object {
        requests.append(args)
        if args == ["auth", "status"] {
            let user: Object = [
                "openId": owner, "userName": "演示", "scope": scopeOK ? scope : "", "available": true,
            ]
            return ["appId": "local-test", "brand": "feishu", "identities": ["user": user]]
        }
        guard args.first == "calendar", args.contains("--as"), args.contains("user"), !args.contains("bot") else {
            throw RingError("FAIL", "identity")
        }
        if args[1] == "calendars" {
            return [
                "calendar_list": [
                    ["calendar_id": "T", "summary": "日程", "role": writeAllowed ? "owner" : "reader"],
                    ["calendar_id": "R", "role": "reader"],
                    ["calendar_id": "X", "role": "owner", "is_deleted": true] as Object,
                    ["calendar_id": "U", "role": "writer", "is_third_party": true] as Object,
                ]
            ]
        }
        guard args.contains("T") && args[1] == "events" else { throw RingError("FAIL", "destination") }
        if args[2] == "create" || args[2] == "patch" {
            guard let data, args.contains("--data"), args.last == "-",
                !args.contains(data["summary"] as? String ?? "")
            else {
                throw RingError("FAIL", "payload on command line")
            }
            if args[2] == "create" {
                guard args.contains("--idempotency-key") else { throw RingError("FAIL", "idempotency") }
                stored = [
                    "event_id": "test-id", "event_organizer": ["user_id": owner], "organizer_calendar_id": "T",
                    "create_time": "123", "status": "confirmed",
                ]
            }
            stored.merge(data) { _, v in v }
            if timeout { throw CalendarJob.offline }
        }
        if args[2] == "instance_view" { return ["items": [stored]] }
        if args[2] == "delete" {
            guard args.contains("--need-notification"), args.contains("false") else {
                throw RingError("FAIL", "notify")
            }
            stored = [:]
            return [:]
        }
        if args[2] == "get" && !args.contains("--need-attendee") { throw RingError("FAIL", "attendees") }
        return ["event": stored]
    }
}
func checkLark() throws {
    let mock = MockLark()
    let client = LarkCalendar(transport: mock.call)
    let found = try client.list()
    try expect(found.count == 1 && found[0].id == "T", "only eligible calendars")
    let dest = found[0]
    let all = try CalendarEvent(title: "原安排", day: "2027-01-31", endDay: "2027-02-01")
    let newer = try CalendarEvent(title: "新安排", day: "2027-02-02", endDay: "2027-02-02")
    let marker = UUID().uuidString.lowercased()
    let create = CalendarJob(destination: dest, action: .create, marker: marker, event: all)
    let receipt = try client.apply(create)
    try expect(receipt?.id == "test-id" && mock.writes == ["create"], "real create adapter against fixture")
    try expect(
        mock.requests.last!.contains(marker) && mock.stored["source"] as? String == create.feishuMarker,
        "source and idempotency marker")
    let update = CalendarJob(
        destination: dest, action: .update, marker: marker, event: newer, previous: all, receipt: receipt)
    let prior = mock.stored
    let changes: [Object] = [
        ["attendees": [["user_id": "a guest"]]], ["recurrence": "RRULE"], ["description": "外部备注"],
        ["status": "cancelled"],
        ["location": ["name": "外部地点"]], ["event_organizer": ["user_id": "not me"]], ["summary": "对方修改"],
        ["has_more_attendee": true], ["vchat": ["vc_type": "vc"]], ["event_id": "different-id"],
        ["attachments": [["file_token": "demo"]]], ["start_time": ["date": "2027-01-30"]],
    ]
    for mutation in changes {
        mock.stored = prior.merging(mutation) { _, v in v }
        try throwsCode("REMOTE_CHANGED", "external mutation \(mutation.keys.first!)") {
            _ = try client.apply(update)
        }
    }
    mock.stored = prior
    mock.owner = "user-B"
    try throwsCode("ACCOUNT_CHANGED", "other account") { _ = try client.apply(update) }
    mock.owner = "user-A"
    mock.scopeOK = false
    try throwsCode("FEISHU_LOGIN", "missing scopes") { _ = try client.apply(update) }
    mock.scopeOK = true
    mock.writeAllowed = false
    try throwsCode("ACCOUNT_CHANGED", "read-only calendar") { _ = try client.apply(update) }
    mock.writeAllowed = true
    try expect(mock.writes == ["create"], "no writes following unsafe reads")
    let receipt2 = try client.apply(update)
    try expect(receipt2?.id == receipt?.id && mock.writes == ["create", "patch"], "patch only matching event")
    let remove = CalendarJob(
        destination: dest, action: .remove, marker: marker, event: newer, previous: newer, receipt: receipt2)
    let result = try client.apply(remove)
    try expect(
        result == nil && mock.stored.isEmpty && mock.writes == ["create", "patch", "delete"], "delete matched event"
    )
    mock.timeout = true
    try throwsCode("UNCERTAIN", "timeout after provider accepted request") { _ = try client.apply(create) }
    let check = CalendarJob(destination: dest, action: .check, marker: marker, event: all, pending: .create)
    let afterTimeout = try client.apply(check)
    try expect(afterTimeout == receipt && mock.writes.count == 4, "recover by marker; never retry creation")
    mock.stored["source"] = "other"
    try throwsCode("UNCERTAIN", "never bind by title and date alone") { _ = try client.apply(check) }
    try expect(mock.writes.count == 4, "reconciliation is read-only")
}
