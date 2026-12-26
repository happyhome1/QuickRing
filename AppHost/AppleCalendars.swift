import EventKit
import Foundation
import QuickRingCore

/// This store is used only from the main actor. No automatic sync, system-wide event scan or reminders.
@MainActor final class AppleCalendars {
    private let store = EKEventStore()
    private let permission = RingError("APPLE_AUTH", "请在「系统设置 → 隐私与安全性 → 日历」中允许 QuickRing 完全访问。仅写入无法核对重复日程。")
    private var granted: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    func calendars(request: Bool) async throws -> [CalendarTarget] {
        if !granted && request {
            let status = EKEventStore.authorizationStatus(for: .event)
            if status == .notDetermined || status == .writeOnly {
                do { guard try await store.requestFullAccessToEvents() else { throw permission } } catch {
                    throw permission
                }
            }
        }
        guard granted else { throw permission }
        return available().map(target)
    }
    private func available() -> [EKCalendar] {
        store.calendars(for: .event).filter {
            $0.allowsContentModifications && !$0.isSubscribed && $0.source != nil && $0.type != .birthday
        }
    }
    private func target(_ cal: EKCalendar) -> CalendarTarget {
        let source = cal.source!
        let label = source.sourceType == .local ? "本机（不传至 iCloud）" : (source.title.isEmpty ? "系统日历" : source.title)
        return CalendarTarget(
            .apple, account: CalendarTarget.digest(source.sourceIdentifier), id: cal.calendarIdentifier,
            label: cal.title, accountLabel: label)
    }
    private func isCloud(_ target: CalendarTarget) -> Bool {
        target.accountLabel.lowercased().contains("icloud")
    }
    func preferred(in choices: [CalendarTarget]) -> CalendarTarget? {
        let cloud = choices.filter(isCloud)
        let allowed = cloud.isEmpty ? choices.filter { $0.accountLabel.hasPrefix("本机（") } : cloud
        if allowed.count == 1 { return allowed.first }
        let primary = store.defaultCalendarForNewEvents?.calendarIdentifier
        return allowed.first { $0.id == primary }
    }
    func sourceSummary(_ choices: [CalendarTarget], chosen: CalendarTarget?) -> String {
        let cloud = choices.filter(isCloud).count
        let selected = chosen.map { isCloud($0) ? "iCloud" : "local" } ?? "none"
        return "iCloud=\(cloud), default=\(selected)"
    }
    private func checked(_ current: EKEvent, _ job: CalendarJob, expected: CalendarEvent, checkVersion: Bool) throws
        -> RemoteReceipt
    {
        let (a, b, _) = try expected.eventKitRange()
        guard current.calendar?.calendarIdentifier == job.destination.id,
            current.url?.absoluteString == job.appleMarker, current.title == expected.title,
            !current.hasRecurrenceRules, !current.isDetached, !current.hasAttendees,
            current.status != .canceled, current.isAllDay == expected.allDay,
            current.startDate == a, current.endDate == b,
            (current.notes ?? "").isEmpty, (current.location ?? "").isEmpty
        else { throw CalendarJob.changed }
        let revision = CalendarTarget.digest(
            job.appleMarker, expected.title, expected.period,
            String(current.lastModifiedDate?.timeIntervalSince1970 ?? 0))
        if checkVersion && revision != job.receipt?.revision { throw CalendarJob.changed }
        return RemoteReceipt(id: current.calendarItemIdentifier, revision: revision)
    }
    private func locate(_ job: CalendarJob, in cal: EKCalendar) throws -> EKEvent? {
        if let id = job.receipt?.id, let item = store.calendarItem(withIdentifier: id) as? EKEvent {
            guard item.url?.absoluteString == job.appleMarker,
                item.calendar.calendarIdentifier == cal.calendarIdentifier
            else { throw CalendarJob.changed }
            return item
        }
        // Identifier changes after account refresh: look up ONLY our opaque marker within one chosen calendar.
        let value = job.previous ?? job.event
        let (a, _, _) = try value.eventKitRange()
        let predicate = store.predicateForEvents(
            withStart: a.addingTimeInterval(-86400), end: a.addingTimeInterval(86400), calendars: [cal])
        let found = store.events(matching: predicate).filter { $0.url?.absoluteString == job.appleMarker }
        guard found.count <= 1 else { throw CalendarJob.changed }
        return found.first
    }
    func apply(_ job: CalendarJob) throws -> RemoteReceipt? {
        try job.validate(for: .apple)
        guard granted else { throw permission }
        store.reset()
        guard let calendar = available().first(where: { target($0) == job.destination }) else {
            throw CalendarJob.accountChanged
        }
        let item: EKEvent
        if job.action == .create {
            // A new marker is issued only when no receipt or pending intent exists.
            item = EKEvent(eventStore: store)
            item.calendar = calendar
            item.url = URL(string: job.appleMarker)
        } else {
            guard let existing = try locate(job, in: calendar) else { throw CalendarJob.changed }
            if job.action == .check {
                guard job.pending != .remove else { throw CalendarJob.uncertain }
                return try checked(existing, job, expected: job.event, checkVersion: false)
            }
            guard let prior = job.previous else { throw CalendarJob.changed }
            _ = try checked(existing, job, expected: prior, checkVersion: true)
            if job.action == .remove {
                do {
                    try store.remove(existing, span: .thisEvent, commit: true)
                    return nil
                } catch { throw CalendarJob.uncertain }
            }
            item = existing
        }
        let (a, b, tz) = try job.event.eventKitRange()
        item.title = job.event.title
        item.isAllDay = job.event.allDay
        item.timeZone = tz
        item.startDate = a
        item.endDate = b
        item.alarms = []
        do {
            try store.save(item, span: .thisEvent, commit: true)
            guard let saved = store.calendarItem(withIdentifier: item.calendarItemIdentifier) as? EKEvent else {
                throw CalendarJob.uncertain
            }
            return try checked(saved, job, expected: job.event, checkVersion: false)
        } catch { throw CalendarJob.uncertain }
    }
}
