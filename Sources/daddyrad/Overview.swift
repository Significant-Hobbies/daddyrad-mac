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
                        Label("Startup disk", systemImage: "internaldrive").fontWeight(.medium)
                        if let capacity {
                            Text(format(capacity.freeBytes) + " free")
                                .font(.system(size: 36, weight: .semibold)).monospacedDigit().tracking(-1.5)
                            Text("\(format(capacity.totalBytes - capacity.freeBytes)) used of \(format(capacity.totalBytes))")
                                .font(.callout).foregroundStyle(.secondary)
                            ProgressView(value: Double(capacity.totalBytes - capacity.freeBytes), total: Double(max(1, capacity.totalBytes)))
                                .tint(Color(red: 0.55, green: 0.67, blue: 1))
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
                            Image("Review", bundle: .module).resizable().scaledToFit().frame(width: 50, height: 44)
                        }
                        Text(storage.cleanupMeasuredBytes.map { format($0) + " in cleanup candidates" } ?? "Find space to clean").font(.title2.bold())
                        Text("Review caches, build products and idle worktrees, with measured sizes and recovery details.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Check my Mac", systemImage: "magnifyingglass") {
                            sessions.nav.open(.storage, "cleanup")
                            storage.findSpaceToClean()
                        }.buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(19).panel()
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
                PerformanceActivityOverview(session: sessions.performance)
                    .padding(16).panel()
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
                }.padding(16).panel()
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
private extension View {
    func panel() -> some View {
        background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(white: 0.22), lineWidth: 1) }
    }
}
