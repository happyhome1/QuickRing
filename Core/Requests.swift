import CoreFoundation
import Foundation

/// The browser can send only these command shapes. Reject malformed writes before applying defaults.
enum RequestRules {
    private static let invalid = RingError("DENIED", "指令或参数无效，未进行操作。")
    private static let common: Set<String> = ["v", "op", "space"]
    private static let baseFields: [String: Set<String>] = [
        "boot": [], "status": [], "ready": [], "close": [], "quit": [], "pick": [], "rescan": [],
        "space.choose": ["name"], "prefs.set": ["key", "value"], "draft.set": ["key", "value"],
        "day.shift": ["day", "days"], "task.default": ["day"],
        "task.preview": ["quick", "day", "plan", "startOffset", "endOffset", "moveTo", "duration"],
        "tasks": ["day", "review"], "list": ["scope", "query", "filter", "limit", "offset", "tags"],
        "detail": ["id", "visit"], "history.clear": ["id"], "folder": ["skills", "versions"],
        "vault.pick": [], "vault.unlink": [], "vault.note": ["id", "version"], "vault.refresh": [],
        "calendar.info": ["id", "version"], "calendar.connect": ["service"], "calendar.disconnect": ["service"],
        "calendar.select": ["service", "key"], "calendar.perform": ["id", "version", "key", "service", "action"],
        "copy": ["id", "version", "body"],
        "open": ["id", "version"], "trash": ["id", "version"], "restore": ["id", "version"],
    ]
    private static let dateFields: Set<String> = [
        "mode", "day", "start", "endDay", "end", "zone", "startOffset", "endOffset",
    ]

    private static func isBoolean(_ v: Any?) -> Bool {
        guard let n = v as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }
    private static func isInt(_ v: Any) -> Bool { v is Int && !isBoolean(v) }
    private static func saveFields(_ raw: Object) throws -> Set<String> {
        var fields: Set<String> = ["requestId", "kind", "action"]
        let action = raw.text("action")
        if action != "create" { fields.formUnion(["id", "version"]) }
        switch (raw.text("kind"), action) {
        case ("task", "done"), ("task", "urgent"), ("favorite", "pin"):
            guard isBoolean(raw["value"]) else { throw invalid }
            fields.insert("value")
        case ("task", "move"): fields.insert("to")
        case ("favorite", "merge"):
            guard raw["tags"] is [String] else { throw invalid }
            fields.insert("tags")
        case ("task", "edit"), ("task", "create"):
            fields.insert("tags")
            if action == "create" { fields.insert("sourceID") }
            if raw["quick"] != nil {
                fields.formUnion(["day", "quick", "urgent", "startOffset", "endOffset"])
            } else {
                guard raw["plan"] is Object, raw["title"] is String else { throw invalid }
                fields.formUnion(["plan", "title", "urgent"])
            }
        case ("capture", "edit"), ("capture", "create"):
            guard raw["body"] is String else { throw invalid }
            fields.formUnion(["body", "tags", "source"])
        case ("favorite", "edit"), ("favorite", "create"):
            guard ["网页", "文档"].contains(raw.text("format")), raw["title"] is String, raw["source"] is String else {
                throw invalid
            }
            fields.formUnion(["format", "title", "source", "tags", "aliases", "body"])
        default: throw invalid
        }
        return fields
    }
    static func validate(_ raw: Object) throws {
        let op = raw.text("op")
        guard let version = raw["v"], isInt(version), version as? Int == 1 else { throw invalid }
        let allowed = op == "save" ? try saveFields(raw) : baseFields[op]
        guard let allowed, Set(raw.keys).isSubset(of: allowed.union(common)) else { throw invalid }
        for (key, value) in raw {
            switch key {
            case "v": break
            case "plan":
                guard let fields = value as? Object, Set(fields.keys).isSubset(of: dateFields),
                    fields.values.allSatisfy({ $0 is String }), fields["mode"] != nil, fields["day"] != nil
                else { throw invalid }
            case "tags", "aliases": guard value is [String] else { throw invalid }
            case "review", "urgent", "skills", "versions", "visit": guard isBoolean(value) else { throw invalid }
            case "body" where op == "copy": guard isBoolean(value) else { throw invalid }
            case "value" where op == "save": guard isBoolean(value) else { throw invalid }
            case "value" where op == "prefs.set": guard isBoolean(value) || value is String else { throw invalid }
            case "days", "limit", "offset", "duration": guard isInt(value) else { throw invalid }
            default: guard value is String else { throw invalid }
            }
        }
        if op == "draft.set" && !(raw["value"] is String) { throw invalid }
        if op == "history.clear", raw["id"] != nil, raw.text("id").isEmpty { throw invalid }
    }
}
