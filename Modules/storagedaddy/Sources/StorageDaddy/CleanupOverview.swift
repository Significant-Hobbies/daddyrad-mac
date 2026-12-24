import SwiftUI
import SaaSMakerUI

/// The same measured categories drive both the shortcuts and the full list.
struct CleanupOverview<Actions: View>: View {
    typealias Category = CleanupSummary.Category
    @ObservedObject var survey: DiskSurvey
    let inspect: (SpaceKind) -> Void
    let categories: [Category]
    let cached: Bool
    let scanning: Bool
    let interrupted: Bool
    let disabled: Bool
    let breakdown: [String: [CleanupAction: Int64]]
    private var amounts: [CleanupAction: Int64] {
        breakdown.values.reduce(into: [:]) { result, values in
            for (action, bytes) in values { result[action, default: 0] += bytes }
        }
    }
    let inspectAction: (CleanupAction) -> Void
    let review: (Category?) -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var hovered: String?

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 670
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                              : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
            ScrollView {
                if let disk = survey.result {
                    DiskAttribution(disk: disk, survey: survey, inspect: inspect).padding(.bottom, 16)
                } else if !survey.scanning {
                    Button("Measure disk usage") { survey.rescan() }.buttonStyle(.link)
                }
                layout {
                    summary.padding(16).background(Ember.panel, in: RoundedRectangle(cornerRadius: 12))
                        .frame(width: wide ? min(395, bounds.size.width * 0.42) : nil)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(cached ? "Last scan" : interrupted ? "Checks stopped · Partial results" : scanning ? "Found so far" : "Cleanup by category").font(.headline)
                        if categories.isEmpty {
                            Text(scanning ? "Measuring storage…" : "Refresh to check for more files.").foregroundStyle(.secondary)
                        }
                        ForEach(categories) { category in
                            shortcut(category) { categoryRow(category) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.vertical, 3)
            }
        }
    }

    private func categoryRow(_ category: Category) -> some View {
        let totals = breakdown[category.id, default: [:]]
        let selected = totals[.clean, default: 0]
        let detail = CleanupAction.allCases.compactMap { action -> String? in
            guard let bytes = totals[action], bytes > 0 else { return nil }
            let label: String = switch action {
            case .clean: "selected"
            case .review: "for review"
            case .trash: "Trash only"
            case .protected: "protected"
            case .deselected: "deselected"
            }
            return space(bytes) + " " + label
        }.joined(separator: " · ")
        let colors = Ember.tiles[(CleanupGroup.allCases.firstIndex { $0.rawValue == category.id } ?? 0) % Ember.tiles.count]
        return HStack(spacing: 10) {
            Image(systemName: category.icon).foregroundStyle(.white).frame(width: 35, height: 35)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(category.title).fontWeight(.medium)
                Text(cached ? "Last scan" : detail).fixedSize(horizontal: false, vertical: true)
                    .font(.caption).foregroundStyle(selected > 0 ? Color.mint : Ember.palette.mutedForeground)
            }
            Spacer(minLength: 2)
            Text(space(category.bytes)).monospacedDigit().fixedSize()
            if !cached { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
        }.padding(.horizontal, 8).frame(minHeight: 46)
            .background(hovered == category.id ? Ember.accent.opacity(0.14) : Ember.panel.opacity(0.55),
                        in: RoundedRectangle(cornerRadius: 9))
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(cached ? "Eligible at last scan" : "Selected for Clean now").foregroundStyle(.secondary)
            HStack {
                Text(space(cached ? categories.reduce(0) { $0 + $1.readyBytes } : amounts[.clean, default: 0])).font(.system(size: 32, weight: .semibold))
                    .tracking(-1).lineLimit(1).minimumScaleFactor(0.65)
                Spacer()
                if cached {
                    Text(interrupted ? "Checks stopped · Refresh" : scanning ? "Checking…" : "Refresh to review").foregroundStyle(.secondary)
                }
            }
            actions()
            Divider().padding(.vertical, 4)
            if !cached {
                ForEach(CleanupAction.allCases, id: \.self) { action in
                    if action != .clean, let bytes = amounts[action], bytes > 0 {
                        Button { inspectAction(action) } label: {
                            HStack {
                                Circle().fill(action == .review ? Ember.accent : action == .trash ? Color.cyan : Color.secondary)
                                    .frame(width: 7, height: 7)
                                Text(action.rawValue)
                                Spacer()
                                Text(space(bytes)).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight: 28).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(disabled)
                        .accessibilityLabel("Inspect " + action.rawValue + ", " + space(bytes))
                    }
                }
                Text("Items in Trash still use disk space. Protected files stay in place.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func shortcut<Label: View>(_ category: Category, @ViewBuilder label: () -> Label) -> some View {
        if cached {
            label().accessibilityElement(children: .combine)
        } else {
            activeShortcut(category, label: label)
        }
    }

    private func activeShortcut<Label: View>(_ category: Category, @ViewBuilder label: () -> Label) -> some View {
        Button { review(category) } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(disabled)
            .onHover { over in
                if over { hovered = category.id } else if hovered == category.id { hovered = nil }
            }
            .help("\(category.title) · \(category.count) items · \(space(category.readyBytes)) eligible")
    }
}
