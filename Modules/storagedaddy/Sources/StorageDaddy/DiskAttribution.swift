import SwiftUI

extension DiskBreakdown {
    var classifiedBytes: Int64 { total - free - groups[.unknown, default: 0] }
}

/// Disk accounting includes protected data. Cleanup candidates can overlap
/// those categories and must never be added to the disk total.
struct DiskAttribution: View {
    let disk: DiskBreakdown
    @ObservedObject var survey: DiskSurvey
    let inspect: (SpaceKind) -> Void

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
            if disk.overlap > 0 {
                Text("Measured allocations exceed used space by " + space(disk.overlap) + ". Blocks may be shared.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).background(Ember.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var summary: some View {
        Text(space(disk.classifiedBytes) + " classified of " + space(disk.total - disk.free) + " used")
            .font(.headline)
    }

    @ViewBuilder private var access: some View {
        if disk.groups[.unknown, default: 0] > 0 {
            UnclassifiedButton(disk: disk, survey: survey)
        }
    }
}
