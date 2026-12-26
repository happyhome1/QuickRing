import Darwin
import Foundation

/// A grant is scoped to the dedicated QuickRing child, never to the entire Obsidian vault.
public struct VaultRoot {
    public let url: URL
    public let id: String
    public let label: String
    private let inode: ino_t
    private let device: dev_t
    private var folders = [Kind: ino_t]()
    private static let invalid = RingError("VAULT", "请选择仓库里的 QuickRing 文件夹，不能使用替身、符号链接或整个仓库。")
    private static let lost = RingError("VAULT_MISSING", "已连接的目录已移动、被替换或暂不可用。写入已暂停，请重新选择。")
    public init(_ url: URL) throws {
        guard url.isFileURL, url.lastPathComponent == "QuickRing", !url.pathComponents.contains(".."),
            !url.pathComponents.contains("."), url.host == nil || url.host == "" || url.host == "localhost"
        else { throw Self.invalid }
        try LocalFiles.directory(url)
        let resources = try url.resourceValues(forKeys: [.isAliasFileKey, .isPackageKey, .volumeUUIDStringKey])
        guard resources.isAliasFile != true, resources.isPackage != true else { throw Self.invalid }
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw Self.invalid }
        self.url = url
        self.inode = st.st_ino
        self.device = st.st_dev
        self.id = CalendarTarget.digest(resources.volumeUUIDString ?? String(st.st_dev), String(st.st_ino))
        self.label = url.deletingLastPathComponent().lastPathComponent
        try verify(requireChildren: false)
        for kind in Kind.allCases {
            var child = stat()
            if lstat(url.appendingPathComponent(kind.folder).path, &child) == 0 { folders[kind] = child.st_ino }
        }
    }
    public func verify(requireChildren: Bool = true) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_dev == device, st.st_ino == inode
        else { throw Self.lost }
        for kind in Kind.allCases {
            let path = url.appendingPathComponent(kind.folder, isDirectory: true)
            var s = stat()
            if lstat(path.path, &s) != 0 {
                if errno == ENOENT && !requireChildren && folders[kind] == nil { continue }
                throw Self.lost
            }
            guard s.st_mode & S_IFMT == S_IFDIR, s.st_dev == device else { throw Self.invalid }
            if let old = folders[kind], s.st_ino != old { throw Self.lost }
        }
    }
    public func overview() throws -> Object {
        try verify(requireChildren: false)
        var missing = [String]()
        var valid = 0
        var skipped = 0
        var other = 0
        var found = Set<String>()
        var repeated = Set<String>()
        let fm = FileManager.default
        let clock = TimeRules(zone: .current, now: Date())
        for kind in Kind.allCases {
            let dir = url.appendingPathComponent(kind.folder, isDirectory: true)
            if !fm.fileExists(atPath: dir.path) {
                missing.append(kind.folder)
                continue
            }
            for file in try fm.contentsOfDirectory(atPath: dir.path) where !file.hasPrefix(".") {
                guard file.lowercased().hasSuffix(".md") else {
                    other += 1
                    continue
                }
                do {
                    let data = try LocalFiles.readOnly(dir.appendingPathComponent(file))
                    let item = try Self.entry(data, kind: kind, file: file, clock: clock)
                    guard found.insert(item.id).inserted else {
                        if repeated.insert(item.id).inserted {
                            valid -= 1
                            skipped += 1
                        }
                        skipped += 1
                        continue
                    }
                    valid += 1
                } catch { skipped += 1 }
            }
        }
        return ["missing": missing, "valid": valid, "skipped": skipped, "other": other]
    }
    func setup() throws {
        try verify(requireChildren: false)
        for kind in Kind.allCases {
            let dir = url.appendingPathComponent(kind.folder, isDirectory: true)
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
        }
        try verify()
    }
    static func entry(_ data: Data, kind: Kind, file: String, clock: TimeRules) throws -> Entry {
        if kind == .skill { return try Markdown.skill(data, file: file) }
        return try VaultDocument(data).read(kind: kind, file: file, clock: clock)
    }
    func coordinate<T>(_ url: URL, _ work: () throws -> T) throws -> T {
        try verify()
        var failure: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &failure) { actual in
            result = Result {
                try self.verify()
                guard actual.standardizedFileURL.path == url.standardizedFileURL.path else { throw Self.lost }
                return try work()
            }
        }
        guard failure == nil, let result else { throw RingError("COORDINATE", "暂时不能协调写入。请等 Obsidian 保存后重试。") }
        return try result.get()
    }
}
