import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 8. Actions, Dispatch, Session Controls & Safety Guards

    func dismissKeyboard() {
        StudioKeyboardDismiss.dismiss()
    }

    func startFreshChat() {
        dismissKeyboard()
        stopActiveGeneration()
        aiService.createNewSession()
        onDeviceAgent.activePlan = nil
        onDeviceAgent.clearLastRunSummary()
        onDeviceAgent.clearLiveTodoItems()
        statusNotice = nil
        autoFollowBottom = true
        refreshContextBudget()
    }

    func refreshWorkspaceCache() {
        workspaceCacheTask?.cancel()
        cachedWorkspaceTree = ""
        cachedRelativeFilePaths = []
        let urls = workspace.flattenFiles(in: workspace.fileTree)
        let root = workspace.rootURL
        workspaceCacheTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                let paths = WorkspaceManager.relativePaths(for: urls, under: root)
                var lines = paths.prefix(300).map { "- \($0)" }
                if paths.count > 300 { lines.append("- ... (+\(paths.count - 300) more files)") }
                let tree = lines.isEmpty ? "(Empty workspace)" : lines.joined(separator: "\n")
                return (tree, paths.filter { !AgentContextSecretGuard.isSensitivePath($0) })
            }
            let result = await withTaskCancellationHandler(operation: {
                await worker.value
            }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, workspace.rootURL == root else { return }
            cachedWorkspaceTree = result.0
            cachedRelativeFilePaths = result.1
            workspaceCacheTask = nil
            refreshContextBudget()
        }
    }

    func stopActiveGeneration() {
        if onDeviceAgent.isRunning || aiService.isThinking || aiService.streamState.isStreaming {
            suppressNextQueueDrain = true
        }
        appInteractions.speech().stop()
        if onDeviceAgent.isRunning {
            onDeviceAgent.stop()
        }
        aiService.stopGenerating()
    }

    func queueOrPresentNoticeAlert(title: String, message: String) {
        let alert = AgentPanelAlert.notice(title: title, message: message)
        let elapsedSinceDismiss = Date().timeIntervalSince(lastAlertDismissedAt)
        if activeAlert == nil && elapsedSinceDismiss >= 0.35 {
            activeAlert = alert
            return
        }
        pendingFollowUpAlert = alert
        if activeAlert == nil {
            schedulePendingFollowUpAlertFlush()
        }
    }

    func schedulePendingFollowUpAlertFlush() {
        guard pendingFollowUpAlert != nil else { return }
        followUpAlertTask?.cancel()
        let originRoot = workspace.rootURL
        let remainingDelay = max(0.05, 0.35 - Date().timeIntervalSince(lastAlertDismissedAt))
        let delayNs = UInt64(remainingDelay * 1_000_000_000)
        followUpAlertTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
            guard !Task.isCancelled,
                  workspace.rootURL == originRoot,
                  activeAlert == nil,
                  let nextAlert = pendingFollowUpAlert else {
                return
            }
            pendingFollowUpAlert = nil
            followUpAlertTask = nil
            activeAlert = nextAlert
        }
    }

    func handleBusyTransition() {
        let currentlyBusy = isBusy
        defer { wasBusyForAutoSpeak = currentlyBusy }
        guard wasBusyForAutoSpeak && !currentlyBusy else { return }
        guard appInteractions.speech().handsFreeAutoSpeak else { return }
        guard let latestAssistant = aiService.messages.last,
              latestAssistant.role == .assistant,
              !latestAssistant.isStreaming,
              latestAssistant.id != lastAutoSpokenMessageID else {
            return
        }
        let trimmed = latestAssistant.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastAutoSpokenMessageID = latestAssistant.id
        appInteractions.speech().speak(
            messageID: latestAssistant.id,
            text: trimmed,
            isVietnamese: isVN
        )
    }

    func drainQueuedPromptIfIdle() {
        guard !aiService.isThinking, !onDeviceAgent.isRunning, !isSubmittingPrompt else { return }
        if suppressNextQueueDrain {
            suppressNextQueueDrain = false
            return
        }
        guard let next = aiService.dequeueNextPrompt() else { return }
        Task { @MainActor in
            guard !aiService.isThinking, !onDeviceAgent.isRunning else { return }
            aiService.activeChatMode = next.mode
            executePrompt(next.text, mode: next.mode, images: [])
        }
    }

    func performCompactConversation() {
        guard !isBusy else { return }
        if aiService.compactActiveConversation(keepRecent: 6) != nil {
            refreshContextBudget()
            statusNotice = preferences.tr(
                "Đã nén lịch sử cũ vào bộ nhớ tóm tắt để giảm token.",
                "Compacted earlier turns into memory summary to free context tokens."
            )
        } else {
            statusNotice = preferences.tr(
                "Cuộc hội thoại hiện còn ngắn (≤ 6 lượt), chưa cần nén.",
                "Conversation is still short (≤ 6 turns); nothing to compact yet."
            )
        }
    }

    func handleEditAndResend(message: AIChatMessage) {
        guard !isBusy, message.role == .user else { return }
        let savedImages = message.attachedImages
        let previousSessionID = aiService.activeSessionID
        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        if let originalText = aiService.prepareEditAndResend(messageID: message.id) {
            let sessionChanged = (previousSessionID != aiService.activeSessionID)
            if sessionChanged {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 25_000_000)
                    guard aiService.activeSessionID == nil else { return }
                    editDraftText = originalText
                    editDraftImages = savedImages
                }
            } else {
                editDraftText = originalText
                editDraftImages = savedImages
            }
            refreshContextBudget()
        }
    }

    func handleRegenerate(assistantMessage: AIChatMessage) {
        guard !isBusy, assistantMessage.role == .assistant else { return }
        guard let assistantIndex = aiService.messages.firstIndex(where: { $0.id == assistantMessage.id }) else {
            return
        }
        var userIdx = assistantIndex - 1
        while userIdx >= 0 && aiService.messages[userIdx].role != .user {
            userIdx -= 1
        }
        guard userIdx >= 0 else { return }

        let targetUserMsg = aiService.messages[userIdx]
        let savedImages = targetUserMsg.attachedImages
        let targetMode = targetUserMsg.modeRaw.flatMap(AgentChatMode.init(rawValue:)) ?? aiService.activeChatMode

        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        if let promptText = aiService.prepareEditAndResend(messageID: targetUserMsg.id) {
            suppressNextQueueDrain = false
            executePrompt(promptText, mode: targetMode, images: savedImages)
        }
    }

    func rollbackLastAgentRun() {
        guard !appInteractions.isLocked() else { return }
        guard !isBusy, !isRollingBackLastRun, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
            return
        }
        let checkpointIDs = onDeviceAgent.lastRunCheckpointIDs
        guard !checkpointIDs.isEmpty else {
            onDeviceAgent.clearLastRunSummary()
            return
        }

        isRollingBackLastRun = true
        let originRoot = workspace.rootURL
        let originCanon = WorkspaceManager.canonicalPath(originRoot)
        Task {
            defer { isRollingBackLastRun = false }
            await projectAgent.activate(originRoot)
            guard !appInteractions.isLocked(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                return
            }
            var restoredIDs: [UUID] = []
            for cpID in checkpointIDs {
                if appInteractions.isLocked()
                    || WorkspaceManager.canonicalPath(workspace.rootURL) != originCanon {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    return
                }
                if projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .restored {
                    restoredIDs.append(cpID)
                    continue
                }
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                let postState = projectAgent.checkpoints.first(where: { $0.id == cpID })?.state
                if postState == .restored {
                    restoredIDs.append(cpID)
                }
                if appInteractions.isLocked()
                    || WorkspaceManager.canonicalPath(workspace.rootURL) != originCanon {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    return
                }
                if let err = projectAgent.errorMessage, !err.isEmpty {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    statusNotice = preferences.tr(
                        "Không thể hoàn tác hoàn toàn: \(err)",
                        "Rollback stopped due to error: {0}", values: ["\(err)"])
                    return
                }
                guard postState == .restored else {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    statusNotice = preferences.tr(
                        "Không thể hoàn tác một checkpoint (chưa lưu được tab hoặc dự án đang bận).",
                        "Could not roll back a checkpoint (unsaved tab or project busy)."
                    )
                    return
                }
            }
            if !restoredIDs.isEmpty {
                reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
            }
            guard !appInteractions.isLocked(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                return
            }
            onDeviceAgent.clearLastRunSummary()
            statusNotice = preferences.tr(
                "Đã hoàn tác toàn bộ thay đổi của lần chạy Agent vừa rồi.",
                "Rolled back all changes from the last Agent run."
            )
        }
    }

    func executeApprovedPlan(_ plan: AgentExecutionPlan, sourceMessageID: UUID?) {
        guard !isBusy else { return }
        var approved = plan
        approved.isApproved = true
        onDeviceAgent.activePlan = approved
        let resolvedMessageID = sourceMessageID
            ?? aiService.messages.last(where: { $0.executionPlan?.id == plan.id })?.id
        if let targetMessageID = resolvedMessageID {
            aiService.mutateMessage(targetMessageID) { msg in
                msg.executionPlan = approved
            }
        }
        aiService.activeChatMode = .agent
        suppressNextQueueDrain = false

        let stepsList = approved.steps.enumerated().map { idx, step in
            let detailSuffix = step.detail.isEmpty ? "" : " — \(step.detail)"
            return "\(idx + 1). \(step.title)\(detailSuffix)"
        }.joined(separator: "\n")
        let filesLine = approved.targetFiles.isEmpty
            ? ""
            : "\nTarget files: \(approved.targetFiles.joined(separator: ", "))"

        let executionPrompt = """
        Execute the approved plan "\(approved.title)" step by step in Agent mode.\(filesLine)

        Steps:
        \(stepsList)
        """
        executePrompt(executionPrompt, mode: .agent, images: [])
    }

    func executePrompt(
        _ rawText: String,
        mode: AgentChatMode,
        images: [AIAttachmentImage],
        forceAutonomousFixLoop: Bool = false
    ) {
        guard !isSubmittingPrompt else { return }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Intercept local slash commands in ALL modes (Ask / Plan / Agent)
        if images.isEmpty {
            let low = trimmed.lowercased()
            if low == "/config" || low == "/model" {
                dismissKeyboard()
                activeSheet = .config
                return
            }
            if low == "/quota" || low == "/usage" {
                dismissKeyboard()
                activeSheet = .quotaUsage
                return
            }
            if low == "/memory" {
                dismissKeyboard()
                activeSheet = .memoryManager
                return
            }
            if low == "/checkpoints" || low == "/sshtest" {
                dismissKeyboard()
                activeSheet = .projectTools(initialCommand: nil)
                return
            }
            if low == "/compact" {
                performCompactConversation()
                return
            }
        }

        guard !trimmed.isEmpty || !images.isEmpty else { return }
        appInteractions.speech().stop()
        isSubmittingPrompt = true
        autoFollowBottom = true
        forceScrollToBottomNonce &+= 1

        let usesCodexBridge = (aiService.activeProfile?.format == .codexAccount)

        if (mode == .agent || mode == .plan) && !usesCodexBridge {
            let diagSummary = buildDiagnosticsSummary()
            let lastOut = runner.consoleOutput
            onDeviceAgent.runUnifiedTurn(
                userPrompt: trimmed,
                mode: mode,
                attachedImages: images,
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: lastOut,
                diagnosticsSummary: diagSummary,
                forceAutonomousFixLoop: forceAutonomousFixLoop
            )
            isSubmittingPrompt = false
        } else {
            submitDirectChatPrompt(trimmed, images: images)
        }
    }

    private func safeActiveTabContext(expectedRoot: URL) -> (path: String, content: String?, snippet: String?)? {
        guard workspace.rootURL == expectedRoot,
              let tab = workspace.activeTab,
              let insideRel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
            return nil
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: tab.fileURL.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            return nil
        }
        let stdRoot = expectedRoot.standardizedFileURL.path
        let stdPrefix = stdRoot.hasSuffix("/") ? stdRoot : (stdRoot + "/")
        let stdTarget = tab.fileURL.standardizedFileURL.path
        if stdTarget.hasPrefix(stdPrefix) {
            let lexRel = String(stdTarget.dropFirst(stdPrefix.count))
            if !lexRel.isEmpty {
                if WorkspaceManager.hasSymlinkInRelativeChain(lexRel, under: expectedRoot)
                    || AgentContextSecretGuard.isSensitivePath(lexRel) {
                    return nil
                }
            }
        }
        guard !WorkspaceManager.hasSymlinkInRelativeChain(insideRel, under: expectedRoot) else {
            return nil
        }
        let canonTarget = WorkspaceManager.canonicalPath(tab.fileURL)
        guard !AgentContextSecretGuard.isSensitivePath(insideRel),
              !AgentContextSecretGuard.isSensitivePath(canonTarget),
              !AgentContextSecretGuard.isSensitivePath(tab.fileURL.path),
              !AgentContextSecretGuard.isSensitivePath(tab.title) else {
            return nil
        }
        if tab.isReadOnlyLargeFile {
            return (path: insideRel, content: nil, snippet: nil)
        }
        return (
            path: insideRel,
            content: tab.content,
            snippet: workspace.selectedSnippetInActiveTab()
        )
    }

    private func submitDirectChatPrompt(_ text: String, images: [AIAttachmentImage] = []) {
        let generationRoot = workspace.rootURL
        let safeActive = safeActiveTabContext(expectedRoot: generationRoot)
        let activePath = safeActive?.path
        let activeCode = safeActive?.content
        let snippet = safeActive?.snippet
        let tree = cachedWorkspaceTree.isEmpty ? workspace.workspaceSummaryTree() : cachedWorkspaceTree
        let lastOut = runner.consoleOutput
        let diagText = buildDiagnosticsSummary()

        let gitText: String = {
            guard let git = gitService, !git.changedFiles.isEmpty else { return "" }
            return "Branch: \(git.currentBranch)\n"
                + git.changedFiles.prefix(15).map {
                    "[\($0.statusBadge)] \($0.relativePath) (+\($0.addedLines)/-\($0.removedLines))"
                }.joined(separator: "\n")
        }()

        Task {
            defer { isSubmittingPrompt = false }
            await projectAgent.activate(generationRoot)
            guard workspace.rootURL == generationRoot else { return }
            await projectAgent.record("request", text, project: generationRoot)
            await aiService.sendPrompt(
                userPrompt: text,
                workspaceTree: tree,
                activeFilePath: activePath,
                activeFileContent: activeCode,
                selectedSnippet: snippet,
                lastConsoleOutput: lastOut,
                attachedImages: images,
                diagnosticsSummary: diagText,
                gitDiffSummary: gitText,
                workspaceRootPath: WorkspaceManager.canonicalPath(generationRoot),
                projectMemoryContext: projectAgent.memory.context(
                    maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
                ),
                existingFileReader: { relPath in
                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                }
            )
            if workspace.rootURL == generationRoot,
               let reply = aiService.messages.last,
               reply.role == .assistant,
               !reply.isStreaming {
                if let plan = reply.executionPlan {
                    onDeviceAgent.activePlan = plan
                }
                let paths = reply.proposedEdits.map(\.relativePath).joined(separator: ", ")
                await projectAgent.record(
                    "agent response",
                    String(reply.text.prefix(1800)) + "\nProposed files: " + paths,
                    project: generationRoot
                )
            }
        }
    }

    func buildDiagnosticsSummary() -> String {
        guard let intel = intelligence, !intel.diagnostics.isEmpty else { return "" }
        return intel.diagnostics.prefix(20).map {
            "Line \($0.line) [\($0.severity)]: \($0.message)"
        }.joined(separator: "\n")
    }

    func safeExistingFileReader(_ relPath: String, expectedRoot: URL) -> String? {
        guard workspace.rootURL == expectedRoot else { return nil }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !clean.isEmpty,
              WorkspaceManager.isSafeRelativeSyncPath(relPath),
              WorkspaceManager.isSafeRelativeSyncPath(clean),
              !WorkspaceManager.hasSymlinkInRelativeChain(clean, under: workspace.rootURL),
              !AgentContextSecretGuard.isSensitivePath(relPath),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return nil
        }
        let url = workspace.rootURL.appendingPathComponent(clean)
        let canonRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let canonTarget = WorkspaceManager.canonicalPath(url)
        let rootPrefix = canonRoot.hasSuffix("/") ? canonRoot : (canonRoot + "/")
        guard canonTarget.hasPrefix(rootPrefix) else { return nil }
        let canonicalRel = String(canonTarget.dropFirst(rootPrefix.count))
        guard !canonicalRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(canonicalRel),
              !AgentContextSecretGuard.isSensitivePath(canonTarget) else {
            return nil
        }
        if let tab = workspace.openTabs.first(where: {
            $0.fileURL.standardizedFileURL == url.standardizedFileURL
                || WorkspaceManager.canonicalPath($0.fileURL) == canonTarget
        }) {
            return tab.isReadOnlyLargeFile ? nil : tab.content
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: 256 * 1024)
    }
}
