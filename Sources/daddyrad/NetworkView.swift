import Charts
import SaaSMakerUI
import SwiftUI

struct NetworkView: View {
    private let onExplain: ((String) -> Void)?
    @State private var history: [WiFiReadings] = []
    @State private var paused = false

    @StateObject private var speedTest = InternetSpeedTest()

    init(onExplain: ((String) -> Void)? = nil) {
        self.onExplain = onExplain
    }

    private var latest: WiFiReadings? { history.last }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 15) {
                        Journal.label("Network   /   Wi-Fi")
                        Text(latest?.networkName ?? "Wi-Fi signal").font(Journal.heading(46)).foregroundStyle(Journal.cream)
                            .lineLimit(1).truncationMode(.middle)
                            .accessibilityAddTraits(.isHeader)
                        HStack {
                            if let onExplain {
                                Button("Explain Wi-Fi readings", systemImage: "sparkle") {
                                    onExplain(explanationReading)
                                }
                                .buttonStyle(SMMacButtonStyle(.secondary))
                            }
                            Button(paused ? "Resume sampling" : "Pause sampling",
                                   systemImage: paused ? "play.fill" : "pause.fill") {
                                if paused { history.removeAll() }
                                paused.toggle()
                            }
                            .buttonStyle(SMMacButtonStyle(.secondary))
                            .disabled(latest == nil && !paused)
                        }
                    }
                    Spacer()
                    JournalArt(scene: .kite).frame(minWidth: 180, maxWidth: 244, minHeight: 142, maxHeight: 142)
                }

                if let reading = latest {
                    let traffic = reading.traffic(since: history.dropLast().last)
                    VStack(alignment: .leading, spacing: 16) {
                        connectionHeader(reading)
                        Divider()
                        HStack(spacing: 18) {
                            speed("Wi-Fi link speed", reading.transmitMbps, color: .primary)
                            Divider()
                            speed("Download now", traffic?.down, color: Workspace.agents.tint)
                            Divider()
                            speed("Upload now", traffic?.up, color: Workspace.storage.tint)
                        }.fixedSize(horizontal: false, vertical: true)
                    }.padding(18).macPanel()
                    signalPanel(reading)
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Internet speed").font(.headline)
                            Text(speedTest.status).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(speedTest.running ? "Cancel test" : "Test internet speed") {
                            if speedTest.running { speedTest.reset() }
                            else if let name = reading.interfaceName { speedTest.start(name) }
                        }.buttonStyle(SMMacButtonStyle(.secondary))
                            .disabled(!speedTest.running && (reading.state != .connected || reading.interfaceName == nil || paused))
                    }.padding(.horizontal, 4)
                    HStack(alignment: .top, spacing: 16) {
                        metric("Signal to noise", reading.signalToNoiseDB.map { "\($0) dB" })
                        Divider()
                        metric("Security", reading.security)
                    }.fixedSize(horizontal: false, vertical: true)
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").accessibilityHidden(true)
                        Text("System route")
                        Text(reading.path).foregroundStyle(.primary)
                        Spacer()
                        if let name = reading.interfaceName { Text(name).font(.system(.caption, design: .monospaced)) }
                    }.font(.callout).foregroundStyle(.secondary)
                } else {
                    ProgressView("Reading Wi-Fi interface…").controlSize(.small)
                }
            }
            .padding(32)
            .frame(maxWidth: 1400, alignment: .leading)
        }
        .environment(\.smPalette, SMPalette.ink.dark)
        .onDisappear { speedTest.reset() }
        .onChange(of: latest?.interfaceName) { speedTest.reset() }
        .onChange(of: latest?.networkName) { speedTest.reset() }
        .onChange(of: latest?.state) { speedTest.reset() }
        .task(id: paused) {
            guard !paused else { return }
            for await reading in WiFiReadings.samples() {
                guard !Task.isCancelled else { return }
                // Wall-clock corrections begin a new window.
                if let last = history.last, reading.date <= last.date { history.removeAll() }
                history.removeAll { reading.date.timeIntervalSince($0.date) > 60 }
                history.append(reading)
            }
        }
    }

    private var explanationReading: String {
        guard let latest else { return "Waiting for a Wi-Fi sample." }
        let rate = latest.transmitMbps.map { "Link rate \($0.formatted()) Mbps" }
        let signal = latest.signalToNoiseDB.map { "Signal to noise \($0) dB" }
        let status = paused ? "Last sample before pausing" : "Latest Wi-Fi sample"
        let readings = [rate, signal].compactMap { $0 }.joined(separator: " · ")
        return readings.isEmpty ? "Link rate and signal readings are unavailable." : "\(status). \(readings)."
    }

    private func connectionHeader(_ reading: WiFiReadings) -> some View {
        let radio = [reading.band, reading.channel.map { "Channel \($0)" },
                     reading.channelWidthMHz.map { "\($0) MHz" }].compactMap { $0 }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connection").font(.title3.weight(.semibold))
                    .lineLimit(2).textSelection(.enabled)
                if !radio.isEmpty {
                    Text(radio.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if paused {
                Label("Paused", systemImage: "pause.circle").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 5) {
                    Circle().fill(reading.state == .connected ? SignalTrace.signal.color : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(reading.state.description)
                }
            }
        }.font(.callout)
    }

    private func signalPanel(_ reading: WiFiReadings) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(reading.signalDBm.map(String.init) ?? "—")
                        .font(.system(size: 36, weight: .semibold)).monospacedDigit()
                    Text("dBm").foregroundStyle(.secondary)
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel("Signal strength")
                    .accessibilityValue(reading.signalDBm.map { "\($0) dBm" } ?? "Unavailable")
                Spacer()
                ForEach(SignalTrace.allCases, id: \.self) { trace in
                    HStack(spacing: 5) {
                        Capsule().fill(trace.color).frame(width: 14, height: 2)
                        Text(trace.rawValue)
                    }.font(.caption.weight(.medium))
                }
            }
            SignalPlot(history: history, end: reading.date)
                .frame(height: 172)
            HStack {
                Text("Last 60 seconds")
                Spacer()
                Text("Sampled \(reading.date.formatted(date: .omitted, time: .standard))")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        .macPanel()
    }

    private func speed(_ title: String, _ rate: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(rate.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "—")
                    .font(.title.weight(.semibold)).monospacedDigit().foregroundStyle(rate == nil ? .secondary : color)
                Text("Mbps").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "Unavailable").font(.headline).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

