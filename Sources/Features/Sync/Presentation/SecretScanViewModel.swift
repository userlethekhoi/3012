import Combine
import Foundation

@MainActor
final class SecretScanViewModel: ObservableObject {
    @Published private(set) var isScanningSecrets = false
    @Published private(set) var secretFindings: [SecretFinding] = []
    @Published private(set) var scannedFileCount = 0
    @Published private(set) var hasRunSecretScan = false
    private var secretScanRunID: UInt64 = 0
    private var secretScanTask: Task<Void, Never>?

    func cancel(clearResults: Bool) {
        secretScanTask?.cancel()
        secretScanTask = nil
        secretScanRunID &+= 1
        isScanningSecrets = false
        if clearResults {
            secretFindings = []
            scannedFileCount = 0
            hasRunSecretScan = false
        }
    }

    func scan(
        operation: @escaping @Sendable () -> WorkspaceSecretScanOutcome,
        isCurrent: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (WorkspaceSecretScanOutcome) -> Void
    ) {
        secretScanTask?.cancel()
        secretScanRunID &+= 1
        let runID = secretScanRunID
        isScanningSecrets = true

        secretScanTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) {
                operation()
            }
            let outcome = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard let self, !Task.isCancelled,
                  secretScanRunID == runID,
                  isCurrent() else {
                return
            }

            isScanningSecrets = false
            secretScanTask = nil
            hasRunSecretScan = true
            scannedFileCount = outcome.scannedFileCount
            secretFindings = outcome.findings
            completion(outcome)
        }
    }
}
