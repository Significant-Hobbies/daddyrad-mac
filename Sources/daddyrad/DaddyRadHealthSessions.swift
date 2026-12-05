import AppHealth
import Foundation

protocol DaddyRadHealthClient: Sendable {
    func setActive(_ value: Bool) async
    func close() async
}

extension AppHealthClient: DaddyRadHealthClient {}

@MainActor final class DaddyRadHealthSessions {
    static let preferenceKey = "DaddyRadAppHealthNativePublicKey"
    static let endpoint = URL(string: "https://health.sassmaker.com")!

    private let client: (any DaddyRadHealthClient)?
    private var pending: Task<Void, Never>?
    private var active = false
    private var closing = false
    var isEnabled: Bool { client != nil }

    init(publicKey: String?, factory: (String) throws -> any DaddyRadHealthClient = {
        try AppHealthClient(endpoint: DaddyRadHealthSessions.endpoint, publicKey: $0)
    }) {
        guard let publicKey, publicKey.utf8.count == 75,
              publicKey.range(of: "^ahk_native_[a-f0-9]{64}$", options: .regularExpression) != nil else {
            client = nil
            return
        }
        client = try? factory(publicKey)
    }

    func setActive(_ value: Bool) {
        guard !closing, active != value, let client else { return }
        active = value
        let previous = pending
        pending = Task {
            await previous?.value
            await client.setActive(value)
        }
    }

    func close() async {
        if closing { await pending?.value; return }
        closing = true
        guard let client else { return }
        let previous = pending
        let task = Task {
            await previous?.value
            await client.setActive(false)
            await client.close()
        }
        pending = task
        await task.value
    }
}
