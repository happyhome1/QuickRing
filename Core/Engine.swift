import Foundation

/// The host calls all methods on one serial queue. IPC never accepts filesystem locations,
/// arbitrary clipboard content, shell commands, sync targets or calendar credentials.
public final class LocalEngine {
    private let base: URL
    private let builtins: URL
    let global: LocalIndex
    private var space: Workspace?
    private var linkedVault: VaultRoot?
    private var needsAccess = false
    private let fixedNow: Date?
    private let fixedZone: TimeZone?
    private var config: Object
    var clock: TimeRules { TimeRules(zone: fixedZone ?? .autoupdatingCurrent, now: fixedNow ?? Date()) }
    private var localDocument: String?

    public static let defaults: Object = [
        "skin": "mist", "motion": "orbit", "home": "tasks", "showOrb": true, "keepOpen": false,
        "hotkey": "ctrlOptionQ", "recap": false, "recapTime": "18:00", "morning": false,
    ]
    public init(base: URL, skills: URL, now: Date? = nil, zone: TimeZone? = nil) throws {
        self.base = base
        self.builtins = skills
        self.fixedNow = now
        self.fixedZone = zone
        try LocalFiles.create(base)
        global = try LocalIndex(base.appendingPathComponent("Preferences.sqlite"))
        config = Self.defaults
        let settings = try global.value("settings")
        if let object = try? JSONSerialization.jsonObject(with: Data(settings.utf8)) as? Object {
            config = Self.defaults.merging(object) { _, saved in saved }
        }
        let active = try global.value("space")
        needsAccess = !(try global.value("vault.active")).isEmpty
        if !active.isEmpty && !needsAccess {
            space = try Workspace(name: active, base: base, skills: skills, clock: clock)
        }
    }
    public func restoreVault(_ root: VaultRoot) throws {
        try root.verify()
        let previous = try global.value("vault.active")
        if !previous.isEmpty {
            guard previous == root.id else { throw RingError("VAULT_MISSING", "仓库标识有变化，请重新选择。") }
            space = try Workspace(name: "vault", base: base, skills: builtins, clock: clock, vault: root)
        }
        linkedVault = root
        needsAccess = false
    }
    public func attachVault(_ root: VaultRoot, createFolders: Bool = false) throws -> Object {
        if createFolders { try root.setup() }
        try root.verify()
        let actual = try VaultRoot(root.url)
        guard actual.id == root.id else { throw RingError("VAULT_MISSING", "仓库发生了变化，请重新选择。") }
        let result = try switchSpace("vault", vault: actual)
        linkedVault = actual
        return result
    }
    public func detachVault() throws -> Object {
        let name = (space?.name == "vault" || space == nil) ? "personal" : space!.name
        let result = try switchSpace(name)
        linkedVault = nil
        return result
    }
    private func switchSpace(_ name: String, vault: VaultRoot? = nil) throws -> Object {
        let selected = try Workspace(name: name, base: base, skills: builtins, clock: clock, vault: vault)
        let drafts = try selected.index.drafts()
        try global.chooseSpace(name, externalID: vault?.id)
        space = selected
        localDocument = nil
        needsAccess = false
        return ["drafts": drafts]
    }
    public func refreshVault() throws { try space?.refreshVault(clock) }
    public func obsidianNote(_ raw: Object) throws -> URL {
        let w = try current(raw)
        guard w.files.vault != nil else { throw RingError("VAULT", "请先连接 Obsidian。") }
        let record = try w.item(raw)
        guard !record.builtIn else { throw RingError("VAULT", "这条内置提示词只在应用中提供。") }
        try w.files.verifyCurrent(record)
        return try w.files.safeURL(record.kind, record.file)
    }
    public func info() -> Object {
        let c = clock
        let badge = space?.badge(c) ?? ["pending": 0, "urgent": 0]
        return [
            "space": space?.name ?? "", "prefs": config, "badge": badge, "today": c.today,
            "vault": [
                "connected": linkedVault != nil, "label": linkedVault?.label ?? "", "needsAccess": needsAccess,
            ] as Object,
            "zone": c.zone.identifier, "skipped": space?.skipped ?? 0, "indexDirty": space?.indexDirty ?? false,
        ]
    }
    public func markMorning() throws -> Bool {
        guard let space, config.flag("morning"), try space.index.value("morning") != clock.today else {
            return false
        }
        try space.index.set("morning", clock.today)
        return (space.badge(clock)["pending"] as? Int ?? 0) > 0
    }
    public func recapDue() throws -> Bool {
        let c = clock
        guard let space, config.flag("recap"), try space.index.value("recap") != c.today,
            TimeRules.clock(c.now, in: c.zone) >= config.text("recapTime")
        else { return false }
        try space.index.set("recap", c.today)
        return (space.badge(c)["pending"] as? Int ?? 0) > 0
    }
    private func setPreference(_ raw: Object) throws {
        let key = raw.text("key")
        let stringOptions: [String: [String]] = [
            "skin": ["mist", "night"], "motion": ["orbit", "fixed", "off"],
            "home": ["tasks", "skills", "capture", "favorites"],
            "hotkey": ["ctrlOptionQ", "ctrlShiftSpace", "optionShiftSpace", "ctrlOptionSpace", "none"],
        ]
        var copy = config
        if let options = stringOptions[key], options.contains(raw.text("value")) {
            copy[key] = raw.text("value")
        } else if ["keepOpen", "showOrb", "morning", "recap"].contains(key), let value = raw["value"] as? Bool {
            copy[key] = value
        } else if key == "recapTime" {
            _ = try TimeRules.minOfDay(raw.text("value"))
            copy[key] = raw.text("value")
        } else {
            throw RingError("SETTING", "设置值无效。")
        }
        try global.set("settings", Markdown.quoted(copy))
        config = copy
    }
    func current(_ raw: Object) throws -> Workspace {
        guard let space, raw.text("space") == space.name else { throw RingError("SPACE", "资料空间已切换，请重新打开面板。") }
        return space
    }
    public func folder(_ raw: Object) throws -> URL {
        let w = try current(raw)
        if raw.flag("versions") {
            guard w.files.vault != nil else { throw RingError("VAULT", "请先切换到已连接的仓库。") }
            try LocalFiles.directory(w.files.versions)
            return w.files.versions
        }
        try w.files.vault?.verify()
        let url = raw.flag("skills") ? w.files.folder(.skill) : w.files.root
        try LocalFiles.directory(w.files.base)
        try LocalFiles.directory(w.files.root)
        try LocalFiles.directory(url)
        return url
    }
    public func documentChosen(_ path: String) { localDocument = path }
    public func clipboard(_ raw: Object) throws -> String {
        let w = try current(raw)
        let e = try w.item(raw)
        switch e.kind {
        case .skill: return try w.files.bodyForSkill(e)
        case .favorite: return raw.flag("body") ? e.body : e.source
        case .capture: return e.body
        default: throw RingError("DENIED", "不支持复制此项。")
        }
    }
    public func source(_ raw: Object) throws -> (String, String) {
        let w = try current(raw)
        let record = try w.item(raw, kind: .favorite)
        if w.files.vault != nil { try w.files.verifyCurrent(record) }
        if record.format == "网页" { return ("网页", try canonicalWeb(record.source)) }
        return ("文档", record.source)
    }

