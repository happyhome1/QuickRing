import CryptoKit
import Foundation

/// No body, source, tags, attendees, links to files, or arbitrary options are part of the wire model.
public enum CalendarService: String, Codable, CaseIterable {
    case feishu, apple, google
    public var label: String {
        switch self {
        case .feishu: return "飞书"
        case .apple: return "Apple 日历"
        case .google: return "Google 日历"
        }
    }
}
public struct CalendarTarget: Codable, Equatable {
    public let service: CalendarService
    public let account: String
    public let id: String
    public let label: String
    public let accountLabel: String
    public init(_ service: CalendarService, account: String, id: String, label: String, accountLabel: String) {
        self.service = service
        self.account = account
        self.id = id
        self.label = label
        self.accountLabel = accountLabel
    }
    public static func digest(_ values: String...) -> String {
        SHA256.hash(data: (try? JSONEncoder().encode(values)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
    public var key: String { Self.digest(service.rawValue, account, id) }
    public var brief: Object { ["key": key, "service": service.rawValue, "label": label, "account": accountLabel] }
    public var name: String { "\(service.label) · \(accountLabel) / \(label)" }
}

public struct CalendarEvent: Codable, Equatable {
    public let title: String
    public let day: String
    public let endDay: String
    public let zone: String
    public let start: Int64?
    public let end: Int64?
    public var allDay: Bool { start == nil && end == nil }
    public var nextDay: String { (try? TimeRules.shift(endDay, 1)) ?? "" }
    public init(
        title: String, day: String, endDay: String, zone: String = "", start: Int64? = nil, end: Int64? = nil
    ) throws {
        self.title = try title.checked(250)
        self.day = day
        self.endDay = endDay
        self.zone = zone
        self.start = start
        self.end = end
        _ = try TimeRules.date(day)
        _ = try TimeRules.date(endDay)
        try validate()
    }
    public func validate() throws {
        let invalid = RingError("SCHEDULE", "日期或时区不正确，不能同步。")
        _ = try title.checked(250)
        guard !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            day <= endDay, !nextDay.isEmpty
        else { throw invalid }
        _ = try TimeRules.date(day)
        if allDay { return }
        guard let start, let end, start < end, let tz = TimeZone(identifier: zone),
            TimeRules.dayKey(Date(timeIntervalSince1970: Double(start)), in: tz) == day,
            TimeRules.dayKey(Date(timeIntervalSince1970: Double(end)), in: tz) == endDay
        else { throw invalid }
    }
    init(_ item: Entry) throws {
        guard item.kind == .task, let p = item.plan, p.mode != "task" else {
            throw RingError("LOCAL_ONLY", "普通待办只保存在本地。请先设置定时或全天并保存。")
        }
        let prefix = item.done && !item.title.hasPrefix("✓ ") ? "✓ " : ""
        if p.mode == "all_day" {
            try self.init(title: prefix + item.title, day: p.day, endDay: p.endDay)
        } else {
            guard let tz = TimeZone(identifier: p.zone) else { throw RingError("ZONE", "时区无效。") }
            let a = try TimeRules.instant(p.day, p.start, tz, p.startOffset, "startOffset").0
            let b = try TimeRules.instant(p.endDay, p.end, tz, p.endOffset, "endOffset").0
            try self.init(
                title: prefix + item.title, day: p.day, endDay: p.endDay, zone: p.zone,
                start: Int64(a.timeIntervalSince1970), end: Int64(b.timeIntervalSince1970))
        }
    }
    public func rfc3339(_ seconds: Int64) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: zone)
        return f.string(from: Date(timeIntervalSince1970: Double(seconds)))
    }
    public var period: String {
        if let start, let end, let tz = TimeZone(identifier: zone) {
            let a = Date(timeIntervalSince1970: Double(start))
            let b = Date(timeIntervalSince1970: Double(end))
            let first = TimeRules.clock(a, in: tz)
            let last = TimeRules.clock(b, in: tz)
            let u = TimeRules.offset(tz.secondsFromGMT(for: a))
            let v = TimeRules.offset(tz.secondsFromGMT(for: b))
            let offset = u == v ? u : u + " → UTC" + v
            let lastDate = day == endDay ? "" : endDay + " "
            return "\(day)  \(first) – \(lastDate)\(last) · \(zone) (UTC\(offset))"
        }
        return day == endDay ? "\(day) 全天" : "\(day) 至 \(endDay) 全天（含结束日）"
    }
    public func eventKitRange(local: TimeZone = .current) throws -> (Date, Date, TimeZone?) {
        try validate()
        if let a = start, let b = end, let tz = TimeZone(identifier: zone) {
            return (Date(timeIntervalSince1970: Double(a)), Date(timeIntervalSince1970: Double(b)), tz)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = local
        func midnight(_ key: String) throws -> Date {
            let fields = key.split(separator: "-").compactMap { Int($0) }
            guard fields.count == 3,
                let date = calendar.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2])),
                TimeRules.dayKey(date, in: local) == key
            else { throw CalendarJob.changed }
            return calendar.startOfDay(for: date)
        }
        return (try midnight(day), try midnight(nextDay), nil)
    }
    public func feishuFields(creating: Bool) -> Object {
        func endpoint(_ date: String, _ time: Int64?) -> Object {
            if let time { return ["timestamp": String(time), "timezone": zone] }
            return ["date": date]
        }
        // Lark's all-day end date is inclusive. Google and EventKit have exclusive ends.
        var data: Object = [
            "summary": title, "start_time": endpoint(day, start), "end_time": endpoint(endDay, end),
            "need_notification": false, "reminders": [Object](),
        ]
        if creating {
            data["visibility"] = "private"
            data["vchat"] = ["vc_type": "no_meeting"]
        }
        return data
    }
    public func googleFields(marker: String, creating: Bool) -> Object {
        func endpoint(_ date: String, _ time: Int64?) -> Object {
            if let time { return ["dateTime": rfc3339(time), "timeZone": zone] }
            return ["date": date]
        }
        var data: Object = [
            "summary": title, "start": endpoint(day, start), "end": endpoint(nextDay, end),
            "extendedProperties": ["private": ["quickring": marker]], "reminders": ["useDefault": false],
        ]
        if creating {
            data["id"] = marker.replacingOccurrences(of: "-", with: "").lowercased()
            data["visibility"] = "private"
        }
        return data
    }
    public func matchesFeishu(_ remote: Object) -> Bool {
        func same(_ key: String, _ date: String, _ time: Int64?) -> Bool {
            let field = remote.object(key)
            if let time {
                return field.text("timestamp") == String(time) && field.text("timezone", fallback: zone) == zone
            }
            return field.text("date") == date
        }
        return remote.text("summary") == title && same("start_time", day, start) && same("end_time", endDay, end)
    }
    public func matchesGoogle(_ remote: Object) -> Bool {
        func same(_ key: String, _ date: String, _ time: Int64?) -> Bool {
            let field = remote.object(key)
            guard let time else { return field.text("date") == date }
            let formatter = ISO8601DateFormatter()
            let text = field.text("dateTime")
            let a = formatter.date(from: text)
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let value = a ?? formatter.date(from: text) else { return false }
            return Int64(value.timeIntervalSince1970) == time && field.text("timeZone", fallback: zone) == zone
        }
        return remote.text("summary") == title && same("start", day, start) && same("end", nextDay, end)
    }
}

