import Foundation

/// Civil dates do not move with time zones. Timed intervals use exact instants, [start,end).
struct TimeRules {
    var zone: TimeZone
    var now: Date

    static func calendar(_ zone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        cal.locale = Locale(identifier: "en_US_POSIX")
        return cal
    }
    static let utc = calendar(TimeZone(secondsFromGMT: 0)!)
    static func dayKey(_ date: Date, in zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    static func clock(_ date: Date, in zone: TimeZone) -> String {
        let parts = calendar(zone).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour!, parts.minute!)
    }
    static func offset(_ seconds: Int) -> String {
        String(format: "%@%02d:%02d", seconds >= 0 ? "+" : "-", abs(seconds) / 3600, abs(seconds) % 3600 / 60)
    }
    var today: String { Self.dayKey(now, in: zone) }
    var stamp: String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: now)
    }

    static func date(_ day: String) throws -> Date {
        let s = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.utf8.count == 10, s.count == 3, let y = Int(s[0]), (1...9999).contains(y),
            let m = Int(s[1]), let d = Int(s[2]),
            let date = utc.date(from: DateComponents(year: y, month: m, day: d)),
            dayKey(date, in: utc.timeZone) == day
        else { throw RingError("DATE", "请填写有效的日期。") }
        return date
    }
    static func shift(_ day: String, _ n: Int) throws -> String {
        let result = try date(day).addingTimeInterval(Double(n) * 86400)
        let key = dayKey(result, in: utc.timeZone)
        _ = try date(key)
        return key
    }
    static func minOfDay(_ value: String) throws -> Int {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let h = Int(parts[0]), (0...23).contains(h),
            let m = Int(parts[1]), (0...59).contains(m),
            String(format: "%02d:%02d", h, m) == value
        else { throw RingError("TIME", "请检查时间，小时应为 00–23，分钟应为 00–59。") }
        return h * 60 + m
    }

    /// Round trip both neighboring offsets to distinguish a gap from a repeated clock reading.
    static func instant(_ day: String, _ time: String, _ zone: TimeZone, _ chosen: String, _ field: String) throws
        -> (Date, String)
    {
        let base = try date(day).addingTimeInterval(Double(minOfDay(time) * 60))
        let offsets = Set([-129600.0, 0, 129600.0].map { zone.secondsFromGMT(for: base.addingTimeInterval($0)) })
        let candidates = offsets.sorted(by: >).filter {
            zone.secondsFromGMT(for: base.addingTimeInterval(-Double($0))) == $0
        }
        guard !candidates.isEmpty else {
            throw RingError("GAP", "\(day) \(time) 在这个时区不存在，请改选时间。")
        }
        let options = candidates.map(offset)
        if candidates.count > 1 && !options.contains(chosen) {
            let part = field == "startOffset" ? "开始" : "结束"
            throw RingError("AMBIGUOUS", "\(part)时间有两次，请选择 UTC 偏移。", ["field": field, "choices": options])
        }
        if !chosen.isEmpty && !options.contains(chosen) {
            throw RingError("OFFSET", "时区规则已经变化，请重新选择时间。")
        }
        let selected = candidates[options.firstIndex(of: chosen) ?? 0]
        return (base.addingTimeInterval(-Double(selected)), candidates.count > 1 ? offset(selected) : "")
    }

    struct Resolved {
        let plan: Plan
        let firstDay: String
        let lastDay: String
        let minutes: Int
        let label: String
        let sortTime: String
        var json: Object {
            ["plan": plan.json, "firstDay": firstDay, "lastDay": lastDay, "minutes": minutes, "period": label]
        }
    }

    func resolve(_ raw: Plan, duration: Int? = nil) throws -> Resolved {
        var p = raw
        let startDate = try Self.date(p.day)
        if p.mode == "task" {
            return Resolved(
                plan: Plan(day: p.day), firstDay: p.day, lastDay: p.day, minutes: 0, label: "", sortTime: "99")
        }
        if p.mode == "all_day" {
            let days = Int(try Self.date(p.endDay).timeIntervalSince(startDate) / 86400) + 1
            guard days >= 1 else { throw RingError("RANGE", "结束日不能早于开始日。") }
            return Resolved(
                plan: Plan(mode: "all_day", day: p.day, endDay: p.endDay), firstDay: p.day,
                lastDay: p.endDay, minutes: days * 1440, label: days == 1 ? "全天" : "全天 · 含结束日，共 \(days) 天",
                sortTime: "00:00")
        }
        guard p.mode == "timed", let z = TimeZone(identifier: p.zone) else {
            throw RingError("ZONE", "请检查日程类型和时区。")
        }
        let (start, offset) = try Self.instant(p.day, p.start, z, p.startOffset, "startOffset")
        p.startOffset = offset
        let end: Date
        if let duration {
            guard duration > 0, duration <= 5_270_400 else { throw RingError("RANGE", "请检查时段长度。") }
            end = start.addingTimeInterval(Double(duration * 60))
            p.endDay = Self.dayKey(end, in: z)
            p.end = Self.clock(end, in: z)
            let actual = Self.offset(z.secondsFromGMT(for: end))
            p.endOffset = try Self.instant(p.endDay, p.end, z, actual, "endOffset").1
        } else {
            (end, p.endOffset) = try Self.instant(p.endDay, p.end, z, p.endOffset, "endOffset")
        }
        guard end > start else { throw RingError("RANGE", "结束时间须晚于开始时间。跨天时请调整结束日。") }
        let first = Self.dayKey(start, in: zone)
        let last = Self.dayKey(end.addingTimeInterval(-1), in: zone)
        let endDay = Self.dayKey(end, in: zone)
        let a = Self.clock(start, in: zone)
        let b = Self.clock(end, in: zone)
        let cross = endDay == first ? "" : (endDay == (try? Self.shift(first, 1)) ? "次日 " : endDay + " ")
        let zoneLabel = z.identifier == zone.identifier ? "" : " · 原时区 \(z.identifier)"
        return Resolved(
            plan: p, firstDay: first, lastDay: last, minutes: Int(end.timeIntervalSince(start) / 60),
            label: "\(a) – \(cross)\(b)\(zoneLabel)", sortTime: a)
    }

    func moving(_ plan: Plan, to day: String) throws -> Plan {
        var p = plan
        let diff = Int(try Self.date(day).timeIntervalSince(Self.date(p.day)) / 86400)
        if !p.endDay.isEmpty { p.endDay = try Self.shift(p.endDay, diff) }
        p.day = day
        if diff != 0 {
            p.startOffset = ""
            p.endOffset = ""
        }
        return p
    }

    static let range = try! NSRegularExpression(
        pattern:
            #"^([0-9]{1,2})[:：]([0-9]{2})(?:\s*[-－~～—–至到]\s*(次日|翌日|明天)?\s*([0-9]{1,2})[:：]([0-9]{2}))?\s+(.+)$"#)
    static let looksTimed = try! NSRegularExpression(pattern: #"^[0-9]{1,2}[:：][0-9]"#)
    static let brokenSeparator = try! NSRegularExpression(
        pattern: #"^(?:[-－~～—–]|(?:至|到)\s*(?:次日|翌日|明天)?\s*[0-9]{1,2}[:：])"#)

    func quick(_ raw: String, day: String, startOffset: String = "", endOffset: String = "") throws -> (
        String, Resolved
    ) {
        let text = try raw.trimmed.checked(240)
        let range = NSRange(text.startIndex..., in: text)
        guard let m = Self.range.firstMatch(in: text, range: range) else {
            if Self.looksTimed.firstMatch(in: text, range: range) != nil {
                throw RingError("TIME", "可按「15:30–17:00 改封面」填写。")
            }
            return (text, try resolve(Plan(day: day)))
        }
        func part(_ n: Int) -> String {
            guard let r = Range(m.range(at: n), in: text) else { return "" }
            return String(text[r])
        }
        let title = part(6).trimmed
        guard !title.isEmpty,
            Self.brokenSeparator.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) == nil
        else {
            throw RingError("TIME", "请检查起止时间和标题。")
        }
        let start = String(format: "%02d", Int(part(1))!) + ":" + part(2)
        var p = Plan(
            mode: "timed", day: day, start: start, zone: zone.identifier, startOffset: startOffset,
            endOffset: endOffset)
        if part(4).isEmpty { return (title, try resolve(p, duration: 30)) }
        p.end = String(format: "%02d", Int(part(4))!) + ":" + part(5)
        guard !part(3).isEmpty || p.end != start else { throw RingError("RANGE", "钟点相同时请明确写「次日」。") }
        p.endDay = !part(3).isEmpty || p.end < start ? try Self.shift(day, 1) : day
        return (title, try resolve(p))
    }

    func defaults(day: String) throws -> Resolved {
        let local = Self.calendar(zone)
        let minutes = (local.component(.minute, from: now) / 30 + 1) * 30 - local.component(.minute, from: now)
        let next = now.addingTimeInterval(Double(minutes * 60))
        var p = Plan(mode: "timed", day: day, start: "09:00", zone: zone.identifier)
        if day == today {
            p.day = Self.dayKey(next, in: zone)
            p.start = Self.clock(next, in: zone)
            p.startOffset = Self.offset(zone.secondsFromGMT(for: next))
        }
        return try resolve(p, duration: 30)
    }
}
