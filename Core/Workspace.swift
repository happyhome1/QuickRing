import Foundation

final class Workspace {
    let name: String
    let files: LocalFiles
    let index: LocalIndex
    var entries = [String: Entry]()
    var skipped = 0
    var skippedSkills = 0
    var indexDirty = false
    private var bySource = [String: [String]]()
    private var taskTimes = [String: TimeRules.Resolved]()
    private var taskZone: String = ""
    private var lastCreated = ""

    init(name: String, base: URL, skills: URL, clock: TimeRules, vault: VaultRoot? = nil) throws {
        guard (vault == nil && (name == "personal" || name == "example")) || (vault != nil && name == "vault")
        else {
            throw RingError("SPACE", "请选择已连接的资料空间。")
        }
        self.name = name
        let folder = vault.map { "vault-" + $0.id } ?? name
        self.files = try LocalFiles(
            base: base.appendingPathComponent(folder, isDirectory: true), skills: skills, vault: vault)
        self.index = try LocalIndex(files.base.appendingPathComponent("Local.sqlite"))
        try rescan(clock)
        if name == "example", try index.value("seed") != "1" {
            try addExamples(clock)
            try index.set("seed", "1")
        }
    }
    func refreshVault(_ clock: TimeRules) throws {
        if files.vault != nil { try rescan(clock, onlyChanges: true) }
    }
    func rescan(_ clock: TimeRules, onlyChanges: Bool = false) throws {
        let scan = try files.scan(clock: clock)
        if onlyChanges && !indexDirty && skipped == scan.skipped && entries.count == scan.items.count
            && scan.items.allSatisfy({ key, value in
                guard let old = entries[key] else { return false }
                return old.version == value.version && old.file == value.file && old.builtIn == value.builtIn
            })
        {
            return
        }
        entries = scan.items
        skipped = scan.skipped
        skippedSkills = scan.skillsSkipped
        lastCreated = entries.values.map(\.created).max() ?? ""
        bySource = [:]
        for item in entries.values where item.kind == .task && !item.sourceID.isEmpty {
            bySource[item.sourceID, default: []].append(item.id)
        }
        refreshTime(clock)
        try index.rebuild(entries)
        indexDirty = false
    }
    func refreshSkills(_ clock: TimeRules) throws {
        let scan = try files.scan(clock: clock, skillsOnly: true)
        entries = entries.filter { $0.value.kind != .skill }
        for (key, value) in scan.items { entries[key] = value }
        skipped += scan.skipped - skippedSkills
        skippedSkills = scan.skipped
    }
    func refreshTime(_ clock: TimeRules) {
        taskZone = clock.zone.identifier
        taskTimes = [:]
        for item in entries.values where item.kind == .task {
            if let p = item.plan { taskTimes[item.id] = try? clock.resolve(p) }
        }
    }
    func badge(_ clock: TimeRules) -> Object {
        if taskZone != clock.zone.identifier { refreshTime(clock) }
        let day = clock.today
        var total = 0
        var urgent = 0
        for (key, time) in taskTimes where time.firstDay <= day {
            guard let row = entries[key], !row.done else { continue }
            total += 1
            if row.urgent { urgent += 1 }
        }
        return ["pending": total, "urgent": urgent]
    }
    func item(_ raw: Object, kind: Kind? = nil, requireVersion: Bool = true) throws -> Entry {
        guard let record = entries[raw.text("id")], kind == nil || record.kind == kind else {
            throw RingError("MISSING", "找不到这条记录，请重新载入。")
        }
        guard !requireVersion || raw.text("version") == record.version else {
            throw RingError("CONFLICT", "这条记录已更新，请重新载入或保留草稿。")
        }
        return record
    }
    private func associated(_ id: String) -> [Entry] {
        (bySource[id] ?? []).compactMap { entries[$0] }.sorted {
            if $0.done != $1.done { return !$0.done }
            return $0.created > $1.created
        }
    }
    private func currentTask(_ id: String) -> Entry? {
        associated(id).first(where: { !$0.done })
    }

