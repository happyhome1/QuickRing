import Foundation
import QuickRingCore

/// Stand-alone in-memory EventKit interface. The test executable never links the EventKit framework.
enum FixtureAccess { case notDetermined, denied, writeOnly, fullAccess }
enum FixtureKind { case event, local, calDAV, birthday, thisEvent, canceled, confirmed }
class EKSource {
    var sourceIdentifier = UUID().uuidString
    var sourceType = FixtureKind.calDAV
    var title = "iCloud"
}
class EKCalendar {
    var calendarIdentifier = UUID().uuidString
    var type = FixtureKind.calDAV
    var source: EKSource! = EKSource()
    var isSubscribed = false
    var allowsContentModifications = true
    var title = "演示"
}
class EKEvent {
    var calendar: EKCalendar!
    var calendarItemIdentifier = UUID().uuidString
    var url: URL?
    var title: String?
    var startDate: Date?
    var endDate: Date?
    var hasRecurrenceRules = false
    var isDetached = false
    var hasAttendees = false
    var status = FixtureKind.confirmed
    var isAllDay = false
    var location: String?
    var notes: String?
    var timeZone: TimeZone?
    var alarms = ["initial"]
    var lastModifiedDate: Date?
    init(eventStore: EKEventStore) {}
}
class EKEventStore {
    static var access = FixtureAccess.notDetermined
    static var requests = 0
    static var marks = [String]()
    static var current: EKEvent?
    static var failure = false
    static let cloud = EKCalendar()
    static let local = EKCalendar()
    static let birthday = EKCalendar()
    static let reader = EKCalendar()
    static let subscribed = EKCalendar()
    static func authorizationStatus(for: FixtureKind) -> FixtureAccess { access }
    func requestFullAccessToEvents() async throws -> Bool {
        Self.requests += 1
        Self.access = .fullAccess
        return true
    }
    var defaultCalendarForNewEvents: EKCalendar? { Self.cloud }
    func calendars(for type: FixtureKind) -> [EKCalendar] {
        precondition(type == .event)
        return [Self.local, Self.reader, Self.subscribed, Self.birthday, Self.cloud]
    }
    func reset() {}
    func calendarItem(withIdentifier identifier: String) -> Any? {
        guard let item = Self.current, item.calendarItemIdentifier == identifier else { return nil }
        return item
    }
    func predicateForEvents(withStart: Date, end: Date, calendars: [EKCalendar]) -> String {
        precondition(calendars.count == 1 && end.timeIntervalSince(withStart) == 2 * 86400)
        return calendars.first!.calendarIdentifier
    }
    func events(matching id: String) -> [EKEvent] {
        guard let item = Self.current, item.calendar.calendarIdentifier == id else { return [] }
        return [item]
    }
    func save(_ event: EKEvent, span: FixtureKind, commit: Bool) throws {
        precondition(span == .thisEvent && commit && event.alarms.isEmpty)
        Self.marks.append("save")
        event.lastModifiedDate = Date(timeIntervalSince1970: Double(Self.marks.count))
        Self.current = event
        if Self.failure { throw CalendarJob.offline }
    }
    func remove(_ event: EKEvent, span: FixtureKind, commit: Bool) throws {
        precondition(span == .thisEvent && commit && event === Self.current)
        Self.marks.append("remove")
        Self.current = nil
    }
}

