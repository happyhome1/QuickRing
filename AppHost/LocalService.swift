import Foundation
import QuickRingCore

/// The SQLite connections and the mutable workspace belong to this serial queue only.
final class LocalService: @unchecked Sendable {
    struct Answer {
        let data: Object
        let meta: Object
        var encoded: String { LocalProtocol.reply(data, info: meta) }
    }
    private let queue = DispatchQueue(label: "local.quickring.records", qos: .userInitiated)
    private var engine: LocalEngine?
    let base: URL
    private let skills: URL
    private let testing: Bool
    let vault = VaultAccess()
    init(base: URL, skills: URL, testing: Bool = false) {
        self.base = base
        self.skills = skills
        self.testing = testing
    }
    private func current() throws -> LocalEngine {
        if let engine { return engine }
        let active = try LocalEngine(base: base, skills: skills)
        if !testing { vault.restore(active) }
        engine = active
        return active
    }
    func withEngine<T>(_ work: @escaping (LocalEngine) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try work(current()) })
            }
        }
    }
    func answer(_ data: Object) async throws -> Answer {
        try await withEngine { Answer(data: data, meta: $0.info()) }
    }
    func process(
        _ work: @escaping (LocalEngine) throws -> Object,
        then completion: @escaping (Result<Answer, Error>) -> Void
    ) {
        queue.async { [self] in
            let result = Result<Answer, Error> {
                let current = try current()
                let data = try work(current)
                return Answer(data: data, meta: current.info())
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func dispose() {
        queue.sync {
            self.engine = nil
            vault.stop()
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    func field(_ key: String) -> String { self[key] as? String ?? "" }
    func enabled(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func group(_ key: String) -> Object { self[key] as? Object ?? [:] }
}
