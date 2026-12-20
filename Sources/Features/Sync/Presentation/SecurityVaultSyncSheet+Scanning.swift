import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Actions: Tab 1 Secret Scanner (#32)

    func runWorkspaceSecretScan() {
        errorNotice = nil
        actionNotice = nil
        let root = workspace.rootURL
        let canonical = WorkspaceManager.canonicalPath(root)
        scanner.scan(operation: {
            SecurityVaultScannerHelper.scanWorkspace(root: root, rootCanon: canonical)
        }, isCurrent: { [weak workspace] in
            guard let workspace else { return false }
            return WorkspaceManager.canonicalPath(workspace.rootURL) == canonical
        }) { outcome in
            if outcome.findings.isEmpty {
                actionNotice = L10n.tr(
                    "Quét xong \(outcome.scannedFileCount) tệp — không phát hiện secret.",
                    "Scanned {0} files — no secrets detected.", values: ["\(outcome.scannedFileCount)"])
            } else {
                errorNotice = L10n.tr(
                    "Phát hiện \(outcome.findings.count) cảnh báo secret trong \(outcome.scannedFileCount) tệp.",
                    "Found {0} potential secret(s) across {1} files.", values: ["\(outcome.findings.count)", "\(outcome.scannedFileCount)"])
            }
        }
    }

    func jumpToWorkspaceFinding(relativePath: String, line: Int) {
        guard line > 0,
              AgentFilePatchEngine.isSafeRelativePath(relativePath),
              !AgentContextSecretGuard.isSensitivePath(relativePath) else {
            return
        }
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard !SecurityVaultScannerHelper.hasSymlinkInRelativeChain(relativePath, under: rootURL) else {
            errorNotice = L10n.tr("Không mở liên kết tượng trưng (symlink).", "Refusing to open symlink target.")
            return
        }
        let targetURL = rootURL.appendingPathComponent(relativePath)
        guard SecurityVaultScannerHelper.isRegularNonSymlinkFile(atPath: targetURL.path) else {
            return
        }
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return }

        if let onJumpToLocation {
            onJumpToLocation(relativePath, line)
            dismiss()
            return
        }
        workspace.openFile(at: targetURL)
        if let tab = workspace.activeTab {
            let offset = SecurityVaultScannerHelper.utf16Offset(forOneBasedLine: line, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        dismiss()
    }
}