    private func calendarTools(_ raw: Object, _ clock: TimeRules) throws -> Object {
        let day = raw.text("day", fallback: clock.today)
        switch raw.text("op") {
        case "day.shift":
            let delta = raw["days"] as? Int ?? 0
            guard (-3660...3660).contains(delta) else { throw Markdown.unreadable }
            return ["day": try TimeRules.shift(day, delta)]
        case "task.default": return try clock.defaults(day: day).json
        case "task.preview":
            if let text = raw["quick"] as? String {
                let (title, t) = try clock.quick(
                    text, day: day, startOffset: raw.text("startOffset"), endOffset: raw.text("endOffset"))
                return t.json.merging(["title": title]) { _, v in v }
            }
            var plan = Plan.read(raw.object("plan"))
            if let target = raw["moveTo"] as? String { plan = try clock.moving(plan, to: target) }
            return try clock.resolve(plan, duration: raw["duration"] as? Int).json
        default: throw RingError("DENIED", "未知时间操作。")
        }
    }

    public func execute(_ raw: Object) throws -> Object {
        let op = raw.text("op")
        let rules = clock
        guard raw["v"] as? Int == 1, raw["targets"] == nil, raw["qr_calendar_targets"] == nil,
            raw["sync"] == nil
        else { throw RingError("DENIED", "保存记录和同步日历需要分开操作。") }
        switch op {
        case "status": return [:]
        case "boot":
            return ["drafts": try space?.index.drafts() ?? [:]]
        case "space.choose":
            let name = raw.text("name")
            return try switchSpace(name, vault: name == "vault" ? linkedVault : nil)
        case "calendar.info": return try calendarInfo(raw)
        case "vault.refresh":
            try refreshVault()
            return [:]
        case "prefs.set":
            try setPreference(raw)
            return [:]
        default: break
        }
        let w = try current(raw)
        if ["save", "trash", "restore"].contains(op) { try w.refreshVault(rules) }
        switch op {
        case "day.shift", "task.default", "task.preview": return try calendarTools(raw, rules)
        case "tasks": return try calendarStatuses(w, w.dayList(raw, rules))
        case "list": return try w.collection(raw, clock: rules)
        case "detail":
            let detail = try w.detail(raw)
            if raw.flag("visit"), detail.text("kind") == "favorite" {
                try w.index.recordVisit(raw.text("id"), rules.stamp)
            }
            return detail
        case "history.clear":
            try w.index.clearHistory(id: raw.text("id"))
            return [:]
        case "draft.set":
            let key = raw.text("key")
            let data = raw.text("value")
            guard
                ["quick", "task", "taskEdit", "capture", "favorite", "favoriteEdit", "captureEdit"].contains(key),
                data.utf8.count <= 512_000
            else {
                throw RingError("DRAFT", "草稿过长，未能存储。")
            }
            if !data.isEmpty {
                guard (try? JSONSerialization.jsonObject(with: Data(data.utf8))) is Object else {
                    throw Markdown.unreadable
                }
            }
            try w.index.set("draft." + key, data)
            return [:]
        case "save":
            if raw.text("kind") == "favorite", raw.text("format") == "文档",
                ["create", "edit"].contains(raw.text("action"))
            {
                let path = raw.text("source")
                let current = w.entries[raw.text("id")]
                guard path == localDocument || (current?.format == "文档" && current?.source == path) else {
                    throw RingError("FILE", "请先通过系统窗口选择文档。")
                }
            }
            return try w.save(raw, clock: rules)
        case "trash", "restore": return try w.move(raw, restore: op == "restore", clock: rules)
        case "rescan":
            try w.rescan(rules)
            return ["skipped": w.skipped, "total": w.entries.count]
        default: throw RingError("DENIED", "这个操作未开放。")
        }
    }
}
