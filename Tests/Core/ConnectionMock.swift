import Foundation
import QuickRingCore

// Only the standalone test process links this transport. No provider, account or scoped bookmark is accessed.
enum SimulatedHost {
    private static let directory = temp.appendingPathComponent("文稿/QuickRing", isDirectory: true)
    private static var attached = false
    private static var consent = false
    private static var choices: [CalendarTarget] = []
    static func restore() throws { if attached { try app.restoreVault(VaultRoot(directory)) } }
    static func approveNext() { consent = true }
    static func request(_ raw: Object) throws -> Object? {
        let service = (raw["service"] as? String).flatMap { CalendarService(rawValue: $0) }
        switch raw["op"] as? String {
        case "tests.directory":
            return ["path": directory.path]
        case "vault.pick":
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let result = try app.attachVault(VaultRoot(directory), createFolders: true)
            attached = true
            return result
        case "vault.unlink":
            attached = false
            return try app.detachVault()
        case "vault.note":
            let file = try app.obsidianNote(raw)
            guard file.path.hasPrefix(directory.path + "/") else { throw RingError("FAIL", "out of scope") }
            return [:]
        case "calendar.connect":
            guard let service, service != .google else { throw RingError("DISABLED", "deferred") }
            let title = service == .apple ? "iCloud" : "飞书个人账号"
            choices = [
                CalendarTarget(service, account: "sandbox", id: "primary", label: "个人安排", accountLabel: title),
                CalendarTarget(service, account: "sandbox", id: "other", label: "家庭与创作", accountLabel: title),
            ]
            return ["choices": choices.map(\.brief)]
        case "calendar.select":
            guard let choice = choices.first(where: { $0.key == raw["key"] as? String && $0.service == service })
            else { throw CalendarJob.accountChanged }
            try app.selectCalendar(choice)
            return [:]
        case "calendar.disconnect":
            guard let service else { throw CalendarJob.changed }
            try app.unlinkCalendar(service)
            return [:]
        case "calendar.perform":
            let proposal = try app.proposeCalendar(raw)
            guard consent else { return ["cancelled": true] }
            consent = false
            try app.beginCalendar(proposal)
            let result = proposal.job.action == .remove ? nil : RemoteReceipt(id: "test-event", revision: "1")
            try app.finishCalendar(proposal, receipt: result)
            return ["completed": true]
        default: return nil
        }
    }
}
