import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - v7.0.0 Pro Studios Sheet Router, Safe Navigation, Sticky Scroll & Root Drop

    private static let blockedJumpExtensions: Set<String> = [
        "zip", "ipa", "deb", "tar", "gz", "tgz", "rar", "7z", "dmg", "pkg"
    ]

    @ViewBuilder
    func v7StudioSheetContent(for route: V7StudioSheetRoute) -> some View {
        switch route {
        case .aiProIntelligence:
            AIProIntelligenceSheet(
                aiService: aiService,
                workspace: workspace,
                projectAgent: projectAgent,
                liveServer: liveServer,
                preferences: preferences,
                onJumpToLocation: { url, line in
                    guard !vaultService.isLocked else { return }
                    guard let rel = workspace.relativePathIfInsideRoot(url) else { return }
                    safeJumpToLocation(relativePath: rel, line: line)
                }
            )
        case .editorProTools(let initialTab):
            EditorProToolsSheet(
                workspace: workspace,
                projectAgent: projectAgent,
                runner: runner,
                sshService: sshService,
                preferences: preferences,
                initialTab: initialTab,
                onJumpToLine: { line in
                    guard !vaultService.isLocked else { return }
                    triggerJumpToLine(max(1, line))
                },
                onReplaceActiveContent: { updated in
                    applyExternalActiveTabContentReplacement(updated)
                },
                onReplaceActiveRange: { range, replacement in
                    applyExternalActiveTabRangeReplacement(range: range, replacement: replacement)
                }
            )
        case .dualSplitEditor:
            DualFileSplitEditorSheet(
                workspace: workspace,
                preferences: preferences
            )
        case .jupyterNotebook:
            JupyterNotebookSheet(
                workspace: workspace,
                runner: runner,
                sshService: sshService,
                preferences: preferences,
                initialRelativePath: activeSafeRelativePath(requiredExtension: "ipynb")
            )
        case .hexAssetStudio:
            HexAndAssetStudioSheet(
                workspace: workspace,
                preferences: preferences,
                initialRelativePath: activeSafeRelativePath(requiredExtension: nil)
            )
        case .gitProStudio(let initialTab):
            GitProStudioSheet(
                workspace: workspace,
                projectAgent: projectAgent,
                sshService: sshService,
                liveServer: liveServer,
                preferences: preferences,
                timelineService: timelineService,
                githubAuth: githubAuth,
                initialTab: initialTab,
                onAskAIMergeConflict: { fileName, block in
                    askAIToResolveMergeConflict(fileName: fileName, block: block)
                }
            )
        case .debugTestOps(let initialTab):
            DebugTestOpsSheet(
                workspace: workspace,
                sshService: sshService,
                projectAgent: projectAgent,
                initialTab: initialTab,
                onJumpToLocation: { relPath, line in
                    safeJumpToLocation(relativePath: relPath, line: line)
                }
            )
        case .devOpsCloudStudio(let initialTab):
            DevOpsCloudStudioSheet(
                workspace: workspace,
                sshService: sshService,
                initialTab: initialTab
            )
        case .securityVaultSync(let initialTab):
            SecurityVaultSyncSheet(
                workspace: workspace,
                vaultService: vaultService,
                initialTab: initialTab,
                onJumpToLocation: { relPath, line in
                    safeJumpToLocation(relativePath: relPath, line: line)
                }
            )
        case .productivityTour(let initialTab):
            ProductivityAndTourSheet(
                workspace: workspace,
                projectAgent: projectAgent,
                initialTab: initialTab,
                onJumpToLocation: { relPath, line in
                    safeJumpToLocation(relativePath: relPath, line: line)
                },
                onRunActiveFile: {
                    dismissRootSheetProgrammatically()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard !vaultService.isLocked else { return }
                        triggerSmartRun()
                    }
                },
                onOpenAIAssistant: {
                    dismissRootSheetProgrammatically()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard !vaultService.isLocked else { return }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            showRightAIPanel = true
                        }
                    }
                }
            )
        case .ecosystemMarketplace(let initialTab):
            EcosystemMarketplaceSheet(
                workspace: workspace,
                aiService: aiService,
                projectAgent: projectAgent,
                initialTab: initialTab,
                preferences: preferences
            )
        }
    }

    func presentV7StudioFromPalette(_ route: V7StudioSheetRoute) {
        presentRootSheet(.v7Studio(route))
    }

    func dismissAllPresentedSheetsForVaultLock() {
        pendingRootSheet = nil
        isRootSheetDismissing = false
        isRootSheetCurrentlyPresented = false
        rootSheetDismissGeneration &+= 1
        activeRootSheet = nil
        pendingSyncPairingProposal = nil
        isAIChatFullScreenOnPad = false
        dismissInlineGhostSuggestion()
        showQuickNewFileAlert = false
        showGoToLineAlert = false
        showLeftExplorer = false
        showRightAIPanel = false
    }

    private func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    func isRegularNonSymlinkFilePath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
    }

    func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in parts {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkPath(current.path) {
                return true
            }
        }
        return false
    }

    private func activeSafeRelativePath(requiredExtension: String?) -> String? {
        guard let active = workspace.activeTab,
              let rel = workspace.relativePathIfInsideRoot(active.fileURL),
              AgentFilePatchEngine.isSafeRelativePath(rel),
              !isSensitiveFileURL(active.fileURL),
              !hasSymlinkInRelativeChain(rel, under: workspace.rootURL),
              isRegularNonSymlinkFilePath(active.fileURL.path) else {
            return nil
        }
        if let requiredExtension {
            let ext = active.fileURL.pathExtension.lowercased()
            guard ext == requiredExtension.lowercased() else { return nil }
        }
        return rel
    }

    private func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
        guard targetLine > 1 else { return 0 }
        let ns = text as NSString
        var currentLine = 1
        var offset = 0
        while offset < ns.length && currentLine < targetLine {
            let range = ns.range(of: "\n", options: [], range: NSRange(location: offset, length: ns.length - offset))
            if range.location == NSNotFound {
                return ns.length
            }
            offset = range.location + range.length
            currentLine += 1
        }
        return min(offset, ns.length)
    }

    private func safeJumpToLocation(relativePath: String, line: Int) {
        guard !vaultService.isLocked else { return }
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRel = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard AgentFilePatchEngine.isSafeRelativePath(cleanRel),
              !AgentContextSecretGuard.isSensitivePath(cleanRel) else {
            return
        }
        let ext = (cleanRel as NSString).pathExtension.lowercased()
        guard !MainIDEWorkspaceView.blockedJumpExtensions.contains(ext) else {
            return
        }
        let rootURL = workspace.rootURL
        guard !hasSymlinkInRelativeChain(cleanRel, under: rootURL) else {
            return
        }
        let targetURL = rootURL.appendingPathComponent(cleanRel)
        guard isRegularNonSymlinkFilePath(targetURL.path),
              !AgentContextSecretGuard.isSensitivePath(targetURL.path) else {
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix),
              !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
            return
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return
        }

        dismissRootSheetProgrammatically()
        workspace.openFile(at: targetURL)

        guard let openedTab = workspace.activeTab,
              WorkspaceManager.canonicalPath(openedTab.fileURL).lowercased() == targetCanon.lowercased() else {
            return
        }
        let targetTabID = openedTab.id
        var totalLines = 1
        for byte in openedTab.content.utf8 where byte == 0x0A {
            totalLines += 1
        }
        let clampedLine = min(totalLines, max(1, line))
        let offset = utf16Offset(forOneBasedLine: clampedLine, in: openedTab.content)
        let clampedOffset = max(0, min(offset, (openedTab.content as NSString).length))
        workspace.updateSelectionOnly(NSRange(location: clampedOffset, length: 0))
        scheduleStickyScopeUpdate(immediate: true)
        scheduleActiveTabMetricsUpdate(immediate: true, textOverride: openedTab.content, cursorOverride: clampedOffset)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            guard !vaultService.isLocked, workspace.activeTabID == targetTabID else { return }
            triggerJumpToLine(clampedLine)
        }
    }
}
