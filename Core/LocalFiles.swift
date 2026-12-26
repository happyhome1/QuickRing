import Darwin
import Foundation

/// An external root can only be supplied by native code holding a dedicated directory grant.
/// Drafts, search data, trash and earlier versions always stay in Application Support.
final class LocalFiles {
    let root: URL
    let removed: URL
    let base: URL
    private let fm = FileManager.default
    let vault: VaultRoot?
    let versions: URL
    private let skills: URL
    private static let maximum = 2 * 1024 * 1024
    private static let conflict = RingError("CONFLICT", "文件已被修改或移走。草稿仍在，请重新检查本地资料。")
    private static let denied = RingError("DENIED", "不能使用链接、无权限路径或异常文件。")

    init(base: URL, skills: URL, vault: VaultRoot? = nil) throws {
        self.base = base
        self.vault = vault
        self.skills = skills
        self.versions = base.appendingPathComponent("Versions", isDirectory: true)
        self.root = vault?.url ?? base.appendingPathComponent("QuickRing", isDirectory: true)
        self.removed = base.appendingPathComponent("RecentlyRemoved", isDirectory: true)
        try vault?.verify()
        try Self.create(base)
        try Self.create(removed)
        if vault == nil { try Self.create(root) } else { try Self.create(versions) }
        for k in Kind.allCases {
            if vault == nil { try Self.create(folder(k)) }
            if k != .skill { try Self.create(folder(k, trash: true)) }
        }
        guard vault == nil else { return }
        let marker = base.appendingPathComponent(".starter-installed")
        if !fm.fileExists(atPath: marker.path) {
            let entries = try fm.contentsOfDirectory(at: skills, includingPropertiesForKeys: nil).filter {
                $0.pathExtension == "md"
            }
            guard entries.count == 12 else { throw RingError("RESOURCES", "内置提示词缺失，请重新打开完整的应用包。") }
            for src in entries {
                let dst = try safeURL(.skill, src.lastPathComponent)
                if !fm.fileExists(atPath: dst.path) {
                    let bytes = try Data(contentsOf: src)
                    _ = try Markdown.skill(bytes, file: src.lastPathComponent)
                    try bytes.write(to: dst, options: .withoutOverwriting)
                }
            }
            try Data("1".utf8).write(to: marker, options: .withoutOverwriting)
        }
    }
    static func create(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try directory(url)
    }
    static func directory(_ dir: URL) throws {
        let attrs = try dir.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard attrs.isSymbolicLink != true, attrs.isDirectory == true else { throw denied }
    }
    func folder(_ kind: Kind, trash: Bool = false) -> URL {
        (trash ? removed : root).appendingPathComponent(kind.folder, isDirectory: true)
    }
    func safeURL(_ kind: Kind, _ file: String, trash: Bool = false) throws -> URL {
        try vault?.verify()
        let dir = folder(kind, trash: trash)
        try Self.directory(base)
        try Self.directory(trash ? removed : root)
        try Self.directory(dir)
        guard (file as NSString).lastPathComponent == file, !file.hasPrefix("."),
            !file.contains("/"), !file.contains("\0"), file.lowercased().hasSuffix(".md")
        else { throw Self.denied }
        return dir.appendingPathComponent(file)
    }
    private func read(_ url: URL) throws -> Data { try Self.readOnly(url) }
    static func readOnly(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Self.conflict }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_size <= maximum else {
            throw Self.denied
        }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum, data.count == Int(st.st_size) else { throw Self.conflict }
        return data
    }
    func scan(clock: TimeRules, trash: Bool = false, skillsOnly: Bool = false) throws -> (
        items: [String: Entry], skipped: Int, skillsSkipped: Int
    ) {
        try vault?.verify()
        var items = [String: Entry]()
        var skipped = 0
        var duplicates = Set<String>()
        var skillsSkipped = 0
        for kind in Kind.allCases where (!trash || kind != .skill) && (!skillsOnly || kind == .skill) {
            let before = skipped
            let dir = folder(kind, trash: trash)
            try Self.directory(base)
            try Self.directory(trash ? removed : root)
            try Self.directory(dir)
            for file in try fm.contentsOfDirectory(atPath: dir.path)
            where file.lowercased().hasSuffix(".md") && !file.hasPrefix(".") {
                do {
                    let data = try read(safeURL(kind, file, trash: trash))
                    let item = try decode(data, kind: kind, file: file, clock: clock)
                    if items[item.id] != nil || duplicates.contains(item.id) {
                        if items.removeValue(forKey: item.id) != nil { skipped += 1 }
                        duplicates.insert(item.id)
                        skipped += 1
                    } else {
                        items[item.id] = item
                    }
                } catch { skipped += 1 }
            }
            if kind == .skill { skillsSkipped = skipped - before }
        }
        try vault?.verify()
        if vault != nil && !trash {
            // Reference resources in the signed bundle. Never install demos or built-ins in a vault.
            let names = try fm.contentsOfDirectory(atPath: skills.path)
            for name in names where name.hasSuffix(".md") {
                let file = skills.appendingPathComponent(name)
                var builtIn = try Markdown.skill(Data(contentsOf: file), file: name)
                if items[builtIn.id] == nil && !duplicates.contains(builtIn.id) {
                    builtIn.builtIn = true
                    items[builtIn.id] = builtIn
                }
            }
        }
        return (items, skipped, skillsSkipped)
    }
    private func decode(_ data: Data, kind: Kind, file: String, clock: TimeRules) throws -> Entry {
        if vault != nil { return try VaultRoot.entry(data, kind: kind, file: file, clock: clock) }
        return try Markdown.read(data, kind: kind, file: file, clock: clock)
    }

    func verifyCurrent(_ item: Entry) throws {
        let url = try safeURL(item.kind, item.file)
        guard try Markdown.version(read(url)) == item.version else { throw Self.conflict }
    }
    func bodyForSkill(_ item: Entry) throws -> String {
        guard item.kind == .skill else { throw Self.denied }
        let data =
            try item.builtIn
            ? Data(contentsOf: skills.appendingPathComponent(item.file)) : read(safeURL(.skill, item.file))
        guard Markdown.version(data) == item.version else { throw Self.conflict }
        _ = try Markdown.skill(data, file: item.file)
        return try Markdown.split(data).1
    }

    private func filename(_ item: Entry) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\[]#^|?*<>\"").union(.controlCharacters)
        let name = item.title.components(separatedBy: forbidden).joined(separator: " ").trimmingCharacters(
            in: CharacterSet(charactersIn: " ."))
        var stem = ""
        for c in name.prefix(32) {
            if stem.utf8.count + c.utf8.count > 110 { break }
            stem.append(c)
        }
        return (stem.isEmpty ? item.kind.folder : stem) + " - " + String(item.id.prefix(10)) + ".md"
    }
    func save(_ source: Entry, clock: TimeRules) throws -> Entry {
        var item = source
        let new = item.file.isEmpty
        guard item.kind != .skill, UUID(uuidString: item.id) != nil else { throw Self.denied }
        if new { item.file = filename(item) }
        let url = try safeURL(item.kind, item.file)
        if let vault {
            return try vault.coordinate(url) { try self.write(item, new: new, to: url, clock: clock) }
        }
        return try write(item, new: new, to: url, clock: clock)
    }
    private func write(_ item: Entry, new: Bool, to url: URL, clock: TimeRules) throws -> Entry {
        let bytes: Data
        if vault != nil && !new {
            let original = try read(url)
            guard Markdown.version(original) == item.version else { throw Self.conflict }
            let document = try VaultDocument(original)
            let prior = try document.read(kind: item.kind, file: item.file, clock: clock)
            bytes = try document.patched(from: prior, to: item)
            try Self.directory(versions)
        } else {
            bytes = try Markdown.encode(item)
        }
        guard bytes.count <= Self.maximum else { throw RingError("LIMIT", "文件过大，未覆盖原文件。") }
        let verified = try decode(bytes, kind: item.kind, file: item.file, clock: clock)
        guard verified.id == item.id, verified.operation == item.operation, verified.plan == item.plan,
            verified.title == item.title, verified.done == item.done
        else { throw Markdown.unreadable }
        // Stage before renaming so an interrupted creation cannot leave a short visible note.
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".write-" + UUID().uuidString)
        try bytes.write(to: tmp, options: .withoutOverwriting)
        var mayRemoveStaged = true
        defer { if mayRemoveStaged { try? fm.removeItem(at: tmp) } }
        let handle = try FileHandle(forWritingTo: tmp)
        try handle.synchronize()
        try handle.close()
        try vault?.verify()
        if new {
            guard renamex_np(tmp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                throw RingError("CREATE", "无法创建该文件。请检查磁盘空间和同名记录。")
            }
        } else {
            guard try Markdown.version(read(url)) == item.version else { throw Self.conflict }
            // RENAME_SWAP keeps the displaced bytes available even for an uncoordinated writer.
            guard renamex_np(tmp.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
                throw RingError("WRITE", "本地文件替换失败，已保留草稿。")
            }
            let raced = (try? Markdown.version(read(tmp))) != item.version
            if raced || vault != nil {
                mayRemoveStaged = false
                let folder = vault == nil ? base : versions
                let name = (raced ? "冲突副本-" : "原稿-") + item.id + "-" + UUID().uuidString + ".md"
                let rescue = folder.appendingPathComponent(name)
                // Retain the original inode on the same volume so a late writer does not lose its edits.
                do { try fm.moveItem(at: tmp, to: rescue) } catch {
                    throw RingError("RECOVERY", "先前的版本保留在同目录的 " + tmp.lastPathComponent + " 中。请检查本机空间并重新载入。")
                }
                if raced {
                    throw RingError("RECOVERY", "发现同时修改。已保留两个版本，请在设置中查看历史原稿，核对冲突副本。")
                }
            }
        }
        if vault != nil { try verifyCurrent(verified) }
        return verified
    }
    func move(_ item: Entry, restore: Bool) throws {
        guard item.kind != .skill else { throw Self.denied }
        let from = try safeURL(item.kind, item.file, trash: restore)
        let to = try safeURL(item.kind, item.file, trash: !restore)
        let move = {
            guard try Markdown.version(self.read(from)) == item.version else { throw Self.conflict }
            guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
                throw RingError("MOVE", "移动失败。请确认没有同名文件，且资料与回收目录在同一磁盘。")
            }
            if (try? Markdown.version(self.read(to))) != item.version {
                if renamex_np(to.path, from.path, UInt32(RENAME_EXCL)) != 0 {
                    throw RingError("RECOVERY", "同时修改，文件已保留在目标目录。请重新载入。")
                }
                throw Self.conflict
            }
        }
        if let vault { try vault.coordinate(restore ? to : from, move) } else { try move() }
    }
}