@main struct AppleFixture {
    @MainActor static func main() async throws {
        var checks = 0
        func test(_ expression: @autoclosure () throws -> Bool, _ name: String) throws {
            guard try expression() else { throw RingError("FAIL", name) }
            checks += 1
        }
        func reject(_ code: String, _ call: () throws -> Void) throws {
            do {
                try call()
                throw RingError("FAIL", "expected \(code)")
            } catch let e as RingError where e.code == code { checks += 1 }
        }
        EKEventStore.birthday.type = .birthday
        EKEventStore.reader.allowsContentModifications = false
        EKEventStore.subscribed.isSubscribed = true
        EKEventStore.local.source.sourceType = .local
        let client = AppleCalendars()
        do {
            _ = try await client.calendars(request: false)
            throw RingError("FAIL", "auth bypass")
        } catch let e as RingError where e.code == "APPLE_AUTH" { checks += 1 }
        try test(EKEventStore.requests == 0, "read only does not initiate permissions")
        let choices = try await client.calendars(request: true)
        try test(choices.count == 2 && EKEventStore.requests == 1, "writable only")
        let dest = client.preferred(in: choices)!
        try test(dest.accountLabel == "iCloud" && EKEventStore.marks.isEmpty, "iCloud default only, no writes")
        let original = try CalendarEvent(title: "整天测试", day: "2027-03-14", endDay: "2027-03-14")
        let marker = UUID().uuidString.lowercased()
        let create = CalendarJob(destination: dest, action: .create, marker: marker, event: original)
        let first = try client.apply(create)!
        let stored = EKEventStore.current!
        try test(stored.url?.absoluteString == create.appleMarker && stored.isAllDay, "all day and marker")
        try test(
            first.id == stored.calendarItemIdentifier && stored.notes == nil && stored.location == nil,
            "exact receipt, no body")
        let timed = try CalendarEvent(
            title: "更新安排", day: "2027-01-01", endDay: "2027-01-01", zone: "UTC", start: 1_798_761_600,
            end: 1_798_765_200)
        let patch = CalendarJob(
            destination: dest, action: .update, marker: marker, event: timed, previous: original, receipt: first)
        for field in [\EKEvent.hasAttendees, \.isDetached, \.hasRecurrenceRules] {
            stored[keyPath: field] = true
            try reject("REMOTE_CHANGED") { _ = try client.apply(patch) }
            stored[keyPath: field] = false
        }
        stored.notes = "远端笔记"
        try reject("REMOTE_CHANGED") { _ = try client.apply(patch) }
        stored.notes = nil
        stored.url = nil
        try reject("REMOTE_CHANGED") { _ = try client.apply(patch) }
        stored.url = URL(string: create.appleMarker)
        stored.title = "远端修改"
        try reject("REMOTE_CHANGED") { _ = try client.apply(patch) }
        stored.title = original.title
        let previous = stored.lastModifiedDate
        stored.lastModifiedDate = Date()
        try reject("REMOTE_CHANGED") { _ = try client.apply(patch) }
        stored.lastModifiedDate = previous
        EKEventStore.cloud.allowsContentModifications = false
        try reject("ACCOUNT_CHANGED") { _ = try client.apply(patch) }
        EKEventStore.cloud.allowsContentModifications = true
        EKEventStore.access = .denied
        try reject("APPLE_AUTH") { _ = try client.apply(patch) }
        EKEventStore.access = .fullAccess
        try test(EKEventStore.marks == ["save"], "unchanged on unsafe action")
        stored.calendarItemIdentifier = UUID().uuidString
        let second = try client.apply(patch)
        try test(
            second?.id == stored.calendarItemIdentifier && stored.title == timed.title && !stored.isAllDay,
            "identifier recovery with marker and single edit")
        let remove = CalendarJob(
            destination: dest, action: .remove, marker: marker, event: timed, previous: timed, receipt: second)
        try test(
            try client.apply(remove) == nil && EKEventStore.marks == ["save", "save", "remove"],
            "remove only own record")
        EKEventStore.failure = true
        try reject("UNCERTAIN") { _ = try client.apply(create) }
        let reconcile = CalendarJob(
            destination: dest, action: .check, marker: marker, event: original, pending: .create)
        try test(try client.apply(reconcile) != nil && EKEventStore.marks.count == 4, "check never rewrites")
        print("Passed \(checks) isolated Apple adapter checks. No EventKit store linked.")
    }
}
