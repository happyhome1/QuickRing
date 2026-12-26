import Foundation
import QuickRingCore
import Security

public final class LarkCalendar {
    // Only the host constructs the adapter. Tests use an in-memory transport with no process or network.
    public typealias Transport = ([String], Object?) throws -> Object
    private let transport: Transport?
    public init(transport: Transport? = nil) { self.transport = transport }
    private func official(_ file: URL) -> Bool {
        var requirement: SecRequirement?
        var code: SecStaticCode?
        let policy =
            #"anchor apple generic and identifier "lark-cli" and certificate leaf[subject.OU] = "JBRN9C6V7T""#
        guard SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess,
            let requirement,
            SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code
        else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
    private let login = RingError("FEISHU_LOGIN", "飞书个人授权已过期或缺少日历权限，请登录飞书。")
    private let missing = RingError("FEISHU_CLI", "未找到可用的官方 lark-cli。请安装并配置个人飞书应用。")
    private let scopes = [
        "calendar:calendar:read", "calendar:calendar.event:read", "calendar:calendar.event:create",
        "calendar:calendar.event:update", "calendar:calendar.event:delete", "offline_access",
    ]
    private var deviceCode: String?
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var userID = ""
    private func executable() throws -> URL {
        for file in [
            home.appendingPathComponent(".local/bin/lark-cli").path, "/opt/homebrew/bin/lark-cli",
            "/usr/local/bin/lark-cli",
        ] {
            let path = URL(fileURLWithPath: file).resolvingSymlinksInPath()
            var st = stat()
            if stat(path.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() || st.st_uid == 0,
                st.st_mode & 0o022 == 0, FileManager.default.isExecutableFile(atPath: path.path), official(path)
            {
                return path
            }
        }
        throw missing
    }
    private func run(_ args: [String], payload: Object? = nil, timeout: Double = 28) throws -> Object {
        if let transport { return try transport(args, payload) }
        let process = Process()
        let output = Pipe()
        let input = Pipe()
        process.executableURL = try executable()
        process.currentDirectoryURL = home
        process.arguments = args + ["--json"]
        process.environment = [
            "HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "LANG": "en_US.UTF-8", "NO_COLOR": "1",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw missing }
        let cancel = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: cancel)
        defer { cancel.cancel() }
        if let payload {
            do {
                try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
            } catch {
                if process.isRunning { process.terminate() }
                throw CalendarJob.uncertain
            }
        }
        try? input.fileHandleForWriting.close()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, bytes.count < 10_000_000,
            let object = try? JSONSerialization.jsonObject(with: bytes) as? Object, object["ok"] as? Bool != false
        else {
            if process.terminationStatus == 3 { throw login }
            throw CalendarJob.offline
        }
        if let identity = object["identity"] as? String, args.first == "calendar", identity != "user" {
            throw login
        }
        return object["data"] as? Object ?? object
    }
    public func startAuthorization() throws -> String {
        let result = try run(["auth", "login", "--no-wait", "--scope", scopes.joined(separator: " ")])
        guard let link = result["verification_url"] as? String, let url = URL(string: link),
            url.scheme == "https", url.host == "accounts.feishu.cn", url.user == nil,
            let code = result["device_code"] as? String, !code.isEmpty
        else { throw login }
        deviceCode = code
        return link
    }
    public func finishAuthorization() throws {
        guard let code = deviceCode else { throw login }
        deviceCode = nil
        _ = try run(["auth", "login", "--device-code", code], timeout: 650)
    }
    public func list() throws -> [CalendarTarget] {
        let status = try run(["auth", "status"])
        guard let identities = status["identities"] as? Object, let user = identities["user"] as? Object,
            user["available"] as? Bool == true, let uid = user["openId"] as? String, !uid.isEmpty,
            let app = status["appId"] as? String, status["brand"] as? String == "feishu"
        else { throw login }
        let scope = Set(
            (user["scope"] as? String ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(
                String.init))
        guard Set(scopes.dropLast()).isSubset(of: scope) else { throw login }
        let account = CalendarTarget.digest(app, uid)
        userID = uid
        var result = [CalendarTarget]()
        var cursor = ""
        repeat {
            let page = try run(
                ["calendar", "calendars", "list", "--as", "user", "--page-size", "500"]
                    + (cursor.isEmpty ? [] : ["--page-token", cursor]))
            guard let items = page["calendar_list"] as? [Object] else { throw CalendarJob.offline }
            for item in items {
                guard let id = item["calendar_id"] as? String, !id.isEmpty, item["is_deleted"] as? Bool != true,
                    ["writer", "owner"].contains(item["role"] as? String ?? ""),
                    item["is_third_party"] as? Bool != true
                else { continue }
                let label = (item["summary"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "飞书主日历"
                result.append(
                    CalendarTarget(
                        .feishu, account: account, id: id, label: label,
                        accountLabel: user["userName"] as? String ?? "飞书个人账号"))
            }
            let next = page["page_token"] as? String ?? ""
            cursor = page["has_more"] as? Bool == true && next != cursor ? next : ""
        } while !cursor.isEmpty && result.count < 5000
        return result
    }
    // Deliberately use the raw v4 event methods: no attendee expansion, reminders or conference generation.
    private func call(_ op: String, _ job: CalendarJob, dry: Bool = false) throws -> Object {
        var args = ["calendar", "events", op, "--as", "user", "--calendar-id", job.destination.id]
        if op == "create" {
            args += ["--idempotency-key", job.marker]
        } else {
            guard let id = job.receipt?.id, !id.isEmpty else { throw CalendarJob.changed }
            args += ["--event-id", id]
        }
        if op == "delete" {
            args += ["--need-notification", "false"]
        } else {
            args += ["--user-id-type", "open_id"]
        }
        if dry { args += ["--dry-run"] }
        if op == "get" { args += ["--need-attendee", "--max-attendee-num", "100"] }
        if op == "create" || op == "patch" {
            var fields = job.event.feishuFields(creating: op == "create")
            if op == "create" { fields["source"] = job.feishuMarker }
            return try run(args + ["--data", "-"], payload: fields)
        }
        return try run(args)
    }
    private func receipt(_ item: Object, job: CalendarJob, expected: CalendarEvent) throws -> RemoteReceipt {
        guard let id = item["event_id"] as? String, !id.isEmpty, job.receipt?.id == nil || id == job.receipt?.id,
            expected.matchesFeishu(item), item["status"] as? String != "cancelled",
            (item["recurrence"] as? String ?? "").isEmpty,
            item["is_exception"] as? Bool != true, (item["recurring_event_id"] as? String ?? "").isEmpty,
            item["has_more_attendee"] as? Bool != true
        else { throw CalendarJob.changed }
        let owner = (item["event_organizer"] as? Object)?["user_id"] as? String ?? ""
        let calendar = item["organizer_calendar_id"] as? String ?? ""
        guard !owner.isEmpty ? owner == userID : calendar == job.destination.id else { throw CalendarJob.changed }
        if let guests = item["attendees"] as? [Object],
            guests.contains(where: { ($0["user_id"] as? String) != userID })
        {
            throw CalendarJob.changed
        }
        // An externally edited event may now contain private notes, guests or a meeting.
        let place = item["location"] as? Object ?? [:]
        let video = (item["vchat"] as? Object)?["vc_type"] as? String ?? ""
        guard (item["description"] as? String ?? "").isEmpty,
            (item["attachments"] as? [Object] ?? []).isEmpty,
            (place["name"] as? String ?? "").isEmpty, (place["address"] as? String ?? "").isEmpty,
            video.isEmpty || video == "no_meeting"
        else { throw CalendarJob.changed }
        let revision = CalendarTarget.digest(
            id, calendar, expected.title, expected.period, item["create_time"] as? String ?? "")
        return RemoteReceipt(id: id, revision: revision)
    }
    private func recoverCreation(_ job: CalendarJob) throws -> RemoteReceipt {
        // Only an explicit read-only check can reach this path. The title alone is never proof of ownership.
        guard job.action == .check, job.pending == .create else { throw CalendarJob.uncertain }
        let start: Int64
        let end: Int64
        if let seconds = job.event.start {
            start = seconds - 60
            end = seconds + 60
        } else {
            guard let utc = ISO8601DateFormatter().date(from: job.event.day + "T00:00:00Z") else {
                throw CalendarJob.changed
            }
            let middle = Int64(utc.timeIntervalSince1970)
            start = middle - 14 * 3600
            end = middle + 14 * 3600
        }
        let result = try run([
            "calendar", "events", "instance_view", "--as", "user", "--calendar-id", job.destination.id,
            "--user-id-type", "open_id", "--start-time", String(start), "--end-time", String(end),
        ])
        let candidates = (result["items"] as? [Object] ?? []).filter { job.event.matchesFeishu($0) }
        guard candidates.count == 1, let id = candidates.first?["event_id"] as? String, !id.isEmpty else {
            throw CalendarJob.uncertain
        }
        let owned = CalendarJob(
            destination: job.destination, action: .check, marker: job.marker, event: job.event,
            receipt: RemoteReceipt(id: id, revision: ""), pending: .create)
        let read = try call("get", owned)
        guard let item = read["event"] as? Object, item["source"] as? String == job.feishuMarker else {
            throw CalendarJob.uncertain
        }
        return try receipt(item, job: owned, expected: job.event)
    }
    public func apply(_ job: CalendarJob) throws -> RemoteReceipt? {
        try job.validate(for: .feishu)
        guard try list().contains(job.destination) else { throw CalendarJob.accountChanged }
        if job.action != .create {
            guard job.receipt != nil else { return try recoverCreation(job) }
            let current = try call("get", job)
            guard let item = current["event"] as? Object else { throw CalendarJob.changed }
            if job.action == .check {
                if job.pending == .remove { throw CalendarJob.uncertain }
                return try receipt(item, job: job, expected: job.event)
            }
            guard let previous = job.previous, try receipt(item, job: job, expected: previous) == job.receipt else {
                throw CalendarJob.changed
            }
        }
        do {
            if job.action == .remove {
                _ = try call("delete", job)
                return nil
            }
            let result = try call(job.action == .create ? "create" : "patch", job)
            guard let saved = result["event"] as? Object else { throw CalendarJob.uncertain }
            return try receipt(saved, job: job, expected: job.event)
        } catch { throw CalendarJob.uncertain }
    }
    public func verifyShapes() throws {
        let target = CalendarTarget(
            .feishu, account: "test", id: "dry-run-calendar", label: "Test", accountLabel: "Test")
        let event = try CalendarEvent(title: "本机格式校验", day: "2027-01-02", endDay: "2027-01-02")
        let marker = UUID().uuidString.lowercased()
        let lookup = try run([
            "calendar", "events", "instance_view", "--as", "user", "--calendar-id", target.id, "--user-id-type",
            "open_id", "--start-time", "1800000000", "--end-time", "1800000120", "--dry-run",
        ])
        guard (lookup["api"] as? [Object])?.first?["method"] as? String == "GET" else { throw CalendarJob.changed }
        for verb in ["create", "get", "patch", "delete"] {
            let job = CalendarJob(
                destination: target, action: .create, marker: marker, event: event,
                receipt: RemoteReceipt(id: "dry-run-event", revision: "test"))
            let reply = try call(verb, job, dry: true)
            guard let api = reply["api"] as? [Object], let method = api.first?["method"] as? String,
                method == ["create": "POST", "patch": "PATCH", "get": "GET", "delete": "DELETE"][verb]
            else { throw RingError("CLI_SHAPE", "飞书 CLI 请求格式需要检查。") }
        }
    }
}
