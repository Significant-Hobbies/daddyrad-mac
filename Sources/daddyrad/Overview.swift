import AppKit
import StorageWorkspaceKit
import PerformanceWorkspaceKit
import SaaSMakerUI
import SwiftUI

struct MacOverview: View {
    let sessions: Sessions
    @ObservedObject private var storage: StorageWorkspaceSession
    private let onExplain: ((String) -> Void)?
    @State private var capacity: StorageWorkspaceCapacity?
    @State private var readDate: Date?
    @State private var reading = false
    init(sessions: Sessions, onExplain: ((String) -> Void)? = nil) {
        self.sessions = sessions
        self.onExplain = onExplain
        _storage = ObservedObject(wrappedValue: sessions.storage)
    }

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 1020
            let inset: CGFloat = 32
            let stacked = bounds.size.width < 930
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: wide ? 34 : 20))
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 14) {
                            Journal.label("Overview   /   Startup disk")
                            Text(capacity.map { headline($0.freeBytes) + " free." } ?? (reading ? "Measuring…" : "Startup disk"))
                                .font(Journal.heading(wide ? 62 : 50)).foregroundStyle(Journal.cream)
                                .lineLimit(1).minimumScaleFactor(0.68).accessibilityAddTraits(.isHeader)
                            if let capacity, capacity.totalBytes > 0 {
                                let used = 1 - Double(capacity.freeBytes) / Double(capacity.totalBytes)
                                VStack(spacing: 9) {
                                    GeometryReader { bar in
                                        Capsule().fill(Journal.green).overlay(alignment: .leading) {
                                            Capsule().fill(Journal.muted.opacity(0.78))
                                                .frame(width: bar.size.width * min(1, max(0, used)))
                                        }
                                    }.frame(height: 9)
                                    HStack {
                                        Text("\(used.formatted(.percent.precision(.fractionLength(0)))) used")
                                        Spacer()
                                        Text("\(format(capacity.totalBytes)) total")
                                    }.monospacedDigit()
                                }.frame(maxWidth: 460).font(.system(size: 15))
                                Text(storage.cleanupMeasuredBytes.map { format($0) + " in cleanup candidates" }
                                     ?? "Review caches, build products and idle worktrees.")
                                    .foregroundStyle(Journal.muted)
                            } else {
                                Text(readingCapacityStatus).foregroundStyle(Journal.muted)
                            }
                            HStack(spacing: 8) {
                                Button(storage.cleanupCandidates.isEmpty ? "Free up space  →" : "Review cleanup  →") {
                                    sessions.nav.open(.storage, "cleanup")
                                    if storage.cleanupCandidates.isEmpty { storage.findSpaceToClean() }
                                }.buttonStyle(PrimaryActionStyle())
                                Button("Check performance") { sessions.nav.open(.performance, "culprits") }
                                    .buttonStyle(SMMacButtonStyle(.quiet))
                            }.padding(.top, 8)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        TimelineView(.everyMinute) { tick in
                            JournalArt(scene: .daily(on: tick.date))
                        }
                        .frame(width: min(bounds.size.width * 0.4, 520), height: min(310, bounds.size.height * 0.39))
                    }
                    if storage.cleanupIsBusy {
                        HStack { ProgressView().controlSize(.small); Text(storage.cleanupProgress) }
                    }
                    if let change = storage.observedFreeSpaceChange {
                        Text("Observed change in free space: " + format(change)).font(.headline)
                    }
                    Divider()
                    layout {
                        VStack(alignment: .leading, spacing: 24) {
                            PerformanceActivityOverview(session: sessions.performance, diskUsage: capacity.flatMap {
                                $0.totalBytes > 0 ? 1 - Double($0.freeBytes) / Double($0.totalBytes) : nil
                            })
                            HStack {
                                if let readDate { Text(readDate, style: .time).foregroundStyle(.secondary) }
                                Button("Refresh") { Task { await refreshCapacity() } }.disabled(reading)
                                Spacer()
                                if let onExplain {
                                    Button("Explain Mac health", systemImage: "sparkle") {
                                        let disk = capacity.map { "\(format($0.freeBytes)) free on the startup disk out of \(format($0.totalBytes))." }
                                        onExplain((disk ?? readingCapacityStatus) + " " + PerformanceActivityOverview.latestSummary(in: sessions.performance))
                                    }
                                }
                            }.font(.callout).buttonStyle(SMMacButtonStyle(.quiet)).foregroundStyle(Journal.green)
                        }.frame(width: stacked ? nil : min(490, bounds.size.width * 0.37))
                        Divider()
                        PerformanceCulpritOverview(session: sessions.performance)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }.fixedSize(horizontal: false, vertical: true)
                }.padding(.horizontal, inset).padding(.vertical, 32)
                    .frame(maxWidth: 1400).frame(maxWidth: .infinity)
            }
        }.task { await refreshCapacity() }
    }

    private var readingCapacityStatus: String {
        reading ? "Measuring startup disk capacity." : "Startup disk capacity is unavailable."
    }

    private func refreshCapacity() async {
        guard !reading else { return }
        reading = true
        capacity = await StorageWorkspaceSession.measureCapacity()
        readDate = Date()
        reading = false
    }
    private func headline(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1_000_000_000
        guard gigabytes >= 1, gigabytes < 1000 else { return format(bytes) }
        return gigabytes.formatted(.number.precision(.fractionLength(1))) + " GB"
    }

    private func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
}
private struct PrimaryActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 19).padding(.vertical, 11)
            .foregroundStyle(Color(white: 0.09))
            .background(Journal.green.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
            .contentShape(Capsule())
            .modifier(ActionHover())
    }
}

private struct ActionHover: ViewModifier {
    @State private var inside = false
    func body(content: Content) -> some View {
        content.brightness(inside ? 0.10 : 0).onHover { inside = $0 }
    }
}

extension View {
    func macPanel() -> some View {
        background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color(white: 0.22), lineWidth: 1) }
    }
}
