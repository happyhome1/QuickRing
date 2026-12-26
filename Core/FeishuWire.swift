import Foundation

/// A private XPC service talks to the signed-in user's installed Feishu CLI.
/// No arbitrary command, path, token or shell script crosses this interface.
@objc(QuickRingFeishuRPC) public protocol FeishuRPC {
    func request(_ body: Data, reply: @escaping (Data) -> Void)
}
public struct FeishuRequest: Codable {
    public static let service = "local.quickring.desktop.Feishu"
    public enum Operation: String, Codable { case list, authorize, waitForAuthorization, apply, dryRun }
    public let operation: Operation
    public let job: CalendarJob?
    public init(_ operation: Operation, job: CalendarJob? = nil) {
        self.operation = operation
        self.job = job
    }
}
public struct FeishuResponse: Codable {
    public var calendars: [CalendarTarget]?
    public var receipt: RemoteReceipt?
    public var verificationURL: String?
    public var code: String?
    public var message: String?
    public init() {}
}
