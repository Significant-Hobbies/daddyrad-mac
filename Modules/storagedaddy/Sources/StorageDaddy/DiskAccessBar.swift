import DiskCore
import SwiftUI

struct DiskAccessBar: View {
    @ObservedObject var survey: DiskSurvey
    @State private var settingsFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    status.fixedSize()
                    Spacer()
                    actions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    status
                    actions
                }
            }
            if settingsFailed {
                Text("Open System Settings → Privacy & Security → Full Disk Access.")
            }
            if survey.access != .accessible {
                Text("Enable \(appName) to measure protected data, including Mail and Messages. Use + if the app is missing. Reopen if prompted.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "DaddyRad"
    }

    private var status: some View {
        let title = switch survey.access {
        case .accessible: "Access probe passed"
        case .limited: "Limited disk access"
        default: "Disk access unverified"
        }
        return Label(title, systemImage: survey.access == .accessible ? "lock.open" : "lock")
            .font(.callout.weight(.medium)).foregroundStyle(.primary)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Full Disk Access…") {
                let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                settingsFailed = !(url.map { NSWorkspace.shared.open($0) } ?? false)
            }
            Button("Rescan disk", systemImage: "arrow.clockwise") {
                survey.rescan()
            }
            .disabled(survey.scanning)
            .help("Check permissions again and measure the startup disk. No files will be deleted.")
        }
        .controlSize(.small)
    }
}

struct UnclassifiedButton: View {
    let disk: DiskBreakdown
    @ObservedObject var survey: DiskSurvey
    var meter = false
    @State private var showing = false

    var body: some View {
        let amount = space(disk.groups[.unknown, default: 0]) + " unclassified"
        Button { showing = true } label: {
            if meter {
                SpaceKind.unknown.color.contentShape(Rectangle())
            } else {
                HStack(spacing: 4) {
                    Text(amount).monospacedDigit()
                    Image(systemName: "info.circle")
                }.foregroundStyle(Color.accentColor)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(amount)
        .help("Why is this space unclassified? Check Full Disk Access.")
        .popover(isPresented: $showing) {
            DiskAccessDetails(disk: disk, survey: survey)
        }
    }
}

struct DiskAccessDetails: View {
    let disk: DiskBreakdown
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var survey: DiskSurvey

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(space(disk.groups[.unknown, default: 0]) + " unclassified").font(.headline)
            let count = disk.footprint.accessDenied
            if count > 0 {
                Text("macOS denied access to \(count.formatted()) folders. Their sizes are unknown.")
            }
            if count > 0 {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(disk.deniedAreas, id: \.self) { area in
                            HStack {
                                Text(area).lineLimit(2)
                                Spacer()
                                Text(disk.footprint.deniedByArea[area, default: 0].formatted()).monospacedDigit()
                            }
                        }
                    }
                }.frame(height: min(132, CGFloat(disk.deniedAreas.count) * 24))
                Text("Counts show denied folders. The missing bytes can’t be assigned to them reliably.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !survey.optionalFolders.isEmpty {
                Text("Skipped " + survey.optionalFolders.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                Button("Include these folders and rescan") { survey.setPersonalMeasurement(true) }
            }
            if disk.footprint.skipped > 0 {
                Text("\(disk.footprint.excludedCount) excluded · \(disk.footprint.sensitiveCount) sensitive · \(disk.footprint.mountCount) mounts · \(disk.footprint.unreadableCount) unreadable · \(disk.footprint.failedRecords) incomplete")
            }
            Text(disk.groups[.unknown, default: 0] == 0
                 ? "Shared allocations can offset unreadable data. A zero gap does not guarantee a complete scan."
                 : "This gap can also include filesystem metadata. Rescanning measures what’s readable and never deletes files.")
                .foregroundStyle(.secondary)
            Divider()
            DiskAccessBar(survey: survey)
        }
        .onChange(of: survey.scanning) { _, scanning in if scanning { dismiss() } }
        .padding(16).frame(width: 350).fixedSize(horizontal: false, vertical: true)
        .background(Ember.canvas).environment(\.colorScheme, .dark).tint(Ember.accent)
    }
}
