import Charts
import Combine
import PerformanceCore
import SwiftUI

/// A read-only summary for a host overview. Visibility is registered with the same
/// sampler as the detailed workspace; SwiftUI observes the displayed readings only.
public struct PerformanceActivityOverview: View {
    private let live: LiveViewModel
    @State private var reading: Reading?
    @State private var history: [LiveViewModel.MemoryPoint] = []
    @State private var paused = false

    private let diskUsage: Double?

    public init(session: PerformanceWorkspaceSession, diskUsage: Double? = nil) {
        live = session.live
        self.diskUsage = diskUsage
    }

    private struct Reading {
        let date: Date
        let cpu: String
        let ram: String
        let pressure: String
        let cpuUsage: Double?
        let memoryUsage: Double?

        @MainActor init(_ snapshot: LiveSnapshot) {
            date = snapshot.date
            pressure = snapshot.pressure
            if let cores = snapshot.system.usedCPUCores, cores.isFinite, cores >= 0 {
                let fraction = min(1, cores / Double(max(1, ProcessInfo.processInfo.processorCount)))
                cpuUsage = fraction
                cpu = fraction.formatted(.percent.precision(.fractionLength(1)))
            } else {
                cpuUsage = nil
                cpu = "—"
            }
            if let headroom = snapshot.system.memoryHeadroomRatio, (0...1).contains(headroom) {
                memoryUsage = 1 - headroom
                ram = LiveViewModel.bytes(UInt64(Double(ProcessInfo.processInfo.physicalMemory) * (1 - headroom)))
            } else {
                memoryUsage = nil
                ram = "—"
            }
        }
    }

    public static func latestSummary(in session: PerformanceWorkspaceSession) -> String {
        guard let sample = session.live.snapshot else { return "No CPU or memory sample is available yet." }
        let reading = Reading(sample)
        let time = reading.date.formatted(date: .omitted, time: .standard)
        let source = session.live.paused ? "Last reading before pausing at \(time)" : "System reading at \(time)"
        let cpu = reading.cpu == "—" ? "CPU utilization unavailable" : "CPU utilization \(reading.cpu)"
        return "\(source). \(cpu). Memory pressure: \(reading.pressure)."
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("System activity").font(.custom("Georgia-Bold", size: 23)).foregroundStyle(Color(red: 0.97, green: 0.93, blue: 0.82))
                Spacer()
                if let reading {
                    Text((paused ? "Paused · " : "") + reading.date.formatted(date: .omitted, time: .standard))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 19) {
                if let diskUsage {
                    metric("Storage", diskUsage.formatted(.percent.precision(.fractionLength(0))), diskUsage,
                           Color(red: 1, green: 0.62, blue: 0.51))
                }
                metric("CPU", reading?.cpu, reading?.cpuUsage, Color(red: 0.97, green: 0.77, blue: 0.47))
                metric("Memory", reading?.ram, reading?.memoryUsage, PerformanceTheme.mintInk)
                    .help("Estimated RAM in use")
            }.padding(.vertical, 14)
            HStack {
                Text("Memory pressure").foregroundStyle(.secondary)
                Spacer()
                Text(reading?.pressure ?? "Measuring…")
            }
            if history.count >= 2 {
                Chart(history) { point in
                    LineMark(x: .value("Time", point.date), y: .value("RAM in use", point.used * 100))
                        .foregroundStyle(PerformanceTheme.mintInk)
                }
                .chartYScale(domain: 0...100)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 34)
                .accessibilityLabel("Estimated RAM usage, last five minutes")
            }
        }
        .background(MonitoringSurface(model: live))
        .onReceive(live.$snapshot) { reading = $0.map(Reading.init) }
        .onReceive(live.$memoryHistory) { history = $0 }
        .onReceive(live.$paused.removeDuplicates()) { paused = $0 }
        .task { live.start() }
    }

    private func metric(_ title: String, _ value: String?, _ usage: Double?, _ color: Color) -> some View {
        HStack(spacing: 16) {
            Text(title).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
            GeometryReader { bounds in
                Capsule().fill(Color.white.opacity(0.15)).overlay(alignment: .leading) {
                    if let usage {
                        Capsule().fill(color).frame(width: bounds.size.width * min(1, max(0, usage)))
                    }
                }
            }.frame(height: 9)
            Text(value ?? "—").monospacedDigit().fontWeight(.semibold)
                .frame(minWidth: 84, alignment: .trailing)
        }.font(.system(size: 16)).accessibilityElement(children: .combine)
    }
}
