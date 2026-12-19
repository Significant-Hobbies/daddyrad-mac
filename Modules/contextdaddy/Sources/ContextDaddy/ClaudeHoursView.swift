import Charts
import ContextCore
import SwiftUI

struct ClaudeHoursView: View {
    @State private var open = false
    @State private var reading: ClaudeHourlyUsage?
    @State private var unavailable = false
    @State private var selected: Int?
    @State private var refresh = 0

    var body: some View {
        DisclosureGroup("Claude by hour · Local output tokens", isExpanded: $open) {
            if open {
                VStack(alignment: .leading, spacing: 12) {
                    if let reading {
                        plot(reading)
                    } else if unavailable {
                        Text("Local Claude Code sessions unavailable.").foregroundStyle(DaddyTheme.muted)
                    } else {
                        ProgressView("Reading the last 24 hours…").controlSize(.small)
                    }
                    if reading != nil || unavailable {
                        Button("Refresh hourly usage") { refresh += 1 }
                    }
                }
                .padding(.top, 10)
                .task(id: refresh) {
                    unavailable = false
                    reading = nil
                    selected = nil
                    let job = Task.detached(priority: .utility) { try ClaudeHourlyUsage.read() }
                    let result = await withTaskCancellationHandler {
                        try? await job.value
                    } onCancel: { job.cancel() }
                    guard !Task.isCancelled else { return }
                    reading = result
                    unavailable = result == nil
                }
            }
        }.font(.system(size: 15, weight: .medium))
    }

    private func plot(_ data: ClaudeHourlyUsage) -> some View {
        let index = min(23, max(0, selected ?? 23))
        let date = data.start.addingTimeInterval(Double(index) * 3600)
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(date.formatted(date: .abbreviated, time: .shortened)) · \(data.counts[index].formatted()) output tokens\(index == 23 ? " so far" : "")")
                .monospacedDigit()
            Chart(0..<24, id: \.self) { hour in
                BarMark(x: .value("Local hour", hour), y: .value("Output tokens", data.counts[hour]))
                    .foregroundStyle(hour == index ? DaddyTheme.mint : DaddyTheme.mint.opacity(0.55))
                    .accessibilityLabel(data.start.addingTimeInterval(Double(hour) * 3600).formatted(date: .abbreviated, time: .shortened))
            }
            .chartXScale(domain: -1...24)
            .chartXAxis {
                AxisMarks(values: Array(stride(from: 0, to: 24, by: 3))) { value in
                    if let hour = value.as(Int.self) {
                        AxisValueLabel {
                            Text(data.start.addingTimeInterval(Double(hour) * 3600), format: .dateTime.hour())
                        }
                    }
                }
            }
            .chartXSelection(value: $selected)
            .frame(height: 140)
            Text("Claude Code on this Mac · Current hour and previous 23 hours · Select a bar for the count.")
                .foregroundStyle(DaddyTheme.muted)
            if data.partial {
                Text("Partial reading. Some local records could not be counted.").foregroundStyle(DaddyTheme.amber)
            } else if data.counts.allSatisfy({ $0 == 0 }) {
                Text("No local output recorded during these hours.").foregroundStyle(DaddyTheme.muted)
            }
        }
    }
}
