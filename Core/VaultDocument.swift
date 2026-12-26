import Foundation

/// A conservative top-level frontmatter editor. Unknown keys and unmodified lines are copied
/// directly. Only simple scalar fields and string lists that can round-trip are editable.
struct VaultDocument {
    private static let controlled: Set<String> = [
        "qr_schema", "qr_kind", "qr_id", "qr_title", "qr_created", "qr_created_at",
        "qr_operation", "qr_source", "qr_source_id", "qr_aliases", "qr_schedule", "qr_date", "qr_end_date",
        "qr_time",
        "qr_end_time", "qr_timezone", "qr_start_offset", "qr_end_offset", "qr_urgent", "qr_done", "qr_completed",
        "qr_format", "qr_pinned", "tags",
    ]
    private static let booleans: Set<String> = ["qr_done", "qr_urgent", "qr_pinned"]
    private static let lists: Set<String> = ["tags", "qr_aliases"]
    private let data: Data
    private let prefix: String
    private let eol: String
    private let header: [String]
    private let ending: String
    let body: String
    private var fields = Object()
    private var at = [String: Int]()
    private var notes = [Int: String]()
    private var listItems = [String: Set<Int>]()
    private var foreignTags = [String]()
    private static var invalid: RingError { Markdown.unreadable }

