import CryptoKit
import Foundation

/// This local edition owns a deliberately small, canonical Markdown dialect.
/// A file with an unknown layout is never re-serialized over its original bytes.
enum Markdown {
    static let unreadable = RingError("FORMAT", "该文件不是可安全写入的本地格式，原文已保留。")
    static func version(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func quoted(_ value: Any) throws -> String {
        let bytes = try JSONSerialization.data(
            withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        guard let str = String(data: bytes, encoding: .utf8) else { throw unreadable }
        return str
    }
    private static let front = try! NSRegularExpression(
        pattern: #"^---[ \t]*\r?\n([\s\S]*?)^---[ \t]*(?:\r?\n|\z)"#, options: [.anchorsMatchLines])
    static func split(_ data: Data) throws -> (String?, String) {
        let content = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data[...]
        guard let text = String(data: content, encoding: .utf8), !text.contains("\0") else { throw unreadable }
        let firstLine = text.prefix { !$0.isNewline }
        guard firstLine.trimmingCharacters(in: .whitespaces) == "---", text.hasPrefix("---") else {
            return (nil, text)
        }
        let str = text as NSString
        guard let m = front.firstMatch(in: text, range: NSRange(location: 0, length: str.length)),
            m.range.location == 0, m.range.length <= 65_536
        else { throw unreadable }
        return (str.substring(with: m.range(at: 1)), str.substring(from: NSMaxRange(m.range)))
    }

    static func encode(_ entry: Entry) throws -> Data {
        var lines = ["---", "qr_schema: 1"]
        func field(_ name: String, _ value: Any) throws { lines.append(name + ": " + (try quoted(value))) }
        try field("qr_kind", entry.kind.folder)
        try field("qr_id", entry.id)
        try field("qr_title", entry.title)
        lines.append("qr_created: " + entry.createdDay)
        try field("qr_created_at", entry.created)
        try field("qr_operation", entry.operation)
        if !entry.tags.isEmpty { try field("tags", entry.tags.map { "QuickRing/" + $0 }) }
        if !entry.aliases.isEmpty { try field("qr_aliases", entry.aliases) }
        if !entry.source.isEmpty { try field("qr_source", entry.source) }
        if !entry.sourceID.isEmpty { try field("qr_source_id", entry.sourceID) }
        switch entry.kind {
        case .task:
            guard let p = entry.plan else { throw unreadable }
            try field("qr_schedule", p.mode)
            lines.append("qr_date: " + p.day)
            if !p.endDay.isEmpty { lines.append("qr_end_date: " + p.endDay) }
            if p.mode == "timed" {
                try field("qr_time", p.start)
                try field("qr_end_time", p.end)
                try field("qr_timezone", p.zone)
                if !p.startOffset.isEmpty { try field("qr_start_offset", p.startOffset) }
                if !p.endOffset.isEmpty { try field("qr_end_offset", p.endOffset) }
            }
            try field("qr_urgent", entry.urgent)
            try field("qr_done", entry.done)
            if entry.done && !entry.completed.isEmpty { lines.append("qr_completed: " + entry.completed) }
            // Consent is never inferred from dates or the kind of record.
            lines.append("qr_calendar_targets: []")
        case .favorite:
            try field("qr_format", entry.format)
            try field("qr_pinned", entry.pinned)
        case .capture: break
        case .skill: throw unreadable
        }
        return Data((lines.joined(separator: "\n") + "\n---\n" + entry.body).utf8)
    }

    static func read(_ data: Data, kind: Kind, file: String, clock: TimeRules) throws -> Entry {
        if kind == .skill { return try skill(data, file: file) }
        let (header, body) = try split(data)
        guard let header else { throw unreadable }
        var fields: Object = [:]
        for line in header.split(whereSeparator: \.isNewline) {
            guard let sep = line.firstIndex(of: ":") else { throw unreadable }
            let key = String(line[..<sep])
            let raw = String(line[line.index(after: sep)...]).trimmed
            guard fields[key] == nil else { throw unreadable }
            if ["qr_created", "qr_date", "qr_end_date", "qr_completed"].contains(key) {
                _ = try TimeRules.date(raw)
                fields[key] = raw
            } else {
                fields[key] = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed])
            }
        }
        return try decode(
            fields: fields, body: body, data: data, kind: kind, file: file, clock: clock, canonical: true)
    }
    static func decode(
        fields: Object, body: String, data: Data, kind: Kind, file: String, clock: TimeRules, canonical: Bool
    ) throws -> Entry {
        let id = fields.text("qr_id")
        guard UUID(uuidString: id) != nil, fields.text("qr_kind") == kind.folder,
            !fields.text("qr_title").trimmed.isEmpty
        else { throw unreadable }
        var item = Entry(
            id: id, kind: kind, title: fields.text("qr_title"), created: fields.text("qr_created_at"),
            createdDay: fields.text("qr_created"), body: body,
            tags: try cleanList(fields.strings("tags"), tags: true), aliases: fields.strings("qr_aliases"),
            source: fields.text("qr_source"), sourceID: fields.text("qr_source_id"))
        item.operation = fields.text("qr_operation")
        if kind == .task {
            let p = Plan(
                mode: fields.text("qr_schedule"), day: fields.text("qr_date"),
                start: fields.text("qr_time"), endDay: fields.text("qr_end_date"),
                end: fields.text("qr_end_time"), zone: fields.text("qr_timezone"),
                startOffset: fields.text("qr_start_offset"), endOffset: fields.text("qr_end_offset"))
            item.plan = try clock.resolve(p).plan
            item.urgent = fields.flag("qr_urgent")
            item.done = fields.flag("qr_done")
            item.completed = fields.text("qr_completed")
        } else if kind == .favorite {
            item.pinned = fields.flag("qr_pinned")
            item.format = fields.text("qr_format")
            guard ["网页", "文档"].contains(item.format) else { throw unreadable }
            if item.format == "网页" { _ = try canonicalWeb(item.source) }
        }
        if canonical { guard try encode(item) == data else { throw unreadable } }
        item.file = file
        item.version = version(data)
        return item
    }

    static func skill(_ data: Data, file: String) throws -> Entry {
        let (header, body) = try split(data)
        guard !body.trimmed.isEmpty else { throw RingError("EMPTY", "提示词正文为空。") }
        var order = Int.max
        var seen = Set<String>()
        if let header {
            for raw in header.split(whereSeparator: \.isNewline) {
                let line = String(raw).trimmed
                if line.isEmpty || line.hasPrefix("#") { continue }
                guard let sep = line.firstIndex(of: ":") else { throw unreadable }
                let key = String(line[..<sep]).trimmed
                let value = String(line[line.index(after: sep)...]).trimmed
                guard seen.insert(key).inserted, !key.isEmpty else { throw unreadable }
                if key == "qr_order" {
                    guard let n = Int(value) else { throw unreadable }
                    order = n
                } else if key == "qr_kind" {
                    guard [Kind.skill.folder, "\"调度提示词\"", "'调度提示词'"].contains(value) else { throw unreadable }
                } else if value.first == "[" || value.first == "\"" || value.first == "{" {
                    _ = try JSONSerialization.jsonObject(with: Data(value.utf8), options: [.fragmentsAllowed])
                } else if value.first == "'" && (!value.hasSuffix("'") || value.count < 2) {
                    throw unreadable
                }
            }
        }
        let title = (file as NSString).deletingPathExtension
        return Entry(
            id: "s-" + version(Data(file.utf8)), kind: .skill, title: title, created: "", createdDay: "",
            order: order, version: version(data), file: file)
    }
}
