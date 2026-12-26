import Foundation

/// A narrow JSON channel, shared by WebKit and the offline integration runner.
public enum LocalProtocol {
    public static func decode(_ body: Any) throws -> Object {
        guard let message = body as? String, message.utf8.count <= 1024 * 1024,
            let fields = try JSONSerialization.jsonObject(with: Data(message.utf8)) as? Object,
            fields["v"] as? Int == 1, fields["op"] is String
        else {
            throw RingError("DENIED", "无效请求。")
        }
        try RequestRules.validate(fields)
        return fields
    }
    public static func reply(_ value: Object, info: Object) -> String {
        encode(["ok": true, "data": value, "meta": info])
    }
    public static func failure(_ error: Error) -> String {
        let e = error as? RingError ?? RingError("IO", "本地操作失败，原输入已保留。请检查文件或磁盘空间。")
        return encode(["ok": false, "message": e.note, "info": e.info, "code": e.code])
    }
    public static func encode(_ value: Object) -> String {
        (try? Markdown.quoted(value)) ?? #"{"ok":false,"code":"ENCODE","message":"无法读取本地结果。"}"#
    }
}
