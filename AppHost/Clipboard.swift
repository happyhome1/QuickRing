import AppKit
import QuickRingCore

enum Clipboard {
    static func write(_ text: String, to board: NSPasteboard = .general) throws {
        guard !text.isEmpty else { throw RingError("EMPTY", "这条内容为空。") }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.setString(text, forType: .string) else {
            throw RingError("COPY", "写入剪贴板失败，请再试一次。")
        }
    }

    /// No use of the user's general pasteboard in the packaged test.
    static func verify(_ engine: LocalEngine) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let list = try engine.execute(["space": "example", "op": "list", "v": 1, "scope": "skills"])
        guard let items = list["items"] as? [Object], items.count == 12 else {
            throw RingError("CHECK", "提示词数量不符。")
        }
        for var item in items {
            item["space"] = "example"
            let text = try engine.clipboard(item)
            try write(text, to: board)
            guard let result = board.string(forType: .string), result.utf8.elementsEqual(text.utf8) else {
                throw RingError("CHECK", "测试剪贴板未能保留完整内容。")
            }
        }
    }
}
