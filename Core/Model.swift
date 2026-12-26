import Foundation

public typealias Object = [String: Any]

public struct RingError: Error, LocalizedError {
    public let code: String
    public let note: String
    public let info: Object
    public var errorDescription: String? { note }
    public init(_ code: String, _ note: String, _ info: Object = [:]) {
        self.code = code
        self.note = note
        self.info = info
    }
}

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String, fallback: String = "") -> String { self[key] as? String ?? fallback }
    func flag(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func strings(_ key: String) -> [String] { self[key] as? [String] ?? [] }
    func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var folded: String {
        precomposedStringWithCompatibilityMapping.lowercased(with: Locale(identifier: "en_US_POSIX"))
    }
    func checked(_ maxLength: Int, empty: Bool = false, multiline: Bool = false) throws -> String {
        guard count <= maxLength, !contains("\0"), multiline || !contains(where: \.isNewline),
            empty || !trimmed.isEmpty
        else {
            throw RingError("INVALID", "请检查输入内容，最多可填 \(maxLength) 个字符。")
        }
        return self
    }
}

enum Kind: String, CaseIterable {
    case task, capture, favorite, skill
    var folder: String {
        switch self {
        case .task: return "待办"
        case .capture: return "快速收录"
        case .favorite: return "收藏"
        case .skill: return "调度提示词"
        }
    }
}

struct Plan: Equatable {
    var mode = "task"
    var day: String
    var start = ""
    var endDay = ""
    var end = ""
    var zone = ""
    var startOffset = ""
    var endOffset = ""

    var json: Object {
        [
            "mode": mode, "day": day, "start": start, "endDay": endDay, "end": end,
            "zone": zone, "startOffset": startOffset, "endOffset": endOffset,
        ]
    }
    static func read(_ raw: Object) -> Plan {
        Plan(
            mode: raw.text("mode"), day: raw.text("day"), start: raw.text("start"),
            endDay: raw.text("endDay"), end: raw.text("end"), zone: raw.text("zone"),
            startOffset: raw.text("startOffset"), endOffset: raw.text("endOffset"))
    }
}

struct Entry {
    let id: String
    let kind: Kind
    var title: String
    var created: String
    var createdDay: String
    var body = ""
    var tags: [String] = []
    var aliases: [String] = []
    var source = ""
    var sourceID = ""
    var plan: Plan?
    var urgent = false
    var done = false
    var completed = ""
    var pinned = false
    var format = ""
    var order = Int.max
    var operation = ""
    var version = ""
    var file = ""
    var builtIn = false
    var brief: Object {
        var summary: Object = ["id": id, "kind": kind.rawValue, "title": title, "version": version]
        if kind == .skill {
            summary["builtIn"] = builtIn
            return summary
        }
        summary["created"] = created
        summary["createdDay"] = createdDay
        summary["tags"] = tags
        if let plan {
            summary["plan"] = plan.json
            summary["done"] = done
            summary["completed"] = completed
            summary["urgent"] = urgent
            summary["sourceID"] = sourceID
        }
        if kind == .favorite {
            summary["format"] = format
            summary["pinned"] = pinned
        }
        return summary
    }
    var detail: Object {
        var detail = brief
        if kind != .skill {
            detail["body"] = body
            detail["source"] = source
            detail["aliases"] = aliases
        }
        return detail
    }
}

func canonicalWeb(_ raw: String) throws -> String {
    guard var parts = URLComponents(string: raw.trimmed),
        let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
        let host = parts.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
        parts.user == nil, parts.password == nil, !raw.contains("\\"),
        !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw RingError("URL", "请输入完整的 http 或 https 网址，不要包含登录密码。") }
    parts.scheme = scheme
    parts.host = host.lowercased()
    if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) { parts.port = nil }
    if parts.path.isEmpty { parts.path = "/" }
    guard let url = parts.url else { throw RingError("URL", "无法识别这个地址。") }
    return url.absoluteString
}

func cleanList(_ raw: [String], tags: Bool) throws -> [String] {
    guard raw.count <= 32 else { throw RingError("LIMIT", "一条记录最多可设 32 个标签或别名。") }
    var seen = Set<String>()
    return try raw.compactMap { value in
        var text = value.trimmed
        if tags {
            if text.first == "#" || text.first == "＃" { text.removeFirst() }
            if text.lowercased().hasPrefix("quickring/") { text = String(text.dropFirst(10)) }
            guard !text.contains(where: \.isWhitespace), !text.contains("#"), !text.contains("＃") else {
                throw RingError("TAG", "标签内不能包含空白和 #。")
            }
        }
        guard !text.isEmpty, seen.insert(text.folded).inserted else { return nil }
        return try text.checked(80)
    }
}
