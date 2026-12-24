import PerformanceCore
import SaaSMakerUI
import SwiftUI

/// The result is the review. Every action names the workload whose scope was measured.
struct ResourceLeadersView: View {
    @ObservedObject var model: LiveViewModel
    var onDone: (() -> Void)? = nil
    var onExplain: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var leaders: LiveViewModel.ResourceLeaders?
    @State private var outcome: String?
    @State private var measuring = false
    @State private var measurementUnavailable = false
    @State private var acting = false
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("CPU & memory").font(.custom("Georgia-Bold", size: 28))
                Spacer()
                if let onExplain {
                    Button("Explain CPU & RAM", systemImage: "sparkle") {
                        guard let leaders else {
                            onExplain("No current workload sample is available.")
                            return
                        }
                        let cpu = leaders.cpu.first.map { String(format: "Highest listed CPU use: %.2f cores.", $0.cpuCores) }
                        let memory = leaders.memory.first.map { "Largest listed resident memory: \(LiveViewModel.bytes($0.memoryBytes))." }
                        onExplain((["Memory pressure: \(leaders.pressure)."] + [cpu, memory].compactMap { $0 }).joined(separator: " "))
                    }
                }
                Button(onDone == nil ? "Done" : "All processes") { if let onDone { onDone() } else { dismiss() } }.keyboardShortcut(.cancelAction)
            }
            if let leaders {
                HStack(spacing: 14) {
                    Text("Memory pressure · \(leaders.pressure)").fontWeight(.semibold)
                    Spacer()
                    Text("Sampled \(leaders.date.formatted(date: .omitted, time: .standard))")
                        .foregroundStyle(.secondary).monospacedDigit()
                    Button("Measure again") { Task { await measure() } }
                        .disabled(measuring || acting || model.performingAction)
                }.padding(12).background(PerformanceTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        section("Largest resident memory", rows: leaders.memory, memory: true, measurement: leaders)
                        section("Highest CPU use", rows: leaders.cpu, memory: false, measurement: leaders)
                    }
                }
                Text("Quitting closes an app and its windows. Stopping a process can interrupt work and lose unsaved changes.")
                    .font(.callout).foregroundStyle(.secondary)
                if let outcome { Text(outcome).font(.callout.weight(.medium)).textSelection(.enabled) }
            } else if measurementUnavailable {
                Text("A current workload measurement is unavailable.")
                Button("Measure again") { Task { await measure() } }
            } else {
                Spacer()
                ProgressView("Measuring workloads…").frame(maxWidth: .infinity)
                Spacer()
            }
        }.padding(onDone == nil ? 24 : 32).frame(minWidth: 520, idealWidth: 620, maxWidth: onDone == nil ? 650 : .infinity, minHeight: 440, idealHeight: 590, maxHeight: onDone == nil ? 640 : .infinity)
            .background(PerformanceTheme.fog)
            .task { await measure() }
    }

    private func section(_ title: String, rows: [LoadContributor], memory: Bool, measurement: LiveViewModel.ResourceLeaders) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: memory ? "memorychip" : "cpu")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(memory ? PerformanceTheme.mintInk : PerformanceTheme.cyan)
                .padding(.vertical, 6)
            if rows.isEmpty {
                Text(memory ? "No resident-memory measurements available." : measurement.measuredCPU ? "No positive CPU usage was measured." : "CPU usage is not yet available.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.owner.id) { work in
                let rowID = title + String(work.owner.id.pid)
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(work.name).font(.system(size: 16, weight: .medium)).lineLimit(1)
                        Text("PID \(String(work.owner.id.pid)) · " + (work.kind == .app ? "App and its helpers" : "\(work.targets.count) process\(work.targets.count == 1 ? "" : "es")"))
                            .font(.system(size: 13)).foregroundStyle(PerformanceTheme.secondaryInk)
                        if let hosted = measurement.hosted[work.owner.id], !hosted.isEmpty {
                            Text("Quitting may also end \(hosted.count) hosted process\(hosted.count == 1 ? "" : "es").")
                                .font(.caption).foregroundStyle(PerformanceTheme.amber)
                        }
                        if work.targets.count > 1 {
                            DisclosureGroup("See targets") {
                                ForEach(work.targets) { target in Text("\(target.name) · PID \(String(target.id.pid))") }
                            }.font(.caption)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(memory ? LiveViewModel.bytes(work.memoryBytes) : String(format: "%.2f cores", work.cpuCores))
                        .font(.system(size: 16, weight: .medium)).monospacedDigit()
                    if let reason = model.leaderRestriction(work) {
                        Text(reason).font(.system(size: 13)).foregroundStyle(PerformanceTheme.secondaryInk)
                            .frame(width: 142, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Button(work.kind == .app ? "Quit app" : work.targets.count == 1 ? "Stop process" : "Stop \(work.targets.count) processes") {
                            acting = true
                            Task {
                                outcome = await model.stopMeasuredLeader(work, from: measurement)
                                acting = false
                            }
                        }
                        .accessibilityLabel("\(work.kind == .app ? "Quit" : "Stop") \(work.name), PID \(String(work.owner.id.pid))")
                        .disabled(measuring || acting || model.performingAction || outcome != nil)
                        .frame(width: 142, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(hovered == rowID ? Color.white.opacity(0.06) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .onHover { hovered = $0 ? rowID : nil }
                Divider()
            }
        }
    }

    private func measure() async {
        guard !measuring else { return }
        measuring = true
        defer { measuring = false }
        measurementUnavailable = false
        let started = Date()
        while model.refreshing && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return }
        await model.refresh()
        if !Task.isCancelled, let sample = model.snapshot, !sample.processes.contains(where: { $0.cpu != nil }) {
            try? await Task.sleep(for: .seconds(1))
            while model.refreshing && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            if !Task.isCancelled { await model.refresh() }
        }
        guard !Task.isCancelled else { return }
        if let sample = model.snapshot, sample.date >= started { leaders = LiveViewModel.ResourceLeaders(sample) }
        else { leaders = nil; measurementUnavailable = true }
        outcome = nil
    }
}
