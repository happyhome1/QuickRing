import AppKit
import QuickRingCore

/// All scoped URL lifetimes belong to LocalService's serial records queue.
final class VaultAccess {
    private static let bookmarkKey = "QuickRing.dedicatedVault"
    private let defaults = UserDefaults.standard
    private var access: URL?
    private let failed = RingError("BOOKMARK", "没有取得持久目录权限。请用「选择目录」重新选择仓库中的 QuickRing 文件夹。")
    private func bookmark(_ url: URL) throws -> Data {
        do {
            return try url.bookmarkData(
                options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch { throw failed }
    }
    private func resolve(_ bookmark: Data, expectedID: String) throws -> (VaultRoot, Data) {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.startAccessingSecurityScopedResource() else { throw failed }
        do {
            let root = try VaultRoot(url)
            guard root.id == expectedID else { throw failed }
            return (root, try stale ? self.bookmark(url) : bookmark)
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }
    }
    private func keep(_ grant: (VaultRoot, Data)) {
        access?.stopAccessingSecurityScopedResource()
        access = grant.0.url
        defaults.set(["id": grant.0.id, "bookmark": grant.1], forKey: Self.bookmarkKey)
    }
    func restore(_ engine: LocalEngine) {
        guard let saved = defaults.dictionary(forKey: Self.bookmarkKey),
            let data = saved["bookmark"] as? Data, let id = saved["id"] as? String,
            let grant = try? resolve(data, expectedID: id)
        else { return }
        do {
            try engine.restoreVault(grant.0)
            keep(grant)
        } catch { grant.0.url.stopAccessingSecurityScopedResource() }
    }
    func connect(_ root: VaultRoot, create: Bool, engine: LocalEngine) throws -> Object {
        let grant = try resolve(bookmark(root.url), expectedID: root.id)
        do {
            try root.verify(requireChildren: !create)
            let result = try engine.attachVault(grant.0, createFolders: create)
            keep(grant)
            return result
        } catch {
            grant.0.url.stopAccessingSecurityScopedResource()
            throw error
        }
    }
    func unlink(_ engine: LocalEngine) throws -> Object {
        let result = try engine.detachVault()
        defaults.removeObject(forKey: Self.bookmarkKey)
        stop()
        return result
    }
    func stop() {
        access?.stopAccessingSecurityScopedResource()
        access = nil
    }
    @MainActor static func choose(_ window: NSWindow, initial: URL? = nil) async -> URL? {
        let picker = NSOpenPanel()
        picker.title = "连接 Obsidian"
        picker.prompt = "选择目录"
        picker.message = "只选择仓库下的 QuickRing 文件夹。可以在仓库中新建这个文件夹。"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.resolvesAliases = false
        picker.allowsMultipleSelection = false
        if let initial { picker.directoryURL = initial.deletingLastPathComponent() }
        return await picker.beginSheetModal(for: window) == .OK ? picker.url : nil
    }
    @MainActor static func openNote(_ file: URL) async throws {
        let invalid = RingError("OBSIDIAN", "未能在 Obsidian 打开这条笔记，请检查应用与仓库。")
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let path = file.path.addingPercentEncoding(withAllowedCharacters: unreserved),
            let uri = URL(string: "obsidian://open?path=" + path),
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian")
        else { throw invalid }
        do {
            _ = try await NSWorkspace.shared.open([uri], withApplicationAt: app, configuration: .init())
        } catch { throw invalid }
    }
}
