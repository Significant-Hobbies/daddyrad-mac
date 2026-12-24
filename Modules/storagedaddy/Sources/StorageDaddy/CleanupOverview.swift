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
    let eligible: Int64
    let amounts: [CleanupAction: Int64]
    let inspectAction: (CleanupAction) -> Void
    let review: (Category?) -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var hovered: String?
    @Environment(\.accessibilityReduceTransparency) private var solid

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
                    if !wide { summary }
                    if !categories.isEmpty {
                        tiles(width: wide ? min(540, bounds.size.width * 0.48) : bounds.size.width,
                              height: wide ? min(620, max(456, bounds.size.height - 38)) : 358)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        if wide { summary }
                        Divider()
                        Text(cached ? "Last scan" : interrupted ? "Checks stopped · Partial results" : scanning ? "Candidates so far" : "All candidates").font(.headline)
                        if categories.isEmpty {
                            Text(interrupted ? "Refresh to finish checking storage." : scanning ? "Measuring storage…" : "No candidates found. Refresh to check again.")
                                .foregroundStyle(.secondary)
                        }
                        VStack(spacing: 2) {
                            ForEach(categories) { category in
                                shortcut(category) {
                                    HStack(spacing: 12) {
                                        Image(systemName: category.icon).frame(width: 20)
                                        Text(category.title).fontWeight(.medium)
                                        Spacer(minLength: 4)
                                        Text(space(category.bytes)).monospacedDigit()
                                        if !cached { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                                    }.padding(.horizontal, 12).frame(minHeight: 49)
                                    .background(hovered == category.id ? Ember.accent.opacity(0.14) : .clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.vertical, 3)
            }
        }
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
                } else {
                    reviewButton
                }
            }
            actions()
            if !cached {
                ForEach(CleanupAction.allCases, id: \.self) { action in
                    if action != .clean, let bytes = amounts[action], bytes > 0 {
                        Button { inspectAction(action) } label: {
                            HStack {
                                Circle().fill(action == .clean ? Color.mint : action == .review ? Ember.accent : Color.secondary)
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
                Text("Review includes items that only move to Trash. Protected files stay in place.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reviewButton: some View {
        Button { review(nil) } label: {
            HStack(spacing: 12) { Text("Review"); Image(systemName: "arrow.right") }
                .padding(.horizontal, 4).frame(height: 38)
        }.buttonStyle(SMMacButtonStyle(.primary)).disabled(disabled || eligible == 0)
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

    private func tiles(width: CGFloat, height: CGFloat) -> some View {
        let items = Array(categories.prefix(5))
        let rows = stride(from: 1, to: items.count, by: 2).map { Array(items[$0..<min(items.count, $0+2)]) }
        let total = max(1, items.reduce(0.0) { $0 + Double($1.bytes) })
        let gap: CGFloat = 8
        let available = height - gap * CGFloat(rows.count)
        let minHeight: CGFloat = 78
        let first = min(available - CGFloat(rows.count) * minHeight, max(126, available * Double(items[0].bytes) / total))
        let remaining = available - first
        let restBytes = max(1, total - Double(items[0].bytes))
        let second = rows.count == 2 ? min(remaining - minHeight, max(minHeight,
            remaining * rows[0].reduce(0.0) { $0 + Double($1.bytes) } / restBytes)) : remaining
        return VStack(alignment: .leading, spacing: gap) {
            Text("Largest cleanup categories").foregroundStyle(.secondary).padding(.bottom, 4)
            tile(items[0], index: 0, width: width, height: first)
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                let size = index == 0 ? second : remaining - second
                let ratio = Double(row[0].bytes) / max(1, row.reduce(0.0) { $0 + Double($1.bytes) })
                let left = row.count == 1 ? width : min(width - gap - 134, (width - gap) * ratio)
                HStack(spacing: gap) {
                    tile(row[0], index: 1+index*2, width: left, height: size)
                    if row.count == 2 { tile(row[1], index: 2+index*2, width: width-gap-left, height: size) }
                }
            }
        }
    }

    private func tile(_ item: Category, index: Int, width: CGFloat, height: CGFloat) -> some View {
        let colors = Ember.tiles[index]
        return shortcut(item) {
            VStack(alignment: .leading, spacing: 4) {
                if height > 112 {
                    Image(systemName: item.icon).font(.system(size: 21))
                    Spacer(minLength: 4)
                }
                Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.78)
                Text(space(item.bytes)).font(.system(size: index == 0 ? 38 : 21, weight: .semibold))
                    .tracking(-0.6).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(width < 180 || height < 100 ? 12 : 17)
            .frame(width: width, height: height, alignment: .bottomLeading)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: solid ? [colors[1],colors[1]] : colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(hovered == item.id ? 0.75 : 0.1)))
        }
    }
}