    init(_ bytes: Data) throws {
        data = bytes
        let bom = bytes.starts(with: [0xef, 0xbb, 0xbf])
        guard let source = String(data: bom ? Data(bytes.dropFirst(3)) : bytes, encoding: .utf8),
            !source.contains("\0")
        else { throw Self.invalid }
        let nl = source.hasPrefix("---\r\n") ? "\r\n" : "\n"
        let start = "---" + nl
        guard source.hasPrefix(start), let range = source.range(of: nl + "---" + nl),
            range.lowerBound > source.startIndex
        else { throw Self.invalid }
        let offset = source.index(source.startIndex, offsetBy: start.count)
        guard range.lowerBound > offset, source[..<range.lowerBound].utf8.count <= 65536 else { throw Self.invalid }
        prefix = (bom ? "\u{feff}" : "") + start
        eol = nl
        ending = nl + "---" + nl
        body = String(source[range.upperBound...])
        header = String(source[offset..<range.lowerBound]).components(separatedBy: nl)
        var key = ""
        var seen = Set<String>()
        for (i, line) in header.enumerated() {
            let trimmed = line.trimmed
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if line.first?.isWhitespace == true || line.hasPrefix("- ") {
                if Self.lists.contains(key), trimmed.hasPrefix("- ") {
                    guard var items = fields[key] as? [String], let index = at[key],
                        Self.strip(String(header[index].dropFirst(key.count + 1))).0.isEmpty
                    else { throw Self.invalid }
                    let (value, comment) = Self.strip(String(trimmed.dropFirst(2)))
                    items.append(try Self.scalar(value))
                    fields[key] = items
                    listItems[key, default: []].insert(i)
                    notes[i] = comment
                } else if key.isEmpty || Self.controlled.contains(key) {
                    throw Self.invalid
                }
                continue
            }
            guard let split = line.firstIndex(of: ":") else { throw Self.invalid }
            key = String(line[..<split])
            guard key == key.trimmed, !key.isEmpty, !key.contains(where: { "'\"{}[]!&*|?".contains($0) }),
                key != "<<", seen.insert(key).inserted
            else { throw Self.invalid }
            guard Self.controlled.contains(key) else { continue }
            let (token, comment) = Self.strip(String(line[line.index(after: split)...]))
            at[key] = i
            notes[i] = comment
            if Self.lists.contains(key) {
                if token.isEmpty {
                    fields[key] = [String]()
                } else if let values = try? JSONSerialization.jsonObject(with: Data(token.utf8)) as? [String] {
                    fields[key] = values
                } else if token.hasPrefix("["), token.hasSuffix("]"), !token.contains("\""), !token.contains("'") {
                    fields[key] = try token.dropFirst().dropLast().split(separator: ",").map {
                        try Self.scalar(String($0).trimmed)
                    }
                } else {
                    throw Self.invalid
                }
            } else if Self.booleans.contains(key) {
                guard ["true", "false"].contains(token.lowercased()) else { throw Self.invalid }
                fields[key] = token.lowercased() == "true"
            } else {
                fields[key] = try Self.scalar(token)
            }
        }
        if let v = fields["qr_schema"] as? String, v != "1" { throw Self.invalid }
        let tags = fields.strings("tags")
        foreignTags = tags.filter { !$0.lowercased().hasPrefix("quickring/") }
        fields["tags"] = tags.filter { $0.lowercased().hasPrefix("quickring/") }
    }
    private static func strip(_ line: String) -> (String, String) {
        var quote: Character?
        var slash = false
        var before = true
        for i in line.indices {
            let c = line[i]
            if slash {
                slash = false
                continue
            }
            if c == "\\", quote == "\"" {
                slash = true
                continue
            }
            if c == "#" && quote == nil && before { return (String(line[..<i]).trimmed, String(line[i...])) }
            if c == "\"" || c == "'" { if quote == nil { quote = c } else if quote == c { quote = nil } }
            before = c.isWhitespace
        }
        return (line.trimmed, "")
    }
    private static func scalar(_ token: String) throws -> String {
        if token.hasPrefix("\"") {
            guard
                let text = try JSONSerialization.jsonObject(with: Data(token.utf8), options: .fragmentsAllowed)
                    as? String
            else { throw invalid }
            return text
        }
        if token.hasPrefix("'") {
            guard token.count > 1, token.hasSuffix("'") else { throw invalid }
            return String(token.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if let c = token.first, "[{}]&*!|>%@".contains(c) { throw invalid }
        guard !token.contains(": "), !token.contains(where: \.isNewline) else { throw invalid }
        return token
    }
    func read(kind: Kind, file: String, clock: TimeRules) throws -> Entry {
        var content = fields
        guard let uuid = UUID(uuidString: content.text("qr_id")) else { throw Self.invalid }
        content["qr_id"] = uuid.uuidString.lowercased()
        if content.text("qr_title").isEmpty { content["qr_title"] = (file as NSString).deletingPathExtension }
        _ = try content.text("qr_title").checked(240)
        if content.text("qr_created").isEmpty {
            content["qr_created"] = content.text("qr_date", fallback: "1970-01-01")
        }
        _ = try TimeRules.date(content.text("qr_created"))
        if content.text("qr_created_at").isEmpty {
            content["qr_created_at"] = content.text("qr_created") + "T00:00:00.000Z"
        }
        if !content.text("qr_completed").isEmpty { _ = try TimeRules.date(content.text("qr_completed")) }
        if kind == .task && content.text("qr_schedule").isEmpty { content["qr_schedule"] = "task" }
        if kind == .task && content.text("qr_schedule") == "task"
            && ["qr_time", "qr_end_time", "qr_end_date"].contains(where: { !content.text($0).isEmpty })
        {
            throw Self.invalid
        }
        if kind == .task && content.text("qr_schedule") == "all_day"
            && (!content.text("qr_time").isEmpty || !content.text("qr_end_time").isEmpty)
        {
            throw Self.invalid
        }
        return try Markdown.decode(
            fields: content, body: body, data: data, kind: kind, file: file, clock: clock, canonical: false)
    }
    private static func encoded(_ entry: Entry) throws -> [String: String] {
        guard let text = try Markdown.split(Markdown.encode(entry)).0 else { throw invalid }
        var values = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let split = line.firstIndex(of: ":") else { throw invalid }
            values[String(line[..<split])] = String(line[line.index(after: split)...]).trimmed
        }
        return values
    }
    func patched(from before: Entry, to after: Entry) throws -> Data {
        guard before.id == after.id, before.kind == after.kind else { throw Self.invalid }
        let old = try Self.encoded(before)
        let new = try Self.encoded(after)
        var lines = header.map { Optional($0) }
        for key in Self.controlled.sorted() where old[key] != new[key] {
            var next = new[key]
            if key == "tags" && !foreignTags.isEmpty {
                next = try Markdown.quoted(foreignTags + after.tags.map { "QuickRing/" + $0 })
            }
            if let position = at[key] {
                let comment = notes[position] ?? ""
                let suffix = comment.isEmpty ? "" : " " + comment
                lines[position] = next.map { key + ": " + $0 + suffix } ?? (comment.isEmpty ? nil : comment)
                for i in listItems[key] ?? [] {
                    let comment = notes[i] ?? ""
                    lines[i] = comment.isEmpty ? nil : comment
                }
            } else if let next {
                lines.append(key + ": " + next)
            }
        }
        var resultBody = after.body
        if before.body == after.body || before.body.replacingOccurrences(of: "\r\n", with: "\n") == after.body {
            resultBody = body
        } else if eol == "\r\n" {
            resultBody = after.body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
                of: "\n", with: eol)
        }
        let output = prefix + lines.compactMap { $0 }.joined(separator: eol) + ending + resultBody
        return Data(output.utf8)
    }
}
