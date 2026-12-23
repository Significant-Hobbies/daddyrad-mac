import BrowserCore
import Foundation
import SystemExtensions

/// The preferences store can round-trip pauses even when an older provider ignores them.
@MainActor final class FilterRuntime: NSObject, OSSystemExtensionRequestDelegate {
    nonisolated static func supportsPauses(_ build: String) -> Bool {
        (Int(build) ?? 0) >= 34
    }

    private var request: OSSystemExtensionRequest?
    private var reply: CheckedContinuation<Bool, Never>?

    func check() async -> Bool {
        await withCheckedContinuation { continuation in
            let query = OSSystemExtensionRequest.propertiesRequest(
                forExtensionWithIdentifier: BlockingConfiguration.extensionID, queue: .main)
            request = query
            reply = continuation
            query.delegate = self
            OSSystemExtensionManager.shared.submitRequest(query)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                finish(false)
            }
        }
    }

    private func finish(_ compatible: Bool) {
        request = nil
        reply?.resume(returning: compatible)
        reply = nil
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let compatible = properties.contains {
            $0.isEnabled && !$0.isUninstalling && !$0.isAwaitingUserApproval && Self.supportsPauses($0.bundleVersion)
        }
        Task { @MainActor in finish(compatible) }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in finish(false) }
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {}
    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}
    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .cancel }
}
