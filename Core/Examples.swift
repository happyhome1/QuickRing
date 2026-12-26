import Foundation

extension Workspace {
    /// Deterministic IDs let a partial first run be resumed. Examples live in their own space.
    func addExamples(_ clock: TimeRules) throws {
        guard name == "example" else { return }
        let today = clock.today
        let yesterday = try TimeRules.shift(today, -1)
        let tomorrow = try TimeRules.shift(today, 1)
        func key(_ i: Int) -> String { String(format: "4a561aee-3340-41a7-8a40-64708675%04d", i) }
        func add(_ kind: Kind, _ i: Int, _ data: Object) throws {
            if entries[key(i)] != nil { return }
            var fields = data
            fields["requestId"] = key(i)
            fields["action"] = "create"
            fields["kind"] = kind.rawValue
            _ = try save(fields, clock: clock)
        }
        try add(.capture, 10, ["body": "周五复盘，选一件事坚持。", "tags": ["每周回顾"]])
        try add(.capture, 11, ["body": "用侧光统一分镜色调。", "tags": ["镜头", "AIGC"]])
        try add(
            .capture, 12,
            ["body": "先听见声音，再切画面。\n下一场的雨声提前半秒进入，转场会更自然。", "tags": ["剪辑", "声音设计"], "source": "剪辑练习 · J-cut"])
        try add(.task, 1, ["quick": "10:30–11:30 确认拍摄场地", "day": today, "urgent": true])
        try add(.task, 2, ["quick": "整理分镜参考", "day": today])
        try add(.task, 3, ["quick": "给短片补环境音", "day": yesterday, "sourceID": key(12)])
        try add(.task, 4, ["quick": "备份拍摄素材", "day": today])
        if let row = entries[key(4)], !row.done {
            _ = try save(
                [
                    "kind": "task", "action": "done", "id": row.id, "version": row.version, "value": true,
                    "requestId": key(20),
                ], clock: clock)
        }
        try add(.task, 5, ["quick": "14:00 和摄影师核对机位", "day": tomorrow])
        try add(.task, 6, ["quick": "23:30–01:00 剪辑夜景片段", "day": today])
        try add(
            .favorite, 30,
            [
                "title": "Kando 主题制作指南", "source": "https://kando.menu/create-menu-themes/",
                "tags": ["轮盘", "工具", "界面设计"], "body": "主题图层、图标与交互反馈。",
            ])
        try add(
            .favorite, 31,
            [
                "title": "Obsidian 属性说明", "source": "https://help.obsidian.md/properties", "tags": ["知识管理", "工具"],
                "aliases": ["笔记属性"],
            ])
        try add(
            .favorite, 32,
            [
                "title": "DaVinci Resolve 剪辑训练",
                "source": "https://www.blackmagicdesign.com/products/davinciresolve/training",
                "tags": ["剪辑", "视频创作"], "aliases": ["达芬奇"], "body": "查找剪辑、调色和声音课程。",
            ])
    }
}
