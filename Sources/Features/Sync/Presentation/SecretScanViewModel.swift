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

    func scan(workspace: WorkspaceManager, completion: @escaping @MainActor (WorkspaceSecretScanOutcome) -> Void) {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        secretScanTask?.cancel()
        secretScanRunID &+= 1
        let runID = secretScanRunID
        isScanningSecrets = true

        secretScanTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) {
                SecurityVaultScannerHelper.scanWorkspace(root: capturedRoot, rootCanon: capturedRootCanon)
            }
            let outcome = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard let self, !Task.isCancelled,
                  secretScanRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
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
