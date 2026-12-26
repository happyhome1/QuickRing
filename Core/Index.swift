import Foundation
import SQLite3

/// Used from a single serial queue. Only the search table is rebuildable.
final class LocalIndex {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let failure = RingError("INDEX", "本机索引暂不可用。请检查可用空间并重新打开光圈。")

    init(_ path: URL) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_NOFOLLOW
        // Foundation contracts /private/var back to the /var symlink. SQLite NOFOLLOW needs the true path.
        guard let directory = realpath(path.deletingLastPathComponent().path, nil) else { throw Self.failure }
        defer { free(directory) }
        let absolute = String(cString: directory) + "/" + path.lastPathComponent
        guard sqlite3_open_v2(absolute, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw Self.failure
        }
        sqlite3_busy_timeout(db, 2000)
        try sql("PRAGMA journal_mode = WAL")
        try sql("PRAGMA synchronous = FULL")
        try sql("PRAGMA secure_delete = ON")
        try sql("CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY,value TEXT NOT NULL)")
        try sql(
            "CREATE TABLE IF NOT EXISTS history (seq INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE NOT NULL,viewed TEXT NOT NULL)"
        )
        try sql(
            """
            CREATE TABLE IF NOT EXISTS search(
              id TEXT PRIMARY KEY, title TEXT NOT NULL, aliases TEXT NOT NULL, tags TEXT NOT NULL,
              memo TEXT NOT NULL, source TEXT NOT NULL, format TEXT NOT NULL, pin TEXT NOT NULL, created TEXT NOT NULL
            )
            """)
    }
    deinit { sqlite3_close(db) }

    @discardableResult
    private func sql(_ query: String, _ bindings: [String] = []) throws -> [[String]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { throw Self.failure }
        defer { sqlite3_finalize(stmt) }
        for (i, text) in bindings.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(i + 1), text, -1, transient) == SQLITE_OK else {
                throw Self.failure
            }
        }
        var out = [[String]]()
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return out }
            guard step == SQLITE_ROW else { throw Self.failure }
            out.append(
                (0..<sqlite3_column_count(stmt)).map {
                    sqlite3_column_text(stmt, $0).map { String(cString: $0) } ?? ""
                })
        }
    }
    private func transaction(_ execute: () throws -> Void) throws {
        try sql("BEGIN IMMEDIATE")
        do {
            try execute()
            try sql("COMMIT")
        } catch {
            _ = try? sql("ROLLBACK")
            throw error
        }
    }
    func value(_ key: String) throws -> String {
        try sql("SELECT value FROM kv WHERE key=?", [key]).first?.first ?? ""
    }
    func set(_ key: String, _ value: String) throws {
        if value.isEmpty {
            try sql("DELETE FROM kv WHERE key=?", [key])
        } else {
            try sql("INSERT OR REPLACE INTO kv(key,value) VALUES (?,?)", [key, value])
        }
    }
    func chooseSpace(_ name: String, externalID: String? = nil) throws {
        try transaction {
            if name != "vault" { try set("space", name) }
            try set("vault.active", externalID ?? "")
        }
    }
    func drafts() throws -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: try sql("SELECT key,value FROM kv WHERE key LIKE 'draft.%'").map {
                (String($0[0].dropFirst(6)), $0[1])
            })
    }
    func recordVisit(_ id: String, _ stamp: String) throws {
        try transaction {
            try sql("INSERT OR REPLACE INTO history(id,viewed) VALUES (?,?)", [id, stamp])
            try sql("DELETE FROM history WHERE seq NOT IN (SELECT seq FROM history ORDER BY seq DESC LIMIT 20)")
        }
    }
    func clearHistory(id: String = "") throws {
        if id.isEmpty { try sql("DELETE FROM history") } else { try sql("DELETE FROM history WHERE id=?", [id]) }
    }
    func index(_ entry: Entry) throws {
        guard entry.kind == .favorite else { return }
        try sql(
            """
            INSERT OR REPLACE INTO search(id,title,aliases,tags,memo,source,format,pin,created)
            VALUES(?,?,?,?,?,?,?,?,?)
            """,
            [
                entry.id, entry.title.folded, entry.aliases.joined(separator: "\n").folded,
                "\n" + entry.tags.joined(separator: "\n").folded + "\n", entry.body.folded,
                entry.source.folded, entry.format, entry.pinned ? "1" : "0", entry.created,
            ])
    }
    func remove(_ id: String) throws {
        try transaction {
            try sql("DELETE FROM search WHERE id=?", [id])
            try clearHistory(id: id)
        }
    }
    func rebuild(_ entries: [String: Entry]) throws {
        try transaction {
            try sql("DELETE FROM search")
            for entry in entries.values where entry.kind == .favorite { try index(entry) }
        }
    }

    /// instr works for one- and two-character CJK terms. All query text is bound as data.
    func matches(terms: String, filter: String, tags: [String], recent: Bool) throws -> [String] {
        var constraints = [String]()
        var scores = [String]()
        var values = [String]()
        let tokens = terms.folded.split(whereSeparator: \.isWhitespace)
        guard tokens.count + tags.count <= 32, terms.count <= 400 else {
            throw RingError("SEARCH", "搜索条件过多，请减少关键词。")
        }
        var tagSet = Set(tags.map(\.folded))
        for token in tokens {
            if token.hasPrefix("#") {
                var tag = String(token.dropFirst())
                if tag.hasPrefix("quickring/") { tag = String(tag.dropFirst(10)) }
                if !tag.isEmpty { tagSet.insert(tag) }
            } else {
                values.append(String(token))
                let v = "?\(values.count)"
                let fields = ["title", "aliases", "tags", "memo", "source"]
                let clauses = fields.map { "instr(\($0),\(v))>0" }
                constraints.append("(" + clauses.joined(separator: " OR ") + ")")
                let weights = clauses.enumerated().map { "WHEN \($0.element) THEN \(8 - $0.offset)" }
                scores.append("(CASE WHEN title=\(v) THEN 12 " + weights.joined(separator: " ") + " ELSE 0 END)")
            }
        }
        for tag in tagSet.sorted() {
            values.append("\n" + tag + "\n")
            constraints.append("instr(tags,?\(values.count))>0")
        }
        switch filter {
        case "pinned": constraints.append("pin='1'")
        case "web": constraints.append("format='网页'")
        case "file": constraints.append("format='文档'")
        default: break
        }
        var query = "SELECT search.id, " + (scores.isEmpty ? "0" : scores.joined(separator: "+"))
        query += " AS score FROM search " + (recent ? "JOIN history USING(id) " : "")
        query += (constraints.isEmpty ? "" : "WHERE " + constraints.joined(separator: " AND "))
        query += " ORDER BY " + (recent ? "seq DESC" : "score DESC, pin DESC, created DESC, search.id ASC")
        return try sql(query, values).map { $0[0] }
    }
}
