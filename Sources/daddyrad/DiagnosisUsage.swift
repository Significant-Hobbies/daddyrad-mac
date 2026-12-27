import Foundation

/// Private to this app's preference domain. No links to reports or App Health.
@MainActor struct DiagnosisUsage {
    static let key = "DaddyRadDiagnosisDaysV1"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private struct Days: Codable {
        let first: Int
        var counts: [Int: Int] = [:]
    }

    private func load() -> Days? {
        guard let data = defaults.data(forKey: Self.key),
              let days = try? JSONDecoder().decode(Days.self, from: data),
              days.first >= 0 else { return nil }
        return days
    }

    private func save(_ days: Days) {
        if let data = try? JSONEncoder().encode(days) { defaults.set(data, forKey: Self.key) }
    }

    private func day(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86_400)) }
    private func label(_ day: Int) -> String {
        String(Date(timeIntervalSince1970: Double(day) * 86_400).ISO8601Format().prefix(10))
    }

    func enable(now: Date = Date()) {
        let today = day(now)
        var days = load() ?? Days(first: today)
        days.counts = days.counts.filter { $0.key >= today - 29 }
        save(days)
    }

    func record(now: Date = Date()) {
        let today = day(now)
        guard var days = load(), today >= days.first else { return }
        days.counts = days.counts.filter { $0.key >= today - 29 }
        let count = days.counts[today, default: 0]
        guard count >= 0, count < Int.max else { return }
        days.counts[today] = count + 1
        save(days)
    }

    /// A read never enables measurement. Missing days are not backfilled.
    func report(now: Date = Date()) -> Data {
        let today = day(now)
        var counts: [String: Int] = [:]
        var first: Any = NSNull()
        if let days = load(), days.first <= today {
            first = label(days.first)
            for (date, count) in days.counts where date >= max(days.first, today - 29) && date <= today && count > 0 {
                counts[label(date)] = count
            }
        }
        let result: [String: Any] = [
            "schemaVersion": 1, "projectId": "daddyrad", "metric": "diagnosis.completed",
            "windowStart": label(today - 29), "windowEnd": label(today),
            "firstEnabledDay": first, "completedByDay": counts
        ]
        return (try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])) ?? Data()
    }
}
