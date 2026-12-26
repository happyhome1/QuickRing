import AppKit
import QuickRingCore
import WebKit

/// All page and native commands pass through this single, main-frame-only endpoint.
/// No script receives a path to the workspace or arbitrary read/write privileges.
final class WebBridge: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    typealias Reply = (Any?, String?) -> Void
    let index: URL
    let service: LocalService
    let testing: Bool
    let hotkey = HotKey()
    private let links = DocumentLinks()
    @MainActor lazy var connections = Connections(service)
    private let denied = RingError("DENIED", "这个操作在当前空间不可用。")
    weak var panel: RingPanel?
    var metaChanged: ((Object) -> Void)?
    var ready: (() -> Void)?
    var close: (() -> Void)?
    var quit: (() -> Void)?
    var loadError: ((Error) -> Void)?
    private var available = false
    private var loading = false
    private var rulesInstalled = false
    private var deferredEvent: String?

    init(resources: URL, service: LocalService, testing: Bool) {
        self.index = resources.appendingPathComponent("UI/index.html")
        self.service = service
        self.testing = testing
    }
    func makePanel() -> RingPanel {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.inactiveSchedulingPolicy = .throttle
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "quickRing")
        let panel = RingPanel(configuration: config)
        panel.web.navigationDelegate = self
        self.panel = panel
        return panel
    }
    func load() {
        guard !loading else { return }
        available = false
        loading = true
        if rulesInstalled {
            loadIndex()
            return
        }
        // This Mac's WebContent process requires the client entitlement even to display
        // local HTML. Deny network subresources independently of the page CSP.
        let rules = #"""
            [
                {"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},
                {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}
            ]
            """#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "QuickRingOffline1", encodedContentRuleList: rules
        ) { [weak self] list, error in
            guard let self else { return }
            guard let list else {
                self.loading = false
                self.loadError?(error ?? RingError("RULES", "无法启用本地请求限制。"))
                return
            }
            self.panel?.web.configuration.userContentController.add(list)
            self.rulesInstalled = true
            self.loadIndex()
        }
    }
    private func loadIndex() {
        panel?.web.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
    }
    private func trusted(_ url: URL?) -> Bool {
        guard let url, url.isFileURL, url.query == nil, url.fragment == nil else { return false }
        return url.standardizedFileURL.path == index.standardizedFileURL.path
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(trusted(action.request.url) && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError?(error)
    }
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) { loadError?(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        available = false
        loading = false
        if testing { loadError?(RingError("WEB", "WebKit 页面进程已停止。")) } else if panel?.isVisible == true { load() }
    }
    func send(_ event: String) {
        guard available, let web = panel?.web else {
            deferredEvent = event
            if panel?.web.isLoading == false { load() }
            return
        }
        web.callAsyncJavaScript(
            "await window.quickRingEvent(event)", arguments: ["event": event], in: nil, in: .page
        ) { _ in }
    }
    private func reply(_ completion: @escaping Reply, _ job: @escaping (LocalEngine) throws -> Object) {
        service.process(job) { [weak self] result in
            switch result {
            case .success(let answer):
                self?.metaChanged?(answer.meta)
                completion(answer.encoded, nil)
            case .failure(let e):
                completion(LocalProtocol.failure(e), nil)
            }
        }
    }
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping Reply
    ) {
        let fail: (Error) -> Void = { replyHandler(LocalProtocol.failure($0), nil) }
        do {
            guard message.name == "quickRing", message.frameInfo.isMainFrame, message.webView === panel?.web,
                trusted(message.frameInfo.request.url)
            else { throw denied }
            let raw = try LocalProtocol.decode(message.body)
            let op = raw.field("op")
            switch op {
            case "ready":
                available = true
                loading = false
                replyHandler(LocalProtocol.encode(["ok": true, "data": Object()]), nil)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let event = self.deferredEvent {
                        self.deferredEvent = nil
                        self.send(event)
                    } else {
                        self.ready?()
                    }
                }
            case "close", "quit":
                guard !testing else { throw denied }
                replyHandler(LocalProtocol.encode(["ok": true, "data": Object()]), nil)
                if op == "close" { close?() } else { quit?() }
            case "vault.pick", "vault.unlink", "vault.note", "calendar.connect", "calendar.select",
                "calendar.disconnect", "calendar.perform":
                guard !testing, let panel, panel.isKeyWindow else { throw denied }
                Task { @MainActor [self] in
                    do {
                        let data = try await connections.handle(raw, window: panel)
                        let answer = try await service.answer(data)
                        metaChanged?(answer.meta)
                        replyHandler(answer.encoded, nil)
                    } catch { fail(error) }
                }
            case "pick":
                guard !testing, let panel, panel.isKeyWindow, ["personal", "vault"].contains(raw.field("space"))
                else { throw denied }
                service.process(
                    { engine in
                        guard engine.info().field("space") == raw.field("space") else { throw self.denied }
                        return [:]
                    },
                    then: { [self] result in
                        if case .failure(let error) = result {
                            fail(error)
                            return
                        }
                        links.pick(on: panel) { [self] selected in
                            switch selected {
                            case .failure(let e): fail(e)
                            case .success(let path):
                                reply(replyHandler) { engine in
                                    guard engine.info().field("space") == raw.field("space") else {
                                        throw self.denied
                                    }
                                    if let path {
                                        engine.documentChosen(path)
                                        return ["path": path]
                                    }
                                    return [:]
                                }
                            }
                        }
                    })
            case "copy", "folder", "open":
                guard !testing, panel?.isKeyWindow == true else { throw denied }
                service.process(
                    { engine in
                        if op == "copy" { return ["content": try engine.clipboard(raw)] }
                        if op == "folder" { return ["folder": try engine.folder(raw)] }
                        guard ["personal", "vault"].contains(raw.field("space")) else { throw self.denied }
                        let (kind, address) = try engine.source(raw)
                        return ["format": kind, "source": address]
                    },
                    then: { [self] result in
                        do {
                            let answer = try result.get()
                            let success = { replyHandler(LocalProtocol.reply([:], info: answer.meta), nil) }
                            guard panel?.isKeyWindow == true else { throw denied }
                            if op == "copy" {
                                try Clipboard.write(answer.data.field("content"))
                            } else if op == "folder", let url = answer.data["folder"] as? URL {
                                guard NSWorkspace.shared.open(url) else { throw RingError("FOLDER", "无法打开本机目录。") }
                            } else if op == "open" {
                                links.open(format: answer.data.field("format"), source: answer.data.field("source"))
                                {
                                    result in
                                    if case .failure(let e) = result { fail(e) } else { success() }
                                }
                                return
                            } else {
                                throw denied
                            }
                            success()
                        } catch { fail(error) }
                    })
            case "prefs.set" where raw.field("key") == "hotkey" && !testing:
                let old = hotkey.selected
                try hotkey.change(to: raw.field("value"))
                service.process(
                    { try $0.execute(raw) },
                    then: { [self] result in
                        switch result {
                        case .failure(let e):
                            try? hotkey.change(to: old)
                            fail(e)
                        case .success(let answer):
                            metaChanged?(answer.meta)
                            replyHandler(answer.encoded, nil)
                        }
                    })
            default:
                reply(replyHandler) { try $0.execute(raw) }
            }
        } catch { fail(error) }
    }
}
