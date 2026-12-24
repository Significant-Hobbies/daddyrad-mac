import SwiftUI

extension DiskBreakdown {
    var incompleteCoverage: Bool { footprint.skipped > 0 || footprint.accessDenied > 0 }
    var classifiedBytes: Int64 { total - free - groups[.unknown, default: 0] }
}

/// Disk accounting includes protected data. Cleanup candidates can overlap
/// those categories and must never be added to the disk total.
struct DiskAttribution: View {
    let disk: DiskBreakdown
    @ObservedObject var survey: DiskSurvey
    let inspect: (SpaceKind) -> Void
    @State private var coverage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { summary; Spacer(); access }
                VStack(alignment: .leading, spacing: 6) { summary; access }
            }
            DiskMeter(survey: survey, disk: disk)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 212), spacing: 20)], spacing: 9) {
                ForEach(disk.ordered.filter { $0 != .unknown }, id: \.self) { kind in
                    Button { inspect(kind) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(kind.color).frame(width: 8, height: 8)
                            Text(kind.rawValue).foregroundStyle(Ember.palette.mutedForeground)
                            Spacer(minLength: 2)
                            Text(space(disk.groups[kind, default: 0])).monospacedDigit()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Inspect " + kind.rawValue)
                }
            }.font(.callout)
            ViewThatFits(in: .horizontal) {
                HStack { measurement; Spacer(); warning }
                VStack(alignment: .leading) { measurement; warning }
            }.font(.caption)
            if disk.footprint.accessDenied > 0 && survey.access != .accessible {
                Divider()
                DiskAccessBar(survey: survey)
            }
            if disk.overlap > 0 {
                Text("Measured allocations exceed used space by " + space(disk.overlap) + ". Blocks may be shared.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).background(Ember.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var measurement: some View {
        let status = survey.interrupted ? "Refresh stopped · Last scan" : survey.scanning ? "Refreshing · Last scan" : "Last scan"
        return Text(status + " " + disk.measured.formatted(date: .abbreviated, time: .shortened))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var warning: some View {
        if disk.incompleteCoverage {
            let count = disk.footprint.accessDenied
            let text = count > 0 ? "Access denied in " + count.formatted() + " folders" : disk.footprint.skipped.formatted() + " skipped entries"
            Button(text, systemImage: "info.circle") { coverage = true }
                .buttonStyle(.plain).foregroundStyle(Ember.accent)
                .popover(isPresented: $coverage) { DiskAccessDetails(disk: disk, survey: survey) }
        }
    }

    private var summary: some View {
        Text(disk.overlap > 0 || disk.incompleteCoverage
             ? space(disk.total - disk.free) + " used · " + space(disk.classifiedBytes + disk.overlap) + " attributed"
             : space(disk.classifiedBytes) + " classified of " + space(disk.total - disk.free) + " used")
            .font(.headline)
    }

    @ViewBuilder private var access: some View {
        if disk.groups[.unknown, default: 0] > 0 {
            UnclassifiedButton(disk: disk, survey: survey)
        }
    }
}
