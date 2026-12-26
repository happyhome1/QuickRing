import AppKit
import QuickRingCore

/// The page can ask for a picker or propose a specific operation on a saved record.
/// Only the native host may resolve authorizations, show consent and invoke an adapter.
@MainActor final class Connections {
    private let service: LocalService
    private let apple = AppleCalendars()
    private let feishu = FeishuConnection()
    private var verified: [CalendarService: [CalendarTarget]] = [:]
    private(set) var busy = false
    private let disabled = RingError("DISABLED", "Google 日历稍后配置。")
    private let wait = RingError("BUSY", "请先完成当前的连接或核对。")
    private let cancelled: Object = ["cancelled": true]

    init(_ service: LocalService) { self.service = service }
    private func confirm(_ window: NSWindow, title: String, details: String, button: String) async -> Bool {
        guard window.isVisible, window.attachedSheet == nil else { return false }
        let sheet = NSAlert()
        sheet.messageText = title
        sheet.informativeText = details
        let cancel = sheet.addButton(withTitle: "取消")
        let send = sheet.addButton(withTitle: button)
        cancel.keyEquivalent = "\r"
        send.keyEquivalent = ""
        return await sheet.beginSheetModal(for: window) == .alertSecondButtonReturn
    }
    private func connectVault(_ initial: URL?, window: NSWindow) async throws -> Object {
        let url: URL
        if let initial {
            url = initial
        } else if let picked = await VaultAccess.choose(window) {
            url = picked
        } else {
            return cancelled
        }
        let (root, overview) = try await service.withEngine { _ in
            let root = try VaultRoot(url)
            return (root, try root.overview())
        }
        let missing = overview["missing"] as? [String] ?? []
        let total = overview["valid"] as? Int ?? 0
        let skipped = (overview["skipped"] as? Int ?? 0) + (overview["other"] as? Int ?? 0)
        let create = missing.isEmpty ? "" : "\n将创建 " + missing.joined(separator: "、") + "。"
        let message =
            "\(url.path)\n\n可读取 \(total) 条，跳过 \(skipped) 项。" + create
            + "\n保存时会写入这个文件夹，现有同步工具也可能传输这些文件。不会迁移本机记录或发送日程。"
        if initial != nil {
            print("Waiting for directory confirmation.")
            fflush(stdout)
        }
        guard await confirm(window, title: "连接此 Obsidian 目录？", details: message, button: "连接并切换") else {
            return cancelled
        }
        return try await service.withEngine { [service] in
            try service.vault.connect(root, create: !missing.isEmpty, engine: $0)
        }
    }
    private func calendars(_ type: CalendarService, login: Bool) async throws -> [CalendarTarget] {
        let choices: [CalendarTarget]
        verified[type] = nil
        switch type {
        case .apple: choices = try await apple.calendars(request: login)
        case .feishu: choices = try await feishu.calendars(signIn: login)
        case .google: throw disabled
        }
        guard !choices.isEmpty else { throw RingError("CAL_EMPTY", "没有可写日历。请先在该账户中添加可写日历。") }
        verified[type] = choices
        return choices
    }
    // Explicit one-time setup by the owner. Reads calendar lists only. Never changes an existing choice.
    func setup() async -> [String] {
        guard !busy else { return ["BUSY"] }
        busy = true
        defer { busy = false }
        var result = [String]()
        for type in [CalendarService.feishu, .apple] {
            do {
                print("Checking " + type.rawValue + " calendar access.")
                fflush(stdout)
                let choices = try await calendars(type, login: type == .apple)
                let old = try await service.withEngine { try $0.selectedCalendar(type) }
                let suggested: CalendarTarget?
                if type == .feishu {
                    suggested = choices.count == 1 ? choices.first : nil
                } else {
                    suggested = apple.preferred(in: choices)
                }
                let choice =
                    old.flatMap { prior in choices.first { $0.key == prior.key } } ?? (old == nil ? suggested : nil)
                if let choice {
                    try await service.withEngine { try $0.selectCalendar(choice) }
                }
                let source = type == .apple ? apple.sourceSummary(choices, chosen: choice) : "personal"
                result.append("\(type.rawValue): writable=\(choices.count), selected=\(choice != nil), \(source)")
            } catch { result.append(type.rawValue + ": " + ((error as? RingError)?.code ?? "ERROR")) }
        }
        return result
    }
    private func perform(_ raw: Object, window: NSWindow) async throws -> Object {
        let proposal = try await service.withEngine { try $0.proposeCalendar(raw) }
        let job = proposal.job
        guard job.destination.service != .google else { throw disabled }
        let verb = job.action.label
        let caption = verb + job.destination.service.label + "中的日程？"
        guard await confirm(window, title: caption, details: proposal.confirmation, button: "确认" + verb) else {
            return cancelled
        }
        try await service.withEngine { try $0.beginCalendar(proposal) }
        let receipt: RemoteReceipt?
        do {
            switch job.destination.service {
            case .apple: receipt = try apple.apply(job)
            case .feishu: receipt = try await feishu.send(.apply, job: job).receipt
            case .google: throw disabled
            }
        } catch {
            // A failed verification before any mutation is safe to retry with fresh consent.
            // A timeout or an unrecognized reply stays pending until a read-only reconciliation.
            let before = [
                "FEISHU_LOGIN", "FEISHU_CLI", "OFFLINE", "APPLE_AUTH", "ACCOUNT_CHANGED", "REMOTE_CHANGED",
                "SCHEDULE",
            ]
            let safe = (error as? RingError).map { before.contains($0.code) } ?? false
            try await service.withEngine { try $0.failCalendar(proposal, definitelyNotWritten: safe) }
            throw error
        }
        do { try await service.withEngine { try $0.finishCalendar(proposal, receipt: receipt) } } catch {
            throw CalendarJob.uncertain
        }
        return ["completed": true]
    }
    func handle(_ raw: Object, window: NSWindow, external: URL? = nil) async throws -> Object {
        guard !busy, window.attachedSheet == nil else { throw wait }
        busy = true
        defer { busy = false }
        let op = raw.field("op")
        switch op {
        case "vault.pick": return try await connectVault(external, window: window)
        case "vault.unlink":
            guard
                await confirm(
                    window, title: "断开 Obsidian？", details: "停止访问这个目录。原文件、历史原稿和日历日程都保留，再次连接原目录后可继续使用。",
                    button: "断开连接")
            else { return cancelled }
            return try await service.withEngine { [service] in try service.vault.unlink($0) }
        case "vault.note":
            let url = try await service.withEngine { try $0.obsidianNote(raw) }
            try await VaultAccess.openNote(url)
            return [:]
        default: break
        }
        guard let type = CalendarService(rawValue: raw.field("service")), type != .google else { throw disabled }
        switch op {
        case "calendar.connect":
            let choices = try await calendars(type, login: true)
            return ["choices": choices.map(\.brief)]
        case "calendar.select":
            guard let choice = verified[type]?.first(where: { $0.key == raw.field("key") }) else {
                throw CalendarJob.accountChanged
            }
            try await service.withEngine { try $0.selectCalendar(choice) }
            return [:]
        case "calendar.disconnect":
            try await service.withEngine { try $0.unlinkCalendar(type) }
            verified[type] = nil
            return [:]
        case "calendar.perform": return try await perform(raw, window: window)
        default: throw RingError("DENIED", "未开放的操作。")
        }
    }
}
