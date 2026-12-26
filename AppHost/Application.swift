import AppKit
import QuickRingCore
import WebKit

final class Application: NSObject, NSApplicationDelegate {
    private let testing: Bool
    private var service: LocalService!
    private var bridge: WebBridge!
    private var panel: RingPanel!
    private var orb: OrbPanel?
    private var status: NSStatusItem?
    private var meta = Object()
    private var timer: Timer?
    private var recapPanel: NSPanel?
    private var recapTimer: Timer?
    private var currentShortcut = ""
    private var conflictOnLaunch = false
    private var pendingEvent = "show"
    private var quitApproved = false
    private var ready = false
    private var startupFailure = false
    private var opening: URL?
    private var hasSetUp = false
    private var hasScheduled = false

    init(testing: Bool) { self.testing = testing }
    private var prefs: Object { meta.group("prefs") }
    private var counts: Object { meta.group("badge") }
    private var pending: Int { counts["pending"] as? Int ?? 0 }
    private var urgent: Int { counts["urgent"] as? Int ?? 0 }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let resources = Bundle.main.resourceURL,
            FileManager.default.fileExists(atPath: resources.appendingPathComponent("UI/index.html").path)
        else {
            failure(RingError("START", "请使用完整的 QuickRing.app 应用包。"))
            return
        }
        let fm = FileManager.default
        let base: URL
        if testing {
            base = fm.temporaryDirectory.appendingPathComponent(
                "QuickRing-Check-" + UUID().uuidString, isDirectory: true)
        } else {
            guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                failure(RingError("START", "无法打开本机应用支持目录。"))
                return
            }
            base = support.appendingPathComponent("QuickRing", isDirectory: true)
        }
        service = LocalService(
            base: base, skills: resources.appendingPathComponent("Skills", isDirectory: true), testing: testing)
        bridge = WebBridge(resources: resources, service: service, testing: testing)
        panel = bridge.makePanel()
        bridge.metaChanged = { [weak self] in self?.update($0) }
        bridge.loadError = { [weak self] error in self?.failure(error) }
        bridge.ready = { [weak self] in self?.didLoad() }
        bridge.close = { [weak self] in self?.hidePanel() }
        bridge.quit = { [weak self] in self?.approveQuit() }
        bridge.hotkey.action = { [weak self] in self?.toggle() }
        panel.onQuit = { [weak self] in self?.requestQuit() }
        panel.onFold = { [weak self] in self?.bridge.send("fold") }
        panel.onSettings = { [weak self] in self?.bridge.send("settings") }
        if !testing { prepareMenuAndOrb() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (testing ? 25 : 45)) { [weak self] in
            if let self, !self.ready { self.failure(RingError("TIMEOUT", "启动未完成，请检查本机存储。")) }
        }
        service.process(
            { _ in [:] },
            then: { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let e): self.failure(e)
                case .success(let answer):
                    self.update(answer.meta)
                    self.bridge.load()
                }
            })
    }
    private func didLoad() {
        ready = true
        if testing {
            if CommandLine.arguments.contains("--feishu-check") {
                Task { @MainActor [self] in
                    let connection = FeishuConnection()
                    do {
                        _ = try await connection.send(.dryRun)
                        print("Feishu v4 CREATE GET PATCH DELETE and instance_view dry-runs passed.")
                        if CommandLine.arguments.contains("--list-verified") {
                            let calendars = try await connection.calendars(signIn: false)
                            print("Verified Feishu writable calendars: \(calendars.count)")
                        }
                        finishCheck(0, "No event mutations.")
                    } catch { failure(error) }
                }
                return
            }
            if CommandLine.arguments.contains("--check-shortcut") {
                do {
                    try bridge.hotkey.change(to: "ctrlOptionQ")
                    try bridge.hotkey.change(to: "none")
                    print("Reserved and released the default global shortcut.")
                } catch {
                    finishCheck(
                        1, "Could not reserve the default shortcut; try a different combination in settings.")
                    return
                }
            }
            NativeCheck.run(web: panel.web) { [weak self] result in
                switch result {
                case .failure(let e): self?.failure(e)
                case .success(let note):
                    self?.service.process(
                        { engine in
                            try Clipboard.verify(engine)
                            return [:]
                        },
                        then: { result in
                            switch result {
                            case .success:
                                guard let self else { return }
                                let summary = note + " 12 private pasteboard checks passed."
                                if CommandLine.arguments.contains("--idle-check") {
                                    IdleCheck.run(self.panel.web) { measure in
                                        switch measure {
                                        case .success(let stats): self.finishCheck(0, summary + "\n" + stats)
                                        case .failure(let e): self.failure(e)
                                        }
                                    }
                                } else {
                                    self.finishCheck(0, summary)
                                }
                            case .failure(let e): self?.failure(e)
                            }
                        })
                }
            }
            return
        }
        show(pendingEvent)
        if !conflictOnLaunch {
            Task { @MainActor [weak self] in await self?.finishConnections() }
        }
        if conflictOnLaunch {
            conflictOnLaunch = false
            let alert = NSAlert()
            alert.messageText = "快捷键不可用"
            alert.informativeText = "可以通过菜单栏或悬浮球打开光圈，在偏好设置里更换组合。"
            alert.addButton(withTitle: "知道了")
            alert.beginSheetModal(for: panel) { [weak self] _ in
                Task { @MainActor in await self?.finishConnections() }
            }
        }
    }
    func application(_ sender: NSApplication, open urls: [URL]) {
        guard !testing, urls.count == 1, let url = urls.first, url.isFileURL, url.lastPathComponent == "QuickRing"
        else { return }
        opening = url
        if ready {
            show()
            Task { @MainActor [weak self] in await self?.finishConnections() }
        }
    }
    @MainActor private func finishConnections() async {
        guard !testing, !bridge.connections.busy else { return }
        let setup = !hasSetUp && CommandLine.arguments.contains("--connect-calendars")
        if !hasSetUp && CommandLine.arguments.contains("--connection-status") {
            let active = meta.field("space")
            let connected = meta.group("vault").enabled("connected")
            let permitted = meta.group("vault").enabled("needsAccess")
            print(
                "Restored workspace=\(active), bookmark=\(connected), needsAccess=\(permitted), shortcut=\(currentShortcut)"
            )
            fflush(stdout)
        }
        hasSetUp = true
        if let url = opening {
            opening = nil
            print("Checking dedicated folder grant.")
            fflush(stdout)
            do {
                let response = try await bridge.connections.handle(
                    ["op": "vault.pick"], window: panel, external: url)
                if !response.enabled("cancelled") {
                    let reply = try await service.answer(response)
                    update(reply.meta)
                    bridge.send("connected")
                    print("Obsidian vault: connected, skipped=\(reply.meta["skipped"] as? Int ?? 0)")
                } else {
                    print("Obsidian vault: cancelled")
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "连接 Obsidian 需要选择文件夹"
                alert.informativeText = (error as? RingError)?.note ?? "请在设置中选择仓库内的 QuickRing 目录。"
                print("Obsidian vault: " + ((error as? RingError)?.code ?? "ACCESS"))
                fflush(stdout)
                alert.addButton(withTitle: "知道了")
                _ = await alert.beginSheetModal(for: panel)
                bridge.send("settings")
            }
            fflush(stdout)
        }
        if setup {
            let facts = await bridge.connections.setup()
            for line in facts { print(line) }
            print("Read-only setup finished. No event mutations.")
            fflush(stdout)
            bridge.send("calendars")
        }
    }
    private func finishCheck(_ code: Int32, _ note: String) {
        if let service {
            service.dispose()
            if service.base.lastPathComponent.hasPrefix("QuickRing-Check-") {
                try? FileManager.default.removeItem(at: service.base)
            }
        }
        if code == 0 { print(note) } else { fputs("QuickRing native test failed: \(note)\n", stderr) }
        fflush(stdout)
        exit(code)
    }
    private func failure(_ e: Error) {
        if testing {
            finishCheck(1, String(describing: e))
            return
        }
        guard !startupFailure else { return }
        startupFailure = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "光圈无法启动"
        alert.informativeText = (e as? RingError)?.note ?? "请检查应用包与本机存储。原资料会保留。"
        alert.addButton(withTitle: "退出")
        alert.runModal()
        approveQuit()
    }
    private func prepareMenuAndOrb() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status = item
        if let b = item.button {
            b.image =
                NSImage(systemSymbolName: "circle.hexagongrid.circle", accessibilityDescription: "QuickRing 光圈")
                ?? NSImage(systemSymbolName: "circle.dotted", accessibilityDescription: "光圈")
            b.imagePosition = .imageLeading
            b.toolTip = "光圈 · 点击展开，右键显示菜单"
            b.target = self
            b.action = #selector(statusClicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let orb = OrbPanel()
        self.orb = orb
        orb.orb.activate = { [weak self] in self?.show() }
        orb.orb.menuRequest = { [weak self] in
            self?.menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        let center = NotificationCenter.default
        for event in [
            NSApplication.didChangeScreenParametersNotification, NSNotification.Name.NSSystemTimeZoneDidChange,
            NSNotification.Name.NSSystemClockDidChange, NSNotification.Name.NSCalendarDayChanged,
        ] {
            center.addObserver(self, selector: #selector(environmentChanged), name: event, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(environmentChanged), name: NSWorkspace.didWakeNotification, object: nil)
    }
    private func update(_ value: Object) {
        guard !testing else {
            meta = value
            return
        }
        let previous = meta
        meta = value
        if currentShortcut != prefs.field("hotkey") {
            currentShortcut = prefs.field("hotkey")
            do { try bridge.hotkey.change(to: currentShortcut) } catch {
                currentShortcut = "none"
                service.process(
                    { try $0.execute(["op": "prefs.set", "v": 1, "key": "hotkey", "value": "none"]) },
                    then: {
                        [weak self] response in
                        if let answer = try? response.get() { self?.update(answer.meta) }
                    })
                conflictOnLaunch = true
            }
        }
        let countChanged =
            previous.isEmpty || (previous.group("badge")["pending"] as? Int) != pending
            || (previous.group("badge")["urgent"] as? Int) != urgent
        if countChanged {
            orb?.orb.setCounts(pending: pending, urgent: urgent)
            status?.button?.title = pending > 0 ? (pending > 99 ? " 99+" : " \(pending)") : ""
            status?.button?.toolTip = "光圈 · 未完成 \(pending) 项，紧急 \(urgent) 项 · 右键显示菜单"
        }
        if pending == 0 || previous.field("space") != meta.field("space") || !prefs.enabled("recap") {
            dismissRecap()
        }
        if previous.group("prefs").enabled("showOrb") != prefs.enabled("showOrb"), ready { updateOrb() }
        if !hasScheduled || previous.group("prefs").field("recapTime") != prefs.field("recapTime")
            || previous.group("prefs").enabled("recap") != prefs.enabled("recap")
            || previous.field("space") != meta.field("space")
        {
            scheduleClock()
        }
    }
    private func updateOrb() {
        if ready && !panel.isVisible && prefs.enabled("showOrb") {
            orb?.stayVisible()
            orb?.orderFrontRegardless()
        } else {
            orb?.orderOut(nil)
        }
    }
    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        {
            menu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 4), in: sender)
        } else {
            toggle()
        }
    }
    private func menu() -> NSMenu {
        let menu = NSMenu(title: "光圈")
        func append(_ title: String, _ action: Selector, _ key: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
        }
        append((panel.isVisible ? "收起" : "展开") + "光圈   " + bridge.hotkey.label, #selector(toggle))
        append("快速收录", #selector(capture))
        append("收工回顾", #selector(review))
        menu.addItem(.separator())
        append(prefs.enabled("showOrb") ? "隐藏悬浮球" : "显示悬浮球", #selector(toggleOrb))
        append("偏好设置…", #selector(settings), ",")
        menu.addItem(.separator())
        append("退出光圈", #selector(requestQuit), "q")
        return menu
    }
    @objc private func capture() { show("capture") }
    @objc private func settings() { show("settings") }
    @objc private func review() {
        dismissRecap()
        show("review")
    }
    @objc private func toggle() {
        guard ready, panel.attachedSheet == nil else { return }
        if panel.isVisible && panel.isKeyWindow { bridge.send("fold") } else { show() }
    }
    @objc private func toggleOrb() {
        let show = !prefs.enabled("showOrb")
        service.process(
            { try $0.execute(["op": "prefs.set", "key": "showOrb", "value": show, "v": 1]) },
            then: {
                [weak self] result in
                if let answer = try? result.get() {
                    self?.update(answer.meta)
                    self?.bridge.send("refresh")
                }
            })
    }
    private func show(_ event: String = "show") {
        pendingEvent = event
        guard ready else { return }
        let wasVisible = panel.isVisible
        let target = event == "show" && wasVisible ? "focus" : event
        panel.present(on: NSScreen.current)
        orb?.orderOut(nil)
        if target != "show" {
            bridge.send(target)
            return
        }
        service.process(
            { engine in ["morning": try engine.markMorning()] },
            then: { [weak self] result in
                guard let self, self.panel.isVisible else { return }
                let answer = try? result.get()
                if let answer { self.update(answer.meta) }
                self.bridge.send(answer?.data.enabled("morning") == true ? "morning" : "show")
            })
    }
    private func hidePanel() {
        if prefs.enabled("showOrb") {
            panel.snapshotOrb { [weak self] image in if let image { self?.orb?.orb.snapshot = image } }
        }
        panel.orderOut(nil)
        updateOrb()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !testing { show() }
        return true
    }
    @objc private func requestQuit() {
        guard ready else {
            approveQuit()
            return
        }
        if !panel.isVisible {
            panel.present(on: NSScreen.current)
            orb?.orderOut(nil)
        }
        bridge.send("quit")
    }
    private func approveQuit() {
        quitApproved = true
        NSApp.terminate(nil)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitApproved || !ready || testing { return .terminateNow }
        // Outside Cmd-Q (e.g. the macOS logout panel), allow a pending database transaction to finish.
        service.dispose()
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        recapTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let status { NSStatusBar.system.removeStatusItem(status) }
        service?.dispose()
    }

    // Local-only wall-clock events. There is no background task queue or network worker.
    private func scheduleClock() {
        guard !testing else { return }
        hasScheduled = true
        timer?.invalidate()
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        guard var fire = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return }
        if prefs.enabled("recap") {
            let parts = prefs.field("recapTime").split(separator: ":").compactMap { Int($0) }
            if parts.count == 2,
                let time = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now),
                time > now
            {
                fire = min(time, fire)
            }
        }
        let timer = Timer(fire: fire.addingTimeInterval(0.4), interval: 0, repeats: false) { [weak self] _ in
            self?.clockChanged()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    @objc private func environmentChanged(_ notification: Notification) {
        if notification.name == NSApplication.didChangeScreenParametersNotification {
            orb?.stayVisible()
            if panel.isVisible { panel.align(to: panel.screen ?? NSScreen.current) }
        }
        clockChanged()
    }
    private func clockChanged() {
        scheduleClock()
        service.process(
            { engine in ["recap": try engine.recapDue()] },
            then: { [weak self] result in
                guard let self, let answer = try? result.get() else { return }
                self.update(answer.meta)
                if self.panel.isVisible { self.bridge.send("clock") }
                if answer.data.enabled("recap") { self.displayRecap() }
            })
    }
    private func displayRecap() {
        guard let area = NSScreen.current?.visibleFrame, pending > 0 else { return }
        dismissRecap()
        let frame = NSRect(x: area.maxX - 302, y: area.maxY - 82, width: 286, height: 62)
        let prompt = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        prompt.isReleasedWhenClosed = false
        prompt.hidesOnDeactivate = false
        prompt.isOpaque = false
        prompt.backgroundColor = .clear
        prompt.level = .floating
        prompt.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let material = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        material.material = .popover
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 17
        material.layer?.masksToBounds = true
        let caption = NSTextField(labelWithString: "光圈 · \(pending) 项未完成")
        caption.frame = NSRect(x: 17, y: 21, width: 142, height: 20)
        let action = NSButton(title: "收工回顾", target: self, action: #selector(review))
        action.frame = NSRect(x: 153, y: 14, width: 94, height: 34)
        let close = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "稍后")!, target: self,
            action: #selector(dismissRecap))
        close.isBordered = false
        close.frame = NSRect(x: 249, y: 19, width: 22, height: 24)
        for view in [caption, action, close] { material.addSubview(view) }
        prompt.contentView = material
        recapPanel = prompt
        prompt.orderFrontRegardless()
        recapTimer = Timer.scheduledTimer(withTimeInterval: 16, repeats: false) { [weak self] _ in
            self?.dismissRecap()
        }
    }
    @objc private func dismissRecap() {
        recapTimer?.invalidate()
        recapTimer = nil
        recapPanel?.orderOut(nil)
        recapPanel = nil
    }
}