    func detail(_ raw: Object) throws -> Object {
        let entry = try item(raw, requireVersion: false)
        var result = entry.detail
        if entry.kind == .capture { result["linked"] = associated(entry.id).map(\.brief) }
        if entry.kind == .task {
            if let ref = entries[entry.sourceID] { result["reference"] = ref.brief }
            if let t = taskTimes[entry.id] { result["minutes"] = t.minutes }
        }
        return result
    }
    func dayList(_ raw: Object, _ clock: TimeRules) throws -> Object {
        if taskZone != clock.zone.identifier { refreshTime(clock) }
        let today = clock.today
        let day = raw.text("day", fallback: today)
        _ = try TimeRules.date(day)
        var rows = [(entry: Entry, time: TimeRules.Resolved, prior: Bool, order: String)]()
        for (key, t) in taskTimes where t.firstDay <= day {
            guard let item = entries[key] else { continue }
            let prior = t.lastDay < day
            if prior && (day != today || (item.done && item.completed != today)) { continue }
            if raw.flag("review") && item.done { continue }
            rows.append((item, t, prior, t.firstDay < day && !prior ? "00:00" : t.sortTime))
        }
        rows.sort { a, b in
            if a.entry.done != b.entry.done { return !a.entry.done }
            if a.entry.urgent != b.entry.urgent { return a.entry.urgent }
            if a.prior != b.prior { return !a.prior }
            if a.order != b.order { return a.order < b.order }
            if a.entry.created != b.entry.created { return a.entry.created > b.entry.created }
            return a.entry.id < b.entry.id
        }
        let views: [Object] = rows.map { row in
            var data = row.entry.brief
            data["prior"] = row.prior
            data["period"] = row.time.label
            data["firstDay"] = row.time.firstDay
            data["lastDay"] = row.time.lastDay
            return data
        }
        return ["items": views, "day": day, "today": today]
    }
    // Use only the workspace snapshot. A search never enumerates the vault
    // or reloads prompt bodies, even when the query changes during IME input.
    private func search(_ raw: Object, limit: Int, offset: Int) throws -> Object {
        let tagsOnly = raw.text("scope") == "tags"
        let filter = raw.text("filter")
        guard ["", "task", "capture", "favorite", "skill", "untagged"].contains(filter) else {
            throw RingError("SCOPE", "未知的资料类型。")
        }
        let query = raw.text("query").trimmed
        if tagsOnly {
            var filter = String(query.folded.drop(while: { $0 == "#" || $0 == "＃" }))
            if filter.hasPrefix("quickring/") { filter.removeFirst(10) }
            var usage: [String: (name: String, count: Int)] = [:]
            for row in entries.values where row.kind != .skill {
                for name in row.tags {
                    let key = name.folded
                    guard filter.isEmpty || key.contains(filter) else { continue }
                    let value = usage[key] ?? (name: name, count: 0)
                    usage[key] = (min(name, value.name), value.count + 1)
                }
            }
            let n = min(100, max(1, raw["limit"] as? Int ?? 64))
            let result: [Object] = usage.values.sorted {
                $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
            }.dropFirst(offset).prefix(n).map { ["name": $0.name, "count": $0.count] }
            return ["facets": result, "total": usage.count]
        }
        let terms = query.folded.split(whereSeparator: \.isWhitespace).map(String.init)
        var tags = raw.strings("tags").map(\.folded)
        guard terms.count + tags.count <= 32, query.count <= 400 else {
            throw RingError("SEARCH", "请减少关键词或标签。")
        }
        var words = [String]()
        for term in terms {
            if term.first == "#" || term.first == "＃" {
                let tag = String(term.drop(while: { $0 == "#" || $0 == "＃" }))
                tags.append(tag.hasPrefix("quickring/") ? String(tag.dropFirst(10)) : tag)
            } else { words.append(term) }
        }
        var usage: [String: (name: String, count: Int)] = [:]
        var matches: [(row: Entry, score: Int)] = []
        for row in entries.values {
            if filter == "untagged" {
                if row.kind == .skill || !row.tags.isEmpty { continue }
            } else if !filter.isEmpty && row.kind.rawValue != filter { continue }
            if !tags.allSatisfy({ tag in row.tags.contains { $0.folded == tag } }) { continue }
            var score = 0
            if !words.isEmpty {
                let fields = row.kind == .skill ? [row.title] :
                    [row.title, row.aliases.joined(separator: "\n"), row.tags.joined(separator: "\n"),
                     row.body, row.source]
                var cached = [Int: String]()
                let hit = words.allSatisfy { word in
                    for (i, text) in fields.enumerated() where !text.isEmpty {
                        let lowered = cached[i] ?? text.folded
                        cached[i] = lowered
                        if lowered.contains(word) {
                            score += i == 0 && lowered == word ? 12 : 8 - i
                            return true
                        }
                    }
                    return false
                }
                if !hit { continue }
            }
            if row.kind != .skill {
                for name in row.tags {
                    let key = name.folded, value = usage[key] ?? (name: name, count: 0)
                    usage[key] = (min(name, value.name), value.count + 1)
                }
            }
            matches.append((row, score))
        }
        let facets: [Object] = usage.values.sorted {
            $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
        }.prefix(24).map { ["name": $0.name, "count": $0.count] }
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.row.created != $1.row.created { return $0.row.created > $1.row.created }
            return $0.row.id < $1.row.id
        }
        let views = matches.dropFirst(offset).prefix(limit).map { $0.row.brief }
        return ["items": views, "total": matches.count, "facets": facets, "tags": [String](), "skipped": skipped]
    }

    func collection(_ raw: Object, clock: TimeRules) throws -> Object {
        let limit = min(100, max(1, raw["limit"] as? Int ?? 30))
        let offset = max(0, raw["offset"] as? Int ?? 0)
        let scope = raw.text("scope")
        let query = raw.text("query").trimmed
        var rows: [Entry]
        var tags = [String]()
        switch scope {
        case "tags", "search":
            return try search(raw, limit: limit, offset: offset)
        case "skills":
            try refreshSkills(clock)
            rows = entries.values.filter {
                $0.kind == .skill && (query.isEmpty || $0.title.folded.contains(query.folded))
            }.sorted {
                if $0.order != $1.order { return $0.order < $1.order }
                if $0.title.folded == $1.title.folded { return $0.id < $1.id }
                return $0.title.folded < $1.title.folded
            }
        case "captures":
            let terms = query.folded.split(whereSeparator: \.isWhitespace).map(String.init)
            rows = entries.values.filter { row in
                guard row.kind == .capture else { return false }
                if terms.isEmpty { return true }
                let fields = (row.body + "\n" + row.source + "\n" + row.tags.joined(separator: " ")).folded
                return terms.allSatisfy { term in
                    if term.first == "#" { return row.tags.contains { $0.folded == String(term.dropFirst()) } }
                    return fields.contains(term)
                }
            }.sorted { $0.created == $1.created ? $0.id < $1.id : $0.created > $1.created }
        case "favorites", "history":
            if indexDirty {
                try index.rebuild(entries)
                indexDirty = false
            }
            let ids = try index.matches(
                terms: query, filter: raw.text("filter"), tags: raw.strings("tags"), recent: scope == "history")
            rows = ids.compactMap { entries[$0] }
            tags = Set(entries.values.filter { $0.kind == .favorite }.flatMap(\.tags)).sorted()
        case "trash":
            let trash = try files.scan(clock: clock, trash: true)
            rows = trash.items.values.sorted { $0.created > $1.created }
        default: throw RingError("SCOPE", "未知的资料类型。")
        }
        let views: [Object] = rows.dropFirst(offset).prefix(limit).map { row in
            var info = row.brief
            if row.kind == .capture, let active = currentTask(row.id) { info["linkedID"] = active.id }
            return info
        }
        return ["items": views, "total": rows.count, "tags": tags, "skipped": skippedSkills]
    }

    private func nextStamp(_ clock: TimeRules) -> String {
        var stamp = clock.stamp
        if stamp <= lastCreated {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: lastCreated), abs(d.timeIntervalSince(clock.now)) < 1 {
                stamp = f.string(from: d.addingTimeInterval(0.001))
            }
        }
        lastCreated = stamp
        return stamp
    }

    func save(_ raw: Object, clock: TimeRules) throws -> Object {
        let action = raw.text("action")
        let request = raw.text("requestId").lowercased()
        guard let uuid = UUID(uuidString: request), uuid.uuidString.lowercased() == request else {
            throw RingError("REQUEST", "这次保存缺少有效的操作编号。")
        }
        let isNew = action == "create"
        let id = isNew ? request : raw.text("id")
        guard let kind = Kind(rawValue: raw.text("kind")), kind != .skill else { throw Markdown.unreadable }
        if let existing = entries[id], existing.operation == request, existing.kind == kind {
            return ["item": existing.brief, "replayed": true]
        }
        var value: Entry
        if isNew {
            guard entries[id] == nil else { throw RingError("CONFLICT", "这条记录已经存在，请重新载入。") }
            value = Entry(id: id, kind: kind, title: "", created: nextStamp(clock), createdDay: clock.today)
        } else {
            value = try item(raw, kind: kind)
        }
        switch (kind, action) {
        case (.task, "done"):
            let done = raw.flag("value")
            if !done, value.done, !value.sourceID.isEmpty, currentTask(value.sourceID) != nil {
                throw RingError("LINKED", "原收录已有另一条未完成待办。请先处理它，再撤销这条完成记录。")
            }
            value.done = done
            value.completed = done ? clock.today : ""
        case (.task, "urgent"): value.urgent = raw.flag("value")
        case (.task, "move"):
            guard let plan = value.plan else { throw Markdown.unreadable }
            let shifted = try clock.moving(plan, to: raw.text("to"))
            value.plan = try clock.resolve(shifted).plan
        case (.task, "create"), (.task, "edit"):
            if isNew, !raw.text("sourceID").isEmpty {
                guard let capture = entries[raw.text("sourceID")], capture.kind == .capture else {
                    throw RingError("SOURCE", "关联收录已移除，请先恢复原文。")
                }
                if let active = currentTask(capture.id) { return ["item": active.brief, "linked": true] }
                value.tags = capture.tags
                value.sourceID = capture.id
                value.source = "[[QuickRing/快速收录/\((capture.file as NSString).deletingPathExtension)]]"
            }
            if let text = raw["quick"] as? String {
                let (title, resolved) = try clock.quick(
                    text, day: raw.text("day"), startOffset: raw.text("startOffset"),
                    endOffset: raw.text("endOffset"))
                value.title = title
                value.plan = resolved.plan
            } else {
                value.title = try raw.text("title").trimmed.checked(240)
                value.plan = try clock.resolve(Plan.read(raw.object("plan"))).plan
            }
            value.urgent = raw.flag("urgent")
            if raw["tags"] != nil { value.tags = try cleanList(raw.strings("tags"), tags: true) }
        case (.capture, "create"), (.capture, "edit"):
            value.body = try raw.text("body").checked(60_000, multiline: true)
            let line = value.body.trimmed.split(whereSeparator: \.isNewline).first ?? ""
            value.title = String(line.prefix(180))
            value.source = try raw.text("source").trimmed.checked(3000, empty: true)
            value.tags = try cleanList(raw.strings("tags"), tags: true)
        case (.favorite, "pin"): value.pinned = raw.flag("value")
        case (.favorite, "merge"):
            value.tags = try cleanList(value.tags + raw.strings("tags"), tags: true)
        case (.favorite, "create"), (.favorite, "edit"):
            value.title = try raw.text("title").trimmed.checked(240)
            value.format = raw.text("format") == "文档" ? "文档" : "网页"
            let source = try raw.text("source").trimmed.checked(3000)
            if value.format == "文档" {
                guard source.hasPrefix("/"), !source.hasSuffix("/") else {
                    throw RingError("FILE", "请在选择窗口中指定一个文档。")
                }
                value.source = source
            } else {
                value.source = try canonicalWeb(source)
            }
            if let match = entries.values.first(where: {
                $0.kind == .favorite && $0.id != value.id && $0.format == value.format && $0.source == value.source
            }) {
                throw RingError("DUPLICATE", "该地址已收藏，可合并标签并保留原备注。", ["match": match.brief])
            }
            value.body = try raw.text("body").checked(20_000, empty: true, multiline: true)
            value.tags = try cleanList(raw.strings("tags"), tags: true)
            value.aliases = try cleanList(raw.strings("aliases"), tags: false)
        default: throw RingError("DENIED", "此操作不可用。")
        }
        value.operation = request
        let saved = try files.save(value, clock: clock)
        update(saved, clock: clock)
        return ["item": saved.brief]
    }

    private func update(_ item: Entry, clock: TimeRules) {
        entries[item.id] = item
        if let plan = item.plan {
            taskTimes[item.id] = try? clock.resolve(plan)
            let source = item.sourceID
            if !source.isEmpty, bySource[source]?.contains(item.id) != true {
                bySource[source, default: []].append(item.id)
            }
        }
        do { try index.index(item) } catch { indexDirty = true }
    }
    func move(_ raw: Object, restore: Bool, clock: TimeRules) throws -> Object {
        if restore {
            let records = try files.scan(clock: clock, trash: true)
            guard let record = records.items[raw.text("id")], record.version == raw.text("version"),
                entries[record.id] == nil
            else { throw RingError("CONFLICT", "此项已恢复或发生变化。") }
            if record.kind == .task && !record.done && !record.sourceID.isEmpty, currentTask(record.sourceID) != nil
            {
                throw RingError("CONFLICT", "这条收录已有未完成待办，请先处理它。")
            }
            if record.kind == .favorite
                && entries.values.contains(where: { $0.kind == .favorite && $0.source == record.source })
            {
                throw RingError("CONFLICT", "已有相同地址的收藏。")
            }
            try files.move(record, restore: true)
            update(record, clock: clock)
            return ["item": record.brief]
        }
        let record = try item(raw)
        try files.move(record, restore: false)
        entries.removeValue(forKey: record.id)
        taskTimes.removeValue(forKey: record.id)
        if record.kind == .favorite {
            do { try index.remove(record.id) } catch { indexDirty = true }
        }
        return ["item": record.brief]
    }
}
