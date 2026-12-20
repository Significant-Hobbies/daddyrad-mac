import AppHealth
import Foundation
import Testing
@testable import daddyrad

private actor LifecycleRecorder: DaddyRadHealthClient {
    var calls: [String] = []
    func setActive(_ value: Bool) { calls.append(value ? "active" : "inactive") }
    func close() { calls.append("close") }
}

private actor HeartbeatTransport: AppHealthTransport {
    var bodies: [Data] = []
    var requestURLs: [URL] = []
    private var firstBodyWaiter: CheckedContinuation<Data, Never>?

    func send(_ request: URLRequest) async throws -> AppHealthResponse {
        if let url = request.url { requestURLs.append(url) }
        if let body = request.httpBody {
            bodies.append(body)
            firstBodyWaiter?.resume(returning: body)
            firstBodyWaiter = nil
        }
        return AppHealthResponse(statusCode: 204)
    }

    func firstBody() async -> Data {
        if let body = bodies.first { return body }
        return await withCheckedContinuation { firstBodyWaiter = $0 }
    }
}

@MainActor struct DaddyRadHealthSessionsTests {
    private let fixtureKey = "ahk_native_" + String(repeating: "a", count: 64)

    @Test func noClientForAbsentOrMismatchedKey() async {
        var created = 0
        for key in [nil, "", "ahk_web_" + String(repeating: "a", count: 64), fixtureKey + "\n"] as [String?] {
            let health = DaddyRadHealthSessions(publicKey: key) { _ in
                created += 1
                return LifecycleRecorder()
            }
            #expect(!health.isEnabled)
            health.setActive(true)
            await health.close()
        }
        #expect(created == 0)
    }

    @Test func ordersTransitionsSuppressesDuplicatesAndStopsAfterClose() async {
        let recorder = LifecycleRecorder()
        let health = DaddyRadHealthSessions(publicKey: fixtureKey) { key in
            #expect(key == fixtureKey)
            return recorder
        }
        #expect(health.isEnabled)
        health.setActive(false)
        health.setActive(true)
        health.setActive(true)
        health.setActive(false)
        health.setActive(true)
        await health.close()
        health.setActive(true)
        await health.close()
        #expect(await recorder.calls == ["active", "inactive", "active", "inactive", "close"])
    }

    @Test(.timeLimit(.minutes(1))) func sdkOnlyEmitsEphemeralSessionState() async throws {
        let transport = HeartbeatTransport()
        let client = try AppHealthClient(
            endpoint: DaddyRadHealthSessions.endpoint, publicKey: fixtureKey, transport: transport
        )
        let health = DaddyRadHealthSessions(publicKey: fixtureKey) { _ in client }
        health.setActive(true)
        _ = await transport.firstBody()
        await health.close()
        let bodies = await transport.bodies
        #expect(!bodies.isEmpty)
        let urls = await transport.requestURLs
        #expect(!urls.isEmpty)
        #expect(urls.allSatisfy { $0.absoluteString == "https://ingest.sassmaker.com/v1/native" })
        for body in bodies {
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(Set(payload.keys) == ["schema_version", "public_key", "batch_id", "session_id", "active", "events", "logs"])
            #expect((payload["events"] as? [Any])?.isEmpty == true)
            #expect((payload["logs"] as? [Any])?.isEmpty == true)
            #expect((payload["active"] as? Bool) == true)
        }
        health.setActive(true)
        await health.close()
        #expect(await transport.bodies.count == bodies.count)
    }
}