public enum CalendarAction: String, Codable {
    case create, update, remove, check
    public var label: String {
        switch self {
        case .create: return "创建"
        case .update: return "更新"
        case .remove: return "撤销"
        case .check: return "核对"
        }
    }
}
public struct RemoteReceipt: Codable, Equatable {
    public let id: String
    public let revision: String
    public init(id: String, revision: String) {
        self.id = id
        self.revision = revision
    }
}
public struct CalendarJob: Codable, Equatable {
    public let destination: CalendarTarget
    public let action: CalendarAction
    public let marker: String
    public let event: CalendarEvent
    public let previous: CalendarEvent?
    public let receipt: RemoteReceipt?
    public let pending: CalendarAction?
    public var googleID: String { marker.replacingOccurrences(of: "-", with: "").lowercased() }
    public var feishuMarker: String { "QuickRing-" + marker }
    public var appleMarker: String { "quickring-event://local/\(marker)" }
    public init(
        destination: CalendarTarget, action: CalendarAction, marker: String, event: CalendarEvent,
        previous: CalendarEvent? = nil, receipt: RemoteReceipt? = nil, pending: CalendarAction? = nil
    ) {
        self.destination = destination
        self.action = action
        self.marker = marker
        self.event = event
        self.previous = previous
        self.receipt = receipt
        self.pending = pending
    }
    public func validate(for service: CalendarService) throws {
        guard destination.service == service, UUID(uuidString: marker) != nil,
            !destination.id.isEmpty, !destination.account.isEmpty,
            action == .create
                ? (receipt == nil && previous == nil) : (action == .check || (receipt != nil && previous != nil))
        else { throw Self.changed }
        try event.validate()
        try previous?.validate()
    }
    public static let changed = RingError("REMOTE_CHANGED", "对方日历、归属或日程内容发生了变化，已停止。请先核对原日程。")
    public static let uncertain = RingError("UNCERTAIN", "未能确认日历结果。不会自动补发，请先核对。")
    public static let accountChanged = RingError("ACCOUNT_CHANGED", "日历账号或写入权限变了，请重新连接并选择。")
    public static let offline = RingError("OFFLINE", "未能读取远端日历，请检查网络和授权。")
}
