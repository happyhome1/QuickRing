import AppKit
import QuickRingCore

final class FeishuConnection {
    private var channel: NSXPCConnection?
    private let lock = NSLock()
    private func connect() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let channel { return channel }
        let link = NSXPCConnection(serviceName: FeishuRequest.service)
        link.remoteObjectInterface = NSXPCInterface(with: FeishuRPC.self)
        link.setCodeSigningRequirement("identifier \"local.quickring.desktop.Feishu\"")
        link.invalidationHandler = { [weak self, weak link] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            if self.channel === link { self.channel = nil }
        }
        link.resume()
        channel = link
        return link
    }
    deinit { channel?.invalidate() }
    func send(_ op: FeishuRequest.Operation, job: CalendarJob? = nil) async throws -> FeishuResponse {
        let body = try JSONEncoder().encode(FeishuRequest(op, job: job))
        let link = connect()
        let unreachable = RingError("FEISHU_SERVICE", "无法连接本机飞书服务，请重新打开完整应用。")
        return try await withCheckedThrowingContinuation { continuation in
            let proxy = link.remoteObjectProxyWithErrorHandler { _ in
                continuation.resume(throwing: op == .apply ? CalendarJob.uncertain : unreachable)
            }
            guard let rpc = proxy as? FeishuRPC else {
                continuation.resume(throwing: unreachable)
                return
            }
            rpc.request(body) { data in
                do {
                    let result = try JSONDecoder().decode(FeishuResponse.self, from: data)
                    if let code = result.code { throw RingError(code, result.message ?? "飞书请求失败。") }
                    continuation.resume(returning: result)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    func calendars(signIn: Bool) async throws -> [CalendarTarget] {
        do { return try await send(.list).calendars ?? [] } catch let failure as RingError
            where failure.code == "FEISHU_LOGIN" && signIn
        {
            let ticket = try await send(.authorize)
            guard let value = ticket.verificationURL, let url = URL(string: value), url.scheme == "https",
                url.host == "accounts.feishu.cn",
                await MainActor.run(body: { NSWorkspace.shared.open(url) })
            else {
                throw RingError("FEISHU_LOGIN", "未能打开飞书授权页。")
            }
            return try await send(.waitForAuthorization).calendars ?? []
        }
    }
}
