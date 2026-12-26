import AppKit
import CryptoKit
import QuickRingCore
import UniformTypeIdentifiers

/// Only single, explicitly picked documents can be opened. Neither markdown paths from
/// the renderer nor executable bundles are accepted. No content is imported or uploaded.
final class DocumentLinks {
    private let supported = Set([
        "txt", "md", "pdf", "rtf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "csv",
        "png", "jpg", "jpeg", "webp", "heic",
    ])
    private let missing = RingError("FILE", "无法访问此文档，请在编辑收藏时重新选择。")
    private func key(_ path: String) -> String {
        "link." + SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func check(_ url: URL) throws {
        guard url.isFileURL, supported.contains(url.pathExtension.lowercased()) else { throw missing }
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .isExecutableKey,
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true,
            values.isExecutable != true
        else { throw missing }
    }
    func pick(on window: NSWindow, completion: @escaping (Result<String?, Error>) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "选择要收藏的文档"
        panel.message = "只保存这个文件的引用，原文件会留在原处。"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = supported.compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [self] response in
            guard response == .OK, let url = panel.url else {
                completion(.success(nil))
                return
            }
            do {
                try check(url)
                let data = try url.bookmarkData(
                    options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(data, forKey: key(url.path))
                completion(.success(url.path))
            } catch { completion(.failure(missing)) }
        }
    }
    func open(format: String, source: String, completion: @escaping (Result<Void, Error>) -> Void) {
        if format == "网页" {
            guard let url = URL(string: source), let scheme = url.scheme, ["https", "http"].contains(scheme),
                url.host != nil, url.user == nil, url.password == nil, NSWorkspace.shared.open(url)
            else {
                completion(.failure(RingError("URL", "无法交给浏览器打开，请检查地址。")))
                return
            }
            completion(.success(()))
            return
        }
        var scoped: URL?
        do {
            guard format == "文档", let bookmark = UserDefaults.standard.data(forKey: key(source)) else {
                throw missing
            }
            var stale = false
            let url = try URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale, url.path == source, url.startAccessingSecurityScopedResource() else { throw missing }
            scoped = url
            try check(url)
            NSWorkspace.shared.open(url, configuration: .init()) { [self] _, error in
                url.stopAccessingSecurityScopedResource()
                DispatchQueue.main.async { completion(error == nil ? .success(()) : .failure(self.missing)) }
            }
        } catch {
            scoped?.stopAccessingSecurityScopedResource()
            completion(.failure(missing))
        }
    }
}
