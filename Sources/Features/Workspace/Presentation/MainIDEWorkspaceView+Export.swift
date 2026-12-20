import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    func exportWorkspaceAsZipAndShare() {
        guard !vaultService.isLocked, !isExportingWorkspaceZip, !workspace.isApplyingAgentCheckpoint else { return }
        flushPendingSaveSideEffects()
        let root = workspace.rootURL
        let displayName = workspace.workspaceDisplayName
        isExportingWorkspaceZip = true
        Task { @MainActor () -> Void in
            defer { isExportingWorkspaceZip = false }
            guard await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                  workspace.rootURL == root else { return }
            let zipURL = await timelineService.exportProjectZipAsync(
                workspaceRoot: root,
                preferredArchiveName: displayName
            )
            guard !vaultService.isLocked, workspace.rootURL == root else { return }
            if let zipURL {
                appInteractions.documents().presentShareSheet(for: zipURL)
            } else if !timelineService.archiveStatusMessage.isEmpty {
                workspace.statusBannerMessage = timelineService.archiveStatusMessage
            }
        }
    }

    func presentWorkspaceDocumentPicker(_ mode: WorkspaceDocumentPickerMode, delay: TimeInterval = 0.08) {
        guard !vaultService.isLocked else { return }
        if mode == .folder {
            presentRootSheet(.openFolderHub)
            return
        }
        appInteractions.documents().presentResourcePicker(
            mode: mode,
            initialDelay: delay
        ) { resources in
            guard !vaultService.isLocked, !resources.isEmpty else {
                for r in resources where r.hasSecurityScope {
                    r.url.stopAccessingSecurityScopedResource()
                }
                return
            }
            switch mode {
            case .singleFile:
                workspace.openExternalSingleFiles(from: resources)
                liveServer.updateRootDirectory(workspace.rootURL)
            case .folder:
                let first = resources[0]
                workspace.switchWorkspaceFolder(to: first.url, hasSecurityScope: first.hasSecurityScope,
                                                canOpen: { !vaultService.isLocked }) {
                    liveServer.updateRootDirectory(workspace.rootURL)
                }
            case .zip:
                let first = resources[0]
                guard !workspace.isApplyingAgentCheckpoint else {
                    if first.hasSecurityScope { first.url.stopAccessingSecurityScopedResource() }
                    return
                }
                guard first.url.pathExtension.lowercased() == "zip" else {
                    workspace.openExternalSingleFiles(from: [first])
                    return
                }
                let zipURL = first.url
                let scoped = first.hasSecurityScope
                let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                Task { @MainActor () -> Void in
                    defer {
                        if scoped { zipURL.stopAccessingSecurityScopedResource() }
                    }
                    if let importedDir = await timelineService.importProjectZipAsync(from: zipURL, into: docsDir) {
                        guard !vaultService.isLocked else { return }
                        workspace.switchWorkspaceFolder(to: importedDir)
                        liveServer.updateRootDirectory(workspace.rootURL)
                        workspace.statusBannerMessage = preferences.tr(
                            "Đã giải nén & mở dự án: \(importedDir.lastPathComponent)",
                            "Extracted & opened project: {0}", values: ["\(importedDir.lastPathComponent)"])
                    } else if !timelineService.archiveStatusMessage.isEmpty {
                        workspace.statusBannerMessage = timelineService.archiveStatusMessage
                    }
                }
            case .themeJSON, .folderFilesCopy:
                break
            }
        }
    }

    private func currentDiagnosticsSummary() -> String {
        intelligence.diagnostics.prefix(20).map {
            "Line \($0.line) [\($0.severity == .error ? "ERROR" : "WARN")]: \($0.message)"
        }.joined(separator: "\n")
    }

    private func currentGitDiffSummary() -> String {
        gitService.changedFiles.prefix(20).map {
            "\($0.statusBadge) \($0.relativePath) (+\($0.addedLines)/-\($0.removedLines))"
        }.joined(separator: "\n")
    }

    private func agentExistingFileReader(_ relPath: String) -> String? {
        guard WorkspaceManager.isSafeRelativeSyncPath(relPath),
              !AgentContextSecretGuard.isSensitivePath(relPath) else { return nil }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let url = workspace.rootURL.appendingPathComponent(clean)
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let targetCanon = WorkspaceManager.canonicalPath(url)
        guard targetCanon.hasPrefix(rootCanon + "/"),
              !AgentContextSecretGuard.isSensitivePath(url.path),
              !AgentContextSecretGuard.isSensitivePath(targetCanon) else { return nil }
        if let tab = workspace.openTabs.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            return tab.isReadOnlyLargeFile ? nil : tab.content
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: 256 * 1024)
    }

    func dispatchFixWithAIPrompt(_ rawPrompt: String) {
        guard !vaultService.isLocked else { return }
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isFullScreenZenMode = false
            showRightAIPanel = true
        }
        guard !prompt.isEmpty else { return }
        aiService.activeChatMode = .agent
        if onDeviceAgent.isRunning || aiService.isThinking {
            aiService.enqueuePrompt(prompt, mode: .agent)
            return
        }
        if aiService.activeProfile?.format == .codexAccount {
            let active = workspace.activeTab
            let relPath = active.map { workspace.relativePath(for: $0.fileURL) }
            let diags = currentDiagnosticsSummary()
            let gitDiff = currentGitDiffSummary()
            let generationRoot = workspace.rootURL
            let rootPath = WorkspaceManager.canonicalPath(generationRoot)
            let memoryCtx = projectAgent.memory.context(maxCharacters: 10_000)
            let isSafeToShare: Bool = {
                guard let active else { return false }
                return !active.isReadOnlyLargeFile && !isSensitiveFileURL(active.fileURL)
            }()
            let safeActiveContent: String? = isSafeToShare ? active?.content : nil
            let snippet: String? = isSafeToShare ? workspace.selectedSnippetInActiveTab() : nil
            let tree = workspace.workspaceSummaryTree()
            let consoleOut = runner.consoleOutput
            Task {
                await projectAgent.activate(generationRoot)
                guard workspace.rootURL == generationRoot else { return }
                await aiService.sendPrompt(
                    userPrompt: prompt,
                    workspaceTree: tree,
                    activeFilePath: isSafeToShare ? relPath : nil,
                    activeFileContent: safeActiveContent,
                    selectedSnippet: snippet,
                    lastConsoleOutput: consoleOut,
                    diagnosticsSummary: diags,
                    gitDiffSummary: gitDiff,
                    workspaceRootPath: rootPath,
                    projectMemoryContext: memoryCtx,
                    existingFileReader: { rel in
                        agentExistingFileReader(rel)
                    }
                )
            }
        } else {
            onDeviceAgent.runUnifiedTurn(
                userPrompt: prompt,
                mode: .agent,
                attachedImages: [],
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: runner.consoleOutput,
                diagnosticsSummary: currentDiagnosticsSummary()
            )
        }
    }

    func fixDiagnosticWithAgent(_ diag: EditorDiagnostic) {
        guard !vaultService.isLocked, let active = workspace.activeTab else { return }
        guard !isSensitiveFileURL(active.fileURL) else { return }
        let relPath = workspace.relativePath(for: active.fileURL)
        let prompt = "/fix " + L10n.tr("Hãy sửa lỗi sau tại dòng \(diag.line) trong file \(relPath): \"\(diag.message)\".", "Fix this error on line {0} in {1}: {2}.", values: ["\(diag.line)", "\(relPath)", "\(diag.message)"]) + " <file_patch> / <file_edit>"
        dispatchFixWithAIPrompt(prompt)
    }

    func fixRawErrorWithAgent(_ rawError: String) {
        let active = workspace.activeTab
        let relPath: String? = active.flatMap { tab in
            isSensitiveFileURL(tab.fileURL) ? nil : workspace.relativePath(for: tab.fileURL)
        }
        let targetNote = relPath.map { L10n.tr("File hiện tại: \($0)", "Current file: {0}", values: ["\($0)"]) + "\n" } ?? ""
        let prompt = "/fix \(targetNote)" + L10n.tr("Phân tích lỗi bên dưới, xác định nguyên nhân gốc và đề xuất bản sửa hoàn chỉnh.", "Analyze the error below, identify the root cause and propose a complete fix.") + " <file_patch> / <file_edit>:\n```\n\(rawError)\n```"
        dispatchFixWithAIPrompt(prompt)
    }

    func runSelectionAIAction(slashCommand: String, instruction: String) {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        if isSensitiveFileURL(active.fileURL) {
            workspace.statusBannerMessage = preferences.tr(
                "Đã chặn gửi đoạn code từ tệp chứa bí mật (.env/key/cert) tới AI.",
                "Blocked sending selection from a sensitive file (.env/key/cert) to AI."
            )
            return
        }
        let relPath = workspace.relativePath(for: active.fileURL)
        let safeActiveContent: String? = active.content
        let snippet: String? = workspace.selectedSnippetInActiveTab()
        let capturedRoot = workspace.rootURL
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isFullScreenZenMode = false
            showRightAIPanel = true
        }
        let prompt = "\(slashCommand) @selection (\(relPath))\n\(instruction)"
        if aiService.isThinking || onDeviceAgent.isRunning {
            aiService.enqueuePrompt(prompt)
            return
        }
        let diags = currentDiagnosticsSummary()
        let gitDiff = currentGitDiffSummary()
        let rootPath = WorkspaceManager.canonicalPath(capturedRoot)
        let memoryCtx = projectAgent.memory.context(maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000)
        Task {
            guard !vaultService.isLocked, workspace.rootURL == capturedRoot else { return }
            await aiService.sendPrompt(
                userPrompt: prompt,
                workspaceTree: workspace.workspaceSummaryTree(),
                activeFilePath: relPath,
                activeFileContent: safeActiveContent,
                selectedSnippet: snippet,
                lastConsoleOutput: runner.consoleOutput,
                diagnosticsSummary: diags,
                gitDiffSummary: gitDiff,
                workspaceRootPath: rootPath,
                projectMemoryContext: memoryCtx,
                existingFileReader: { rel in
                    agentExistingFileReader(rel)
                }
            )
        }
    }

    func isTheosBuildContext(activeTab: OpenTab) -> Bool {
        // Scripts and preview documents must not trigger a project build just because
        // a Theos Makefile exists in a parent directory.
        guard SmartRunRouting.usesTheos(entry: activeTab.fileURL.path, projectIsTheos: true) else { return false }
        let ext = activeTab.fileURL.pathExtension.lowercased()
        if ["x", "xm", "xi", "xmi"].contains(ext) { return true }
        return SmartRunRouting.usesTheos(entry: activeTab.fileURL.path, projectIsTheos:
            theosService.resolveTheosProjectRoot(activeFileURL: activeTab.fileURL, workspaceRoot: workspace.rootURL) != nil)
    }

    func isXtoolBuildContext(activeTab: OpenTab) -> Bool {
        let lowerName = activeTab.fileURL.lastPathComponent.lowercased()
        if lowerName == "xtool.yml" {
            return true
        }
        if lowerName == "package.swift" && xtoolService.isXtoolWorkspace(workspace.rootURL) {
            return true
        }
        return activeTab.language == .swift && xtoolService.isXtoolWorkspace(workspace.rootURL)
    }
}
