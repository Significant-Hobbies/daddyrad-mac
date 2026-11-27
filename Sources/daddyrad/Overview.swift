import AppKit
import StorageWorkspaceKit
import PerformanceWorkspaceKit
import SwiftUI

struct MacOverview: View {
    let sessions: Sessions
    @ObservedObject private var storage: StorageWorkspaceSession
    @State private var capacity: StorageWorkspaceCapacity?
    @State private var readDate: Date?
    @State private var reading = false
    private static let artwork = Bundle.module.url(forResource: "Review", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    init(sessions: Sessions) {
        self.sessions = sessions
        _storage = ObservedObject(wrappedValue: sessions.storage)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Mac overview").font(.system(size: 30, weight: .semibold)).tracking(-1)
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Label("Startup disk", systemImage: "internaldrive").fontWeight(.medium)
                            Spacer()
                            if let capacity, capacity.totalBytes > 0 {
                                let used = 1 - Double(capacity.freeBytes) / Double(capacity.totalBytes)
                                Text(used.formatted(.percent.precision(.fractionLength(0))) + " used")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            }
                        }
                        if let capacity {
                            Text(format(capacity.freeBytes) + " free")
                                .font(.system(size: 36, weight: .semibold)).monospacedDigit().tracking(-1.5)
                            Text("\(format(capacity.totalBytes - capacity.freeBytes)) used of \(format(capacity.totalBytes))")
                                .font(.callout).foregroundStyle(.secondary)
                            CapacityStrip(used: 1 - Double(capacity.freeBytes) / Double(max(1, capacity.totalBytes)))
                        } else {
                            Text(reading ? "Measuring capacity…" : "Capacity unavailable").foregroundStyle(.secondary)
                        }
                        HStack {
                            if let readDate { Text(readDate, style: .time).font(.caption).foregroundStyle(.secondary) }
                            Button("Refresh") { Task { await refreshCapacity() } }.buttonStyle(.link).disabled(reading)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("Developer storage").font(.callout).foregroundStyle(.secondary)
                            Spacer()

                        }
                        Text(storage.cleanupMeasuredBytes.map { format($0) + " in cleanup candidates" } ?? "Find space to clean").font(.title2.bold())
                        Text("Review caches, build products and idle worktrees, with measured sizes and recovery details.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Check my Mac", systemImage: "magnifyingglass") {
                            sessions.nav.open(.storage, "cleanup")
                            storage.findSpaceToClean()
                        }.buttonStyle(PrimaryActionStyle())
                    }.padding(.trailing, 70)
                        .overlay(alignment: .topTrailing) {
                            if let artwork = Self.artwork {
                                Image(nsImage: artwork).resizable().scaledToFit().blendMode(.lighten).frame(width: 72, height: 72)
                                    .accessibilityHidden(true).allowsHitTesting(false)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(20).panel()
                if storage.cleanupIsBusy {
                    HStack { ProgressView().controlSize(.small); Text(storage.cleanupProgress) }
                        .accessibilityElement(children: .combine)
                }
                if !storage.cleanupCandidates.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Cleanup findings").font(.headline)
                            Spacer()
                            Button("Review all") { sessions.nav.open(.storage, "cleanup") }
                        }
                        ForEach(storage.cleanupCandidates.prefix(8)) { candidate in
                            Divider()
                            HStack {
                                Image(systemName: "folder")
                                VStack(alignment: .leading) {
                                    Text(URL(fileURLWithPath: candidate.path).lastPathComponent)
                                    Text(candidate.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(candidate.kind).font(.caption).foregroundStyle(.secondary)
                                Text(format(candidate.allocatedBytes)).monospacedDigit()
                            }
                        }
                    }.padding(16).panel()
                }
                if let change = storage.observedFreeSpaceChange {
                    Text("Observed change in free space: " + format(change)).font(.headline)
                }
                PerformanceCulpritOverview(session: sessions.performance).padding(16).panel()
                HStack(alignment: .top, spacing: 16) {
                    PerformanceActivityOverview(session: sessions.performance)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16).panel()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Investigate").font(.headline)
                    ForEach([Workspace.performance, .agents, .browser]) { area in
                        Button {
                            sessions.nav.open(area.tools[0])
                        } label: {
                            HStack {
                                Image(systemName: area.symbol).frame(width: 24)
                                Text(area == .performance ? "Find CPU and memory culprits" : area == .agents ? "Audit agent usage and allowances" : "Understand browsing time")
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if area != .browser { Divider() }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16).panel()
                }
            }.padding(24).frame(maxWidth: 1400, alignment: .leading)
        }.task { await refreshCapacity() }
    }
    private func refreshCapacity() async {
        guard !reading else { return }
        reading = true
        capacity = await StorageWorkspaceSession.measureCapacity()
        readDate = Date()
        reading = false
    }
    private func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
}
private struct PrimaryActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .foregroundStyle(Color(white: 0.09))
            .background(Color(white: configuration.isPressed ? 0.75 : 0.93), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct CapacityStrip: View {
    let used: Double

    var body: some View {
        Canvas { context, size in
            let count = 56
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let rect = CGRect(x: CGFloat(index) * step, y: 0, width: max(1, step - 2), height: size.height)
                let filled = Double(index) < (used * Double(count)).rounded()
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(filled ? Color(red: 0.57, green: 0.66, blue: 0.98) : Color(white: 0.23)))
            }
        }.frame(height: 10).accessibilityHidden(true)
    }
}

private extension View {
    func panel() -> some View {
        background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(white: 0.22), lineWidth: 1) }
    }
}
