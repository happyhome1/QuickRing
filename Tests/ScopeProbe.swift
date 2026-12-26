import AppKit
import QuickRingCore

// Compiled only by scope-check.sh with a dedicated test bundle ID. Only temporary empty fixtures are eligible.
@main
final class ScopeProbe: NSObject, NSApplicationDelegate {
    var folder: URL?
    var phase = "launch"
    static func main() {
        let app = NSApplication.shared
        let probe = ScopeProbe()
        app.setActivationPolicy(.prohibited)
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }
    func application(_ sender: NSApplication, open urls: [URL]) {
        if urls.count == 1 { folder = urls.first }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            do {
                try exercise()
                print("PASS " + phase)
                fflush(stdout)
                exit(0)
            } catch {
                print("FAIL " + phase + " " + String(describing: error))
                fflush(stdout)
                exit(1)
            }
        }
    }
    func exercise() throws {
        let fm = FileManager.default
        let failed = RingError("SCOPE", "test could not verify the persisted grant")
        guard Bundle.main.bundleIdentifier == "local.quickring.testprobe", let res = Bundle.main.resourceURL else {
            throw failed
        }
        let base = fm.temporaryDirectory.appendingPathComponent("ProbeState")
        let service = VaultAccess()
        defer { service.stop() }
        phase = "engine"
        let core = try LocalEngine(base: base, skills: res.appendingPathComponent("Skills"))
        if CommandLine.arguments.contains("--probe-restore") {
            phase = "restore"
            service.restore(core)
            let dir = try core.folder(["space": "vault"])
            guard dir.deletingLastPathComponent().lastPathComponent.hasPrefix("QuickRingSandboxProbe-") else {
                throw failed
            }
            let saved = try core.execute(["op": "list", "v": 1, "space": "vault", "scope": "captures"])
            guard (saved["total"] as? Int) == 1 else { throw failed }
            _ = try service.unlink(core)
            try fm.removeItem(at: base)
            return
        }
        phase = "explicit document access"
        guard let folder, folder.lastPathComponent == "QuickRing",
            folder.deletingLastPathComponent().lastPathComponent.hasPrefix("QuickRingSandboxProbe-"),
            try fm.contentsOfDirectory(atPath: folder.path).isEmpty
        else { throw failed }
        phase = "preflight"
        let root = try VaultRoot(folder)
        _ = try root.overview()
        phase = "bookmark"
        _ = try service.connect(root, create: true, engine: core)
        var raw: Object = [
            "space": "vault", "op": "save", "v": 1, "action": "create", "kind": "capture",
            "requestId": UUID().uuidString, "body": "隔离测试",
        ]
        phase = "new note"
        let saved = try core.execute(raw)["item"] as! Object
        raw["id"] = saved["id"]
        raw["version"] = saved["version"]
        raw["action"] = "edit"
        raw["requestId"] = UUID().uuidString
        raw["body"] = "修改"
        phase = "edit verification and history"
        var edited = try core.execute(raw)["item"] as! Object
        edited["space"] = "vault"
        edited["v"] = 1
        edited["op"] = "trash"
        phase = "trash"
        _ = try core.execute(edited)
        edited["op"] = "restore"
        phase = "undelete"
        _ = try core.execute(edited)
        phase = "scoped CRUD"
    }
}
