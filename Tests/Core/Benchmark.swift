import Foundation
import QuickRingCore

/// Manual opt-in. Operates only on the disposable root created by the check executable.
func runBenchmark() throws {
    try select("personal")
    let generated = 9988  // Plus the 12 bundled prompts.
    let start = DispatchTime.now().uptimeNanoseconds
    for n in 0..<generated {
        let key = String(format: "81b7f963-5cbb-473b-aa9a-cbdb%08d", n)
        switch n % 10 {
        case 0...3:
            let day = n % 50 == 0 ? "2026-12-25" : "2026-12-27"
            _ = try save("task", ["day": day, "quick": "10:30-11:00 第 \(n) 个片段", "urgent": n % 30 == 0], key: key)
        case 4...6:
            _ = try save("capture", ["body": "收录 \(n) 文字分镜\n保留两行文本", "tags": ["素材", "分镜"]], key: key)
        default:
            _ = try save(
                "favorite",
                [
                    "title": "剪辑 \(n) 分镜", "aliases": ["镜头 \(n)"],
                    "source": "https://example.invalid/clip/\(n)", "tags": ["参考", "拍摄\(n%7)"], "body": "冷暖配色和光线",
                ], key: key)
        }
        if n % 2000 == 1999 {
            print("Generated \(n+1)")
            fflush(stdout)
        }
    }
    func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
    print("Seeded 10000 records in \(Int(elapsed(start))) ms.")
    let cold = DispatchTime.now().uptimeNanoseconds
    app = try engine()
    print("Engine restart incl. scan + rebuild: \(Int(elapsed(cold))) ms.")
    func measure(_ name: String, _ action: (Int) throws -> Void) throws {
        for i in 0..<4 { try action(i) }
        var samples = [Double]()
        for i in 0..<100 {
            let start = DispatchTime.now().uptimeNanoseconds
            try action(i)
            samples.append(elapsed(start))
        }
        samples.sort()
        print(
            String(
                format: "%@ | P50 %.2f ms | P95 %.2f ms | max %.2f ms", name, samples[49], samples[94], samples[99])
        )
        fflush(stdout)
    }
    let skill = try items("skills").first!.merging(["space": space]) { _, b in b }
    try measure("task list + JSON") { _ in
        _ = LocalProtocol.reply(try exec("tasks"), info: app.info())
    }
    try measure("favorite lookup + JSON") { n in
        let terms = ["剪", "分镜 #参考 #拍摄2", "镜头 \(n)", "配色 光线", "clip/\(n)"]
        let data = try exec("list", ["scope": "favorites", "query": terms[n % terms.count], "limit": 40])
        _ = LocalProtocol.reply(data, info: app.info())
    }
    try measure("capture lookup + JSON") { n in
        let data = try exec("list", ["scope": "captures", "query": "收录 \(n) #分镜", "limit": 40])
        _ = LocalProtocol.reply(data, info: app.info())
    }
    try measure("skill text, no clipboard") { _ in _ = try app.clipboard(skill) }
    try measure("quick parse + JSON") { _ in
        _ = LocalProtocol.reply(try preview("23:50-01:00 片段"), info: app.info())
    }
    let scan = try exec("rescan")
    guard scan["total"] as? Int == 10000, scan["skipped"] as? Int == 0 else {
        throw RingError("RECORDS", "Benchmark file count")
    }
}
