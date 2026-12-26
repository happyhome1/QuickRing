import Foundation
import QuickRingCore
import QuickRingLark
import Security

final class FeishuEndpoint: NSObject, FeishuRPC {
    private let work = DispatchQueue(label: "local.quickring.feishu")
    private let cli = LarkCalendar()
    func request(_ body: Data, reply: @escaping (Data) -> Void) {
        work.async { [self] in
            var output = FeishuResponse()
            do {
                guard body.count < 64_000 else { throw RingError("DENIED", "飞书请求过长。") }
                let request = try JSONDecoder().decode(FeishuRequest.self, from: body)
                switch request.operation {
                case .authorize: output.verificationURL = try cli.startAuthorization()
                case .waitForAuthorization:
                    try cli.finishAuthorization()
                    output.calendars = try cli.list()
                case .list: output.calendars = try cli.list()
                case .dryRun: try cli.verifyShapes()
                case .apply:
                    guard let job = request.job else { throw CalendarJob.changed }
                    output.receipt = try cli.apply(job)
                }
            } catch {
                let failure = error as? RingError ?? CalendarJob.offline
                output.code = failure.code
                output.message = failure.note
            }
            reply((try? JSONEncoder().encode(output)) ?? Data())
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        var client: SecCode?
        var clientFile: CFURL?
        var code: SecStaticCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: connection.processIdentifier)]
        let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &client) == errSecSuccess,
            let client,
            SecCodeCopyStaticCode(client, [], &code) == errSecSuccess, let code,
            SecCodeCopyPath(code, [], &clientFile) == errSecSuccess, let clientFile,
            [contents.deletingLastPathComponent(), contents.appendingPathComponent("MacOS/QuickRing")].map({
                $0.resolvingSymlinksInPath().path
            }).contains((clientFile as URL).resolvingSymlinksInPath().path)
        else { return false }
        connection.setCodeSigningRequirement("identifier \"local.quickring.desktop\"")
        connection.exportedInterface = NSXPCInterface(with: FeishuRPC.self)
        connection.exportedObject = FeishuEndpoint()
        connection.resume()
        return true
    }
}
let delegate = ListenerDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