private extension WiFiReadings.State {
    var description: String {
        switch self {
        case .connected: "Connected"
        case .sharing: "Sharing Wi-Fi"
        case .disconnected: "Disconnected"
        case .poweredOff: "Wi-Fi off"
        case .unavailable: "Wi-Fi unavailable"
        }
    }
}

private enum SignalTrace: String, CaseIterable {
    case signal = "Signal", noise = "Noise"

    var color: Color {
        switch self {
        case .signal: Color(red: 0.52, green: 0.84, blue: 0.72)
        case .noise: Color(red: 0.73, green: 0.63, blue: 0.89)
        }
    }
}

private struct SignalPlot: View {
    let history: [WiFiReadings]
    let end: Date

    private struct Point: Identifiable {
        let time: Date
        let level: Int
        let trace: SignalTrace
        let segment: Int
        var id: String { "\(trace.rawValue)-\(time.timeIntervalSinceReferenceDate)" }
    }

    private var points: [Point] {
        SignalTrace.allCases.flatMap { trace in
            var previous: WiFiReadings?
            var segment = 0
            return history.compactMap { reading -> Point? in
                guard let level = trace == .signal ? reading.signalDBm : reading.noiseDBm else {
                    previous = nil
                    return nil
                }
                if previous == nil || previous?.networkName != reading.networkName
                    || previous?.channel != reading.channel || previous?.band != reading.band
                    || previous.map({ reading.date.timeIntervalSince($0.date) > 8 }) == true {
                    segment += 1
                }
                previous = reading
                return Point(time: reading.date, level: level, trace: trace, segment: segment)
            }
        }
    }

    var body: some View {
        let samples = points
        let levels = samples.map(\.level)
        let lower = min(-100, levels.min() ?? -100)
        let upper = max(-30, levels.max() ?? -30)
        Chart(samples) { point in
            LineMark(x: .value("Sample time", point.time),
                     y: .value("dBm", point.level),
                     series: .value("Trace", "\(point.trace.rawValue)-\(point.segment)"))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                .foregroundStyle(point.trace.color)
                .symbol(.circle).symbolSize(13)
                .accessibilityLabel(point.trace.rawValue)
                .accessibilityValue("\(point.level) dBm")
        }
        .chartXScale(domain: end.addingTimeInterval(-60)...end)
        .chartYScale(domain: lower...upper)
        .chartXAxis {
            AxisMarks(values: [end.addingTimeInterval(-60), end.addingTimeInterval(-30), end]) { value in
                AxisTick()
                if let time = value.as(Date.self) {
                    AxisValueLabel(anchor: time == end ? .topTrailing : time == end.addingTimeInterval(-60) ? .topLeading : .top) {
                        Text(time.formatted(date: .omitted, time: .standard)).monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                AxisValueLabel()
            }
        }
        .overlay {
            if samples.isEmpty {
                Text("No signal readings in the last minute").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
