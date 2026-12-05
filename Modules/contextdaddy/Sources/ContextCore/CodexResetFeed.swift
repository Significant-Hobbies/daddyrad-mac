import Foundation

public struct CodexResetFeed: Sendable {
    public static let source = URL(string: "https://codex-reset.com/")!

    public struct Window: Sendable, Equatable {
        public let start: Date
        public let end: Date
        public let deadline: Bool
    }

    public let updatedAt: Date
    public let lastReset: Date?
    public let nextWindow: Window?

    public static func load() async throws -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        async let timeline = read("timeline", session: session)
        async let forecast = read("forecast", session: session)
        return try await decode(timeline: timeline, forecast: forecast)
    }

    private static func read(_ endpoint: String, session: URLSession) async throws -> Data {
        var request = URLRequest(url: source.appending(path: "api/\(endpoint)"))
        request.setValue("DaddyRad (+https://github.com/Significant-Hobbies/daddyrad-mac)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == request.url, data.count <= 2 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        return data
    }

    static func decode(timeline: Data, forecast: Data, now: Date = .now) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let history = try decoder.decode(Timeline.self, from: timeline)
        let outlook = try decoder.decode(Forecast.self, from: forecast)
        guard let updated = date(outlook.updatedAt) else { throw URLError(.cannotDecodeContentData) }

        let observed = history.events.compactMap { event -> Date? in
            guard event.type == "reset", event.scope == "global", event.preview != true,
                  event.confirmed == true, event.observationResult == "reset_observed" else { return nil }
            return date(event.observedAt)
        }
        let lastReset = (observed + [date(outlook.lastResetAt)].compactMap { $0 }).filter { $0 <= now }.max()
        let nextWindow = announcedWindow(outlook.officialSignal, after: lastReset, now: now)
        return Self(updatedAt: updated, lastReset: lastReset, nextWindow: nextWindow)
    }

    private static func announcedWindow(_ signal: Signal?, after lastReset: Date?, now: Date) -> Window? {
        guard let signal, signal.signalType == "dated_commitment",
              let announced = date(signal.at), announced <= now,
              let window = signal.window, let start = date(window.startAt), let end = date(window.endAt),
              end > start, now < end,
              lastReset.map({ $0 < max(start, announced) }) ?? true else { return nil }
        return Window(start: start, end: end, deadline: window.targetKind == "deadline")
    }

    private static func date(_ text: String?) -> Date? {
        text.flatMap(AllowanceAutoCheckPolicy.checkDate)
    }

    private struct Timeline: Decodable {
        struct Event: Decodable {
            let type: String
            let scope: String?
            let preview: Bool?
            let confirmed: Bool?
            let observationResult: String?
            let observedAt: String?
        }
        let events: [Event]
    }

    private struct Forecast: Decodable {
        let updatedAt: String
        let lastResetAt: String?
        let officialSignal: Signal?
    }

    private struct Signal: Decodable {
        struct AnnouncedWindow: Decodable {
            let startAt: String?
            let endAt: String?
            let targetKind: String?
        }
        let at: String?
        let signalType: String?
        let window: AnnouncedWindow?
    }
}
