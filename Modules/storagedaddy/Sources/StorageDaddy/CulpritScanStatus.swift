import SwiftUI

enum CulpritScanStage: Equatable {
    case caches
    case projects
    case worktrees(checked: Int, total: Int)
    case largeFiles

    var detail: String {
        switch self {
        case .caches: "Measuring package and build caches"
        case .projects: "Checking project folders and dependencies"
        case let .worktrees(checked, total): "\(checked.formatted()) of \(total.formatted()) retired worktrees checked"
        case .largeFiles: "Checking large files and virtual machines"
        }
    }
}

struct CulpritScanStatus: View {
    let stage: CulpritScanStage
    let stopping: Bool
    var openResults: (() -> Void)?
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "internaldrive")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Tints.cyan)
                .frame(width: 34, height: 34)
                .background(Tints.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(openResults == nil ? "Searching for space" : "Quick Cleanup is scanning")
                    .font(.system(size: 17, weight: .semibold))
                Text(stopping ? "Stopping scan…" : stage.detail)
                    .font(.system(size: 15))
                    .foregroundStyle(AppColors.ink.opacity(0.85))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Group {
                    if case let .worktrees(checked, total) = stage, !stopping {
                        ProgressView(value: Double(checked), total: Double(total))
                            .accessibilityLabel("Retired worktrees checked")
                    } else {
                        ProgressView()
                            .accessibilityLabel(stopping ? "Stopping scan" : "Scanning for storage culprits")
                    }
                }
                .progressViewStyle(.linear)
                .controlSize(.small)
                .tint(Tints.cyan)
                .frame(maxWidth: 360)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if let openResults {
                    Button("Open Quick Cleanup", action: openResults)
                }
                Button("Stop scan", action: stop)
                    .disabled(stopping)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .storagePanel()
    }
}
