import Foundation

// SQLite contains the approved destination and a durable receipt. There is no background sender.
// Every new write requires a fresh native confirmation; an intent left by interruption is read-only.
private struct Binding: Codable, Equatable {
    var marker: String
    var receipt: RemoteReceipt?
    var sent: CalendarEvent?
    var pending: CalendarAction?
    var requested: CalendarEvent?
    var changedAt: String?
}
public struct CalendarProposal {
    public let job: CalendarJob
    fileprivate let key: String
    fileprivate let was: String
    fileprivate let record: Object
    public var confirmation: String {
        let name = job.destination.name
        let date = job.event.period
        var summary = "\(name)\n\n\(job.event.title)\n\(date)"
        if job.action == .update, let previous = job.previous {
            summary += "\n\n原日程\n\(previous.title)\n\(previous.period)"
        }
        if job.action == .remove { return summary + "\n\n只移除此日历中的关联日程，保留本地待办。" }
        if job.action == .check {
            let detail = job.receipt == nil ? "在此日历的相应时段内查找唯一标记。不会创建、修改或移除日程。" : "只核对已绑定的日程，不写入。"
            return summary + "\n\n" + detail
        }
        let targetNote = job.destination.service == .apple ? "系统日历将依据该账户的设置同步。" : "不会发送笔记正文、标签或来源。"
        return summary + "\n\n只同步这一次。以后修改、完成或移除时仍需手动确认。" + targetNote
    }
}
extension LocalEngine {
    private func serialize<T: Encodable>(_ data: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(data), as: UTF8.self)
    }
    private func decode<T: Decodable>(_ data: String, _ type: T.Type) throws -> T? {
        guard !data.isEmpty else { return nil }
        guard let obj = try? JSONDecoder().decode(type, from: Data(data.utf8)) else {
            throw RingError("LEDGER", "日历连接记录异常。已停止写入，防止创建重复日程。")
        }
        return obj
    }
    public func selectedCalendar(_ service: CalendarService) throws -> CalendarTarget? {
        try decode(global.value("calendar." + service.rawValue), CalendarTarget.self)
    }
    public func selectCalendar(_ target: CalendarTarget) throws {
        guard !target.id.isEmpty, !target.account.isEmpty else { throw CalendarJob.accountChanged }
        try global.set("calendar." + target.service.rawValue, serialize(target))
    }
    public func unlinkCalendar(_ service: CalendarService) throws {
        try global.set("calendar." + service.rawValue, "")
    }
    private func bindingKey(_ space: Workspace, _ row: Entry, _ target: CalendarTarget) -> String {
        "copy." + CalendarTarget.digest(space.files.base.lastPathComponent, row.id, target.key)
    }
    private func calendarRecord(_ raw: Object) throws -> (Workspace, Entry) {
        let w = try current(raw)
        guard w.name != "example" else { throw RingError("EXAMPLE", "示例空间不允许发送日程。") }
        try w.refreshVault(clock)
        let item = try w.item(raw, kind: .task)
        try w.files.verifyCurrent(item)
        return (w, item)
    }
    func calendarStatuses(_ workspace: Workspace, _ day: Object) throws -> Object {
        guard workspace.name != "example", var items = day["items"] as? [Object] else { return day }
        let selected = try CalendarService.allCases.compactMap { try selectedCalendar($0) }
        guard !selected.isEmpty else { return day }
        for i in items.indices {
            guard let entry = workspace.entries[items[i].text("id")] else { continue }
            var summary = ""
            for target in selected {
                let key = bindingKey(workspace, entry, target)
                guard let binding = try decode(global.value(key), Binding.self) else { continue }
                if binding.pending != nil {
                    summary = "待核对"
                    break
                }
                guard binding.receipt != nil else { continue }
                if binding.sent != (try? CalendarEvent(entry)) {
                    summary = "日程有差异"
                } else if summary.isEmpty {
                    summary = "已发送"
                }
            }
            if !summary.isEmpty { items[i]["calendarState"] = summary }
        }
        var result = day
        result["items"] = items
        return result
    }
    public func calendarInfo(_ raw: Object) throws -> Object {
        let source = raw.text("id").isEmpty ? nil : try calendarRecord(raw)
        var targets = [Object]()
        for service in CalendarService.allCases {
            var choice: Object = ["service": service.rawValue, "label": service.label, "connected": false]
            if let target = try selectedCalendar(service) {
                choice = target.brief
                choice["connected"] = true
                if let (w, row) = source {
                    let b = try decode(global.value(bindingKey(w, row, target)), Binding.self)
                    let next = try? CalendarEvent(row)
                    choice["bound"] = b?.receipt != nil
                    choice["pending"] = b?.pending != nil
                    choice["last"] = b?.changedAt ?? ""
                    choice["action"] =
                        b?.pending != nil
                        ? "check"
                        : next == nil
                            ? "local" : b?.receipt == nil ? "create" : (b?.sent == next ? "same" : "update")
                    if let old = b?.sent {
                        choice["lastTitle"] = old.title
                        choice["lastPeriod"] = old.period
                    }
                }
            }
            targets.append(choice)
        }
        var result: Object = ["targets": targets]
        if let (_, row) = source {
            let event = try? CalendarEvent(row)
            result["title"] = event?.title ?? row.title
            result["period"] = event?.period ?? "普通待办，仅本地"
            result["eligible"] = event != nil
        }
        return result
    }
    public func proposeCalendar(_ raw: Object) throws -> CalendarProposal {
        let (w, item) = try calendarRecord(raw)
        guard let provider = CalendarService(rawValue: raw.text("service")),
            let target = try selectedCalendar(provider), target.key == raw.text("key"),
            let action = CalendarAction(rawValue: raw.text("action"))
        else { throw CalendarJob.accountChanged }
        let key = bindingKey(w, item, target)
        let old = try global.value(key)
        let binding = try decode(old, Binding.self)
        let desired: CalendarEvent
        switch action {
        case .check:
            guard binding?.pending != nil, let request = binding?.requested else { throw CalendarJob.changed }
            desired = request
        case .remove:
            guard binding?.pending == nil, let saved = binding?.sent, binding?.receipt != nil else {
                throw CalendarJob.changed
            }
            desired = saved
        case .create, .update:
            guard binding?.pending == nil else { throw CalendarJob.uncertain }
            desired = try CalendarEvent(item)
            guard action == (binding?.receipt == nil ? .create : .update), desired != binding?.sent else {
                throw RingError("UNCHANGED", "这条记录已处理或没有变化，请刷新后再试。")
            }
        }
        let job = CalendarJob(
            destination: target, action: action, marker: binding?.marker ?? UUID().uuidString.lowercased(),
            event: desired, previous: binding?.sent, receipt: binding?.receipt, pending: binding?.pending)
        try job.validate(for: provider)
        return CalendarProposal(job: job, key: key, was: old, record: raw)
    }
    // Called by the native host only after the user approves the exact target and fields in a system sheet.
    public func beginCalendar(_ proposal: CalendarProposal) throws {
        let job = proposal.job
        let now = try proposeCalendar(proposal.record)
        guard now.key == proposal.key, now.was == proposal.was, now.job.action == job.action,
            now.job.destination == job.destination, now.job.event == job.event
        else { throw CalendarJob.changed }
        if job.action == .check { return }
        var b = try decode(proposal.was, Binding.self) ?? Binding(marker: job.marker)
        b.pending = job.action
        b.requested = job.event
        try global.set(proposal.key, serialize(b))
    }
    public func finishCalendar(_ proposal: CalendarProposal, receipt: RemoteReceipt?) throws {
        let job = proposal.job
        guard var b = try decode(global.value(proposal.key), Binding.self), b.marker == job.marker,
            b.requested == job.event, b.pending == (job.action == .check ? job.pending : job.action)
        else { throw CalendarJob.uncertain }
        if job.action == .remove || (job.action == .check && b.pending == .remove) {
            guard receipt == nil else { throw CalendarJob.changed }
            try global.set(proposal.key, "")
            return
        }
        guard let receipt, !receipt.id.isEmpty else { throw CalendarJob.uncertain }
        b.sent = job.event
        b.receipt = receipt
        b.changedAt = clock.stamp
        b.requested = nil
        b.pending = nil
        try global.set(proposal.key, serialize(b))
    }
    public func failCalendar(_ proposal: CalendarProposal, definitelyNotWritten: Bool) throws {
        guard definitelyNotWritten, proposal.job.action != .check,
            let b = try decode(global.value(proposal.key), Binding.self), b.marker == proposal.job.marker,
            b.pending == proposal.job.action, b.requested == proposal.job.event
        else { return }
        try global.set(proposal.key, proposal.was)
    }
}
