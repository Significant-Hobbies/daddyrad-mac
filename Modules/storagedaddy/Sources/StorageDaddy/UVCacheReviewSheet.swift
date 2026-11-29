import DiskCore
import SaaSMakerUI
import SwiftUI

struct UVCacheReviewSheet: View {
    let entry: LargeStorageEntry
    @EnvironmentObject private var model: ExplorerModel
    @Environment(\.dismiss) private var dismiss
    @State private var review: SpaceTargetCache?
    @State private var message: String?
    @State private var pruning = false
    @State private var checking = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Review uv cache").font(.title2.weight(.semibold))
                Spacer()
                Text(DiskFormat.bytes(entry.bytes)).monospacedDigit()
            }
            Text(StorageLabels.location(entry.url.path)).foregroundStyle(.secondary)
            Text("uv prunes unused cache entries and can remove centralized environments it recreates later. Installs may need to download or rebuild packages. Check any environments linked to this cache before continuing.")
            Text("The size above is measured allocation. The amount you can reclaim becomes clear after pruning.")
                .font(.callout).foregroundStyle(.secondary)
            if checking { ProgressView("Checking this cache with uv…").controlSize(.small) }
            if pruning { ProgressView("Pruning the reviewed cache…").controlSize(.small) }
            if let message { Text(message).fontWeight(.medium).textSelection(.enabled) }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(pruning)
                Button("Prune uv cache") {
                    guard let review else { return }
                    pruning = true
                    Task {
                        defer { pruning = false; self.review = nil }
                        do {
                            if let delta = try await model.pruneReviewedUVCache(review) {
                                message = delta > 0 ? "\(DiskFormat.bytes(delta)) more free space on the startup disk." :
                                    delta < 0 ? "Pruning finished. Available disk space fell by \(DiskFormat.bytes(-delta)) during the operation." :
                                    "Pruning finished. No change in free space was measured."
                            } else {
                                message = "Pruning finished. The change in free space could not be measured."
                            }
                        } catch {
                            message = failureMessage(error)
                        }
                    }
                }
                .buttonStyle(SMMacButtonStyle(.primary))
                .disabled(review == nil || pruning || !model.canEditCleanupReview)
            }
        }
        .padding(24).frame(width: 545)
        .background(AppColors.canvas)
        .environment(\.smPalette, DaddyTheme.palette)
        .interactiveDismissDisabled(pruning)
        .task {
            guard let home = model.culpritSearchHome else { checking = false; return }
            let exclusions = model.excludedFolders
            let worker = Task.detached(priority: .utility) {
                try SpaceTargetCache.reviewUV(directory: entry.url, home: home, exclusions: exclusions, measuredBytes: entry.bytes)
            }
            do { review = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() } }
            catch {
                if !Task.isCancelled {
                    message = failureMessage(error)
                }
            }
            checking = false
        }
    }

    private func failureMessage(_ error: Error) -> String {
        let failure = error as NSError
        if (failure.domain == NSCocoaErrorDomain && failure.code == CocoaError.fileWriteNoPermission.rawValue)
            || (failure.domain == "CacheCleaner" && failure.code == 1) {
            return "daddyrad couldn’t verify this folder as uv’s current cache. Check its location and scan again."
        }
        return error.localizedDescription
    }
}
