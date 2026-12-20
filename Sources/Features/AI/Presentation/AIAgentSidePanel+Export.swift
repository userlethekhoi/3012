import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    func exportSessionToMarkdown(sessionID: UUID) {
        guard let exported = aiService.exportSessionMarkdown(sessionID: sessionID) else {
            statusNotice = preferences.tr(
                "Không tìm thấy nội dung đoạn chat để xuất Markdown.",
                "No chat content found to export as Markdown."
            )
            return
        }

        guard !workspace.isApplyingAgentCheckpoint else {
            UIPasteboard.general.string = exported.markdown
            statusNotice = preferences.tr(
                "Đã sao chép Markdown vào bộ nhớ tạm (workspace đang áp dụng Checkpoint).",
                "Copied Markdown to clipboard (workspace is currently applying a Checkpoint)."
            )
            return
        }

        do {
            let safeTarget = try uniqueSafeExportTarget(filename: exported.filename, in: workspace.rootURL)
            try TextFileTransaction.write(exported.markdown, to: safeTarget.url)
            workspace.reloadTree()
            UIPasteboard.general.string = exported.markdown
            statusNotice = preferences.tr(
                "Đã xuất \(safeTarget.relativePath) và sao chép Markdown vào bộ nhớ tạm.",
                "Exported {0} and copied Markdown to clipboard.", values: ["\(safeTarget.relativePath)"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                presentMarkdownShareSheet(fileURL: safeTarget.url)
            }
        } catch {
            UIPasteboard.general.string = exported.markdown
            statusNotice = preferences.tr(
                "Đã sao chép Markdown vào bộ nhớ tạm (không ghi được file: \(error.localizedDescription)).",
                "Copied Markdown to clipboard (could not write file: {0}).", values: ["\(error.localizedDescription)"])
        }
    }

    private func sanitizedExportFilename(_ raw: String) -> String {
        let leaf = (raw.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let filteredScalars = leaf.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v >= 0x20 && v != 0x7F && scalar != "/" && scalar != "\\" && scalar != ":"
        }
        var cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            cleaned = "chat-export.md"
        }
        if (cleaned as NSString).pathExtension.isEmpty {
            cleaned += ".md"
        }
        return cleaned
    }

    private func uniqueSafeExportTarget(filename: String, in root: URL) throws -> (url: URL, relativePath: String) {
        let fm = FileManager.default
        let safeFile = sanitizedExportFilename(filename)
        let exportsDirRel = "exports"
        guard !WorkspaceManager.hasSymlinkInRelativeChain(exportsDirRel, under: root) else {
            throw ProjectAgentFailure.invalidPath(exportsDirRel)
        }
        let exportsDirURL = try ProjectFileAccess.target(exportsDirRel, root: root)
        if let attrs = try? fm.attributesOfItem(atPath: exportsDirURL.path),
           (attrs[.type] as? FileAttributeType) != .typeDirectory {
            throw ProjectAgentFailure.invalidPath(exportsDirRel)
        }

        let baseName = (safeFile as NSString).deletingPathExtension
        let ext = (safeFile as NSString).pathExtension.isEmpty ? "md" : (safeFile as NSString).pathExtension
        var candidates: [String] = ["\(exportsDirRel)/\(safeFile)"]
        for suffix in 2...999 {
            candidates.append("\(exportsDirRel)/\(baseName)-\(suffix).\(ext)")
        }
        candidates.append("\(exportsDirRel)/\(baseName)-\(Int(Date().timeIntervalSince1970)).\(ext)")

        for candidateRel in candidates {
            guard WorkspaceManager.isSafeRelativeSyncPath(candidateRel),
                  !WorkspaceManager.hasSymlinkInRelativeChain(candidateRel, under: root),
                  !AgentContextSecretGuard.isSensitivePath(candidateRel) else {
                continue
            }
            let candidateURL = try ProjectFileAccess.target(candidateRel, root: root)
            let alreadyExists = fm.fileExists(atPath: candidateURL.path)
                || (try? fm.attributesOfItem(atPath: candidateURL.path)) != nil
            if !alreadyExists {
                return (url: candidateURL, relativePath: candidateRel)
            }
        }
        throw ProjectAgentFailure.invalidPath("\(exportsDirRel)/\(safeFile)")
    }

    private func presentMarkdownShareSheet(fileURL: URL, attempt: Int = 0) {
        guard !appInteractions.isLocked() else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let rootVC = activeScene?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? activeScene?.windows.first?.rootViewController else {
            return
        }
        var topVC = rootVC
        while let presented = topVC.presentedViewController, !presented.isBeingDismissed {
            topVC = presented
        }
        if topVC.presentedViewController != nil || topVC.isBeingDismissed || topVC.isBeingPresented {
            guard attempt < 3 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard !appInteractions.isLocked() else { return }
                presentMarkdownShareSheet(fileURL: fileURL, attempt: attempt + 1)
            }
            return
        }
        guard !appInteractions.isLocked() else { return }
        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = topVC.view
            popover.sourceRect = CGRect(
                x: topVC.view.bounds.midX,
                y: topVC.view.bounds.midY,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }
        topVC.present(activityVC, animated: true)
    }

    private enum LiveFileSnapshotState {
        case content(String)
        case missing
        case unreadableOrUnsafe
    }

    private func safeLiveFileSnapshot(for relPath: String, expectedRoot: URL) -> LiveFileSnapshotState {
        let canonRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard canonRoot == WorkspaceManager.canonicalPath(expectedRoot) else { return .unreadableOrUnsafe }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !clean.isEmpty,
              WorkspaceManager.isSafeRelativeSyncPath(relPath),
              WorkspaceManager.isSafeRelativeSyncPath(clean),
              !WorkspaceManager.hasSymlinkInRelativeChain(clean, under: workspace.rootURL),
              !AgentContextSecretGuard.isSensitivePath(relPath),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return .unreadableOrUnsafe
        }
        let url = workspace.rootURL.appendingPathComponent(clean)
        let canonTarget = WorkspaceManager.canonicalPath(url)
        let rootPrefix = canonRoot.hasSuffix("/") ? canonRoot : (canonRoot + "/")
        guard canonTarget.hasPrefix(rootPrefix) else { return .unreadableOrUnsafe }
        let canonicalRel = String(canonTarget.dropFirst(rootPrefix.count))
        guard !canonicalRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(canonicalRel),
              !AgentContextSecretGuard.isSensitivePath(canonTarget) else {
            return .unreadableOrUnsafe
        }
        if let tab = workspace.openTabs.first(where: {
            $0.fileURL.standardizedFileURL == url.standardizedFileURL
                || WorkspaceManager.canonicalPath($0.fileURL) == canonTarget
        }) {
            return tab.isReadOnlyLargeFile ? .unreadableOrUnsafe : .content(tab.content)
        }
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) != 0 {
            return errno == ENOENT ? .missing : .unreadableOrUnsafe
        }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            return .unreadableOrUnsafe
        }
        guard let diskText = TextFileTransaction.readSnapshot(at: url, maxBytes: 2 * 1024 * 1024) else {
            return .unreadableOrUnsafe
        }
        return .content(diskText)
    }

    private func checkpointAffectedPaths(for checkpointIDs: [UUID], root: URL) -> Set<String> {
        let checkpointsDir = WorkspaceManager.metaDirectory(for: root)
            .appendingPathComponent("agent", isDirectory: true)
            .appendingPathComponent("checkpoints", isDirectory: true)
        let decoder = JSONDecoder()
        var paths = Set<String>()
        for cpID in checkpointIDs {
            let fileURL = checkpointsDir.appendingPathComponent(cpID.uuidString + ".json")
            guard let data = try? Data(contentsOf: fileURL),
                  let cp = try? decoder.decode(ProjectCheckpoint.self, from: data) else {
                continue
            }
            for change in cp.changes {
                let normalized = change.path
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                if !normalized.isEmpty {
                    paths.insert(normalized)
                }
            }
        }
        return paths
    }

    func reconcilePendingEditsAfterCheckpointRestore(
        restoredCheckpointIDs: [UUID],
        root: URL
    ) {
        let canonicalRoot = WorkspaceManager.canonicalPath(root)
        guard !restoredCheckpointIDs.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == canonicalRoot else { return }
        let restoredIDSet = Set(restoredCheckpointIDs)
        let restoredPaths = checkpointAffectedPaths(for: restoredCheckpointIDs, root: root)

        let candidateMessageIDs = aiService.messages.compactMap { msg -> UUID? in
            let referencesRestoredCP =
                (msg.messageCheckpointID.map { restoredIDSet.contains($0) } ?? false)
                || msg.messageCheckpointIDs.contains(where: { restoredIDSet.contains($0) })
                || msg.proposedEdits.contains(where: { edit in
                    edit.checkpointID.map { restoredIDSet.contains($0) } ?? false
                })
            let hasMatchingPending = msg.proposedEdits.contains { edit in
                guard edit.state == .pending,
                      (edit.workspacePath == nil || edit.workspacePath == canonicalRoot) else {
                    return false
                }
                if restoredPaths.isEmpty {
                    return referencesRestoredCP
                }
                let normalized = edit.relativePath
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                return restoredPaths.contains(normalized)
            }
            return (referencesRestoredCP || hasMatchingPending) ? msg.id : nil
        }

        var snapshotCache: [String: LiveFileSnapshotState] = [:]
        for targetMsgID in candidateMessageIDs {
            aiService.mutateMessage(targetMsgID) { msg in
                let messageReferencedRestoredCP =
                    (msg.messageCheckpointID.map { restoredIDSet.contains($0) } ?? false)
                    || msg.messageCheckpointIDs.contains(where: { restoredIDSet.contains($0) })
                    || msg.proposedEdits.contains(where: { edit in
                        edit.checkpointID.map { restoredIDSet.contains($0) } ?? false
                    })

                msg.messageCheckpointIDs.removeAll { restoredIDSet.contains($0) }
                if let singleCP = msg.messageCheckpointID, restoredIDSet.contains(singleCP) {
                    msg.messageCheckpointID = msg.messageCheckpointIDs.last
                }

                for idx in msg.proposedEdits.indices {
                    if let cpID = msg.proposedEdits[idx].checkpointID, restoredIDSet.contains(cpID) {
                        msg.proposedEdits[idx].checkpointID = nil
                        if msg.proposedEdits[idx].state == .applied {
                            msg.proposedEdits[idx].state = .pending
                        }
                    }

                    let edit = msg.proposedEdits[idx]
                    guard edit.state == .pending,
                          (edit.workspacePath == nil || edit.workspacePath == canonicalRoot) else {
                        continue
                    }

                    let normalizedPath = edit.relativePath
                        .replacingOccurrences(of: "\\", with: "/")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    let targetsRestoredFile = restoredPaths.contains(normalizedPath)
                        || (restoredPaths.isEmpty && messageReferencedRestoredCP)
                    guard targetsRestoredFile else { continue }

                    let snapshot: LiveFileSnapshotState
                    if let cached = snapshotCache[normalizedPath] {
                        snapshot = cached
                    } else {
                        let live = safeLiveFileSnapshot(for: edit.relativePath, expectedRoot: root)
                        snapshotCache[normalizedPath] = live
                        snapshot = live
                    }

                    switch snapshot {
                    case .unreadableOrUnsafe:
                        msg.proposedEdits[idx].state = .rejected
                        msg.proposedEdits[idx].checkpointID = nil
                    case .missing:
                        if edit.previousContent != nil {
                            var refreshed = AgentProposedEdit(
                                relativePath: edit.relativePath,
                                oldContent: nil,
                                newContent: edit.newContent,
                                checkpointID: nil
                            )
                            refreshed.workspacePath = edit.workspacePath ?? canonicalRoot
                            msg.proposedEdits[idx] = refreshed
                        }
                    case .content(let liveContent):
                        if edit.previousContent == liveContent {
                            continue
                        } else if liveContent == edit.newContent {
                            msg.proposedEdits[idx].state = .rejected
                            msg.proposedEdits[idx].checkpointID = nil
                        } else {
                            var refreshed = AgentProposedEdit(
                                relativePath: edit.relativePath,
                                oldContent: liveContent,
                                newContent: edit.newContent,
                                checkpointID: nil
                            )
                            refreshed.workspacePath = edit.workspacePath ?? canonicalRoot
                            msg.proposedEdits[idx] = refreshed
                        }
                    }
                }
            }
        }
    }

    func undoAppliedEdit(messageID: UUID, edit: AgentProposedEdit) {
        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        if let cpID = edit.checkpointID {
            let originRoot = workspace.rootURL
            Task {
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                let stillApplied = projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied
                if projectAgent.errorMessage == nil && !stillApplied {
                    let affectedMessageIDs = aiService.messages
                        .filter { msg in
                            msg.id == messageID
                                || msg.proposedEdits.contains(where: { $0.checkpointID == cpID })
                                || msg.messageCheckpointID == cpID
                                || msg.messageCheckpointIDs.contains(cpID)
                        }
                        .map(\.id)
                    for targetMsgID in affectedMessageIDs {
                        aiService.mutateMessage(targetMsgID) { msg in
                            for idx in msg.proposedEdits.indices {
                                if msg.proposedEdits[idx].checkpointID == cpID
                                    || (targetMsgID == messageID && msg.proposedEdits[idx].id == edit.id) {
                                    msg.proposedEdits[idx].state = .pending
                                    msg.proposedEdits[idx].checkpointID = nil
                                }
                            }
                            msg.messageCheckpointIDs.removeAll { $0 == cpID }
                            if msg.messageCheckpointID == cpID {
                                msg.messageCheckpointID = msg.messageCheckpointIDs.last
                            }
                        }
                    }
                    reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: [cpID], root: originRoot)
                } else if let err = projectAgent.errorMessage, !err.isEmpty {
                    statusNotice = err
                }
            }
        } else {
            let root = workspace.rootURL
            workspace.afterBaseline {
                guard workspace.rootURL == root else { return }
                aiService.revertAppliedEdit(
                    messageID: messageID,
                    editID: edit.id,
                    restoreHandler: { targetEdit in
                        workspace.applyProposedAgentEdit(targetEdit, reverting: true)
                    }
                )
            }
        }
    }

    func promptTimeTravel(to msg: AIChatMessage) {
        let originRoot = workspace.rootURL
        let originSessionID = aiService.activeSessionID
        Task { @MainActor in
            await projectAgent.activate(originRoot)
            guard workspace.rootURL == originRoot,
                  aiService.activeSessionID == originSessionID else {
                return
            }
            var targetCheckpointIDs = Set<UUID>()
            if let targetIdx = aiService.messages.firstIndex(where: { $0.id == msg.id }) {
                let trailing = aiService.messages[(targetIdx + 1)...]
                for laterMsg in trailing {
                    targetCheckpointIDs.formUnion(laterMsg.messageCheckpointIDs)
                    if let cpID = laterMsg.messageCheckpointID {
                        targetCheckpointIDs.insert(cpID)
                    }
                    for edit in laterMsg.proposedEdits where edit.state == .applied {
                        if let cpID = edit.checkpointID {
                            targetCheckpointIDs.insert(cpID)
                        }
                    }
                }
            }
            let checkpointsToRestore: [UUID] = projectAgent.checkpoints
                .filter { $0.state == .applied && targetCheckpointIDs.contains($0.id) }
                .map(\.id)

            let preview = String(msg.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            activeAlert = .confirmTimeTravel(
                messageID: msg.id,
                checkpointIDs: checkpointsToRestore,
                preview: preview.isEmpty ? "…" : preview,
                originSessionID: originSessionID
            )
        }
    }

    func performTimeTravel(
        toMessageID messageID: UUID,
        checkpointIDs: [UUID],
        originSessionID: UUID?
    ) {
        guard !appInteractions.isLocked() else { return }
        guard aiService.activeSessionID == originSessionID else { return }
        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
            statusNotice = preferences.tr(
                "Đang có thao tác checkpoint khác — vui lòng đợi xong rồi thử lại.",
                "Another checkpoint operation is in progress — please try again shortly."
            )
            return
        }
        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        let originRoot = workspace.rootURL
        let originCanon = WorkspaceManager.canonicalPath(originRoot)
        Task {
            guard !appInteractions.isLocked(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon,
                  aiService.activeSessionID == originSessionID else {
                return
            }
            var restoredIDs: [UUID] = []
            for cpID in checkpointIDs {
                guard !appInteractions.isLocked(),
                      WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    return
                }
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                if let err = projectAgent.errorMessage, !err.isEmpty {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    guard !appInteractions.isLocked() else { return }
                    queueOrPresentNoticeAlert(
                        title: preferences.tr("Không thể khôi phục Checkpoint", "Checkpoint Restore Failed"),
                        message: preferences.tr(
                            "Đã dừng Time-Travel để bảo vệ lịch sử hội thoại và dữ liệu:\n\(err)",
                            "Time-Travel aborted to protect chat history and files:\n{0}", values: ["\(err)"])
                    )
                    if aiService.activeSessionID == originSessionID {
                        statusNotice = err
                    }
                    return
                }
                if projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    guard !appInteractions.isLocked() else { return }
                    let msg = preferences.tr(
                        "Không thể khôi phục một checkpoint (chưa lưu được tab hoặc dự án đang bận). Đã hủy Time-Travel để giữ nguyên lịch sử.",
                        "Could not restore a checkpoint (unsaved tab or project busy). Time-Travel aborted to preserve chat history."
                    )
                    queueOrPresentNoticeAlert(
                        title: preferences.tr("Không thể khôi phục Checkpoint", "Checkpoint Restore Failed"),
                        message: msg
                    )
                    if aiService.activeSessionID == originSessionID {
                        statusNotice = msg
                    }
                    return
                }
                restoredIDs.append(cpID)
            }
            guard !appInteractions.isLocked(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                if !restoredIDs.isEmpty {
                    reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                }
                return
            }
            if let targetSessionID = originSessionID {
                aiService.truncateMessages(toIncluding: messageID, inSession: targetSessionID)
            } else if aiService.activeSessionID == nil {
                aiService.truncateMessages(toIncluding: messageID)
            }
            if !restoredIDs.isEmpty {
                reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
            }
            if aiService.activeSessionID == originSessionID {
                refreshContextBudget()
                statusNotice = preferences.tr(
                    "Đã quay lại mốc hội thoại đã chọn.",
                    "Restored conversation to the selected checkpoint."
                )
            }
        }
    }

    func forkThread(from msg: AIChatMessage) {
        stopActiveGeneration()
        if aiService.forkSession(fromMessageID: msg.id) != nil {
            onDeviceAgent.activePlan = nil
            refreshContextBudget()
            statusNotice = preferences.tr(
                "Đã rẽ nhánh sang phiên chat mới từ mốc này.",
                "Forked into a new chat thread from this message."
            )
        }
    }

    func isActiveProfileBusinessIsolated() -> Bool {
        guard let active = aiService.activeProfile else { return false }
        if aiService.isProfileBusinessIsolated(active) { return true }
        if active.format == .codexAccount {
            let selectedID = active.codexWorkspaceID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
            let selectedWS = codexAccount.workspaceCatalog?.workspaces.first(where: { $0.id == selectedID })
            let classification = codexWorkspaceClassification(
                workspace: selectedWS,
                planType: codexAccount.status?.account?.planType
            )
            return classification == .business || classification == .edu
        }
        return false
    }

    func triggerCrossModelReview(for edits: [AgentProposedEdit]) {
        guard !edits.isEmpty, !isReviewingAlternateModel else { return }

        if isActiveProfileBusinessIsolated(), let active = aiService.activeProfile {
            activeAlert = .notice(
                title: preferences.tr("Bị chặn bởi Cách ly Business/Edu", "Blocked by Business/Edu Isolation"),
                message: preferences.tr(
                    "Bạn đang dùng Workspace Business/Edu (\(active.localWorkspaceName ?? active.name)). Để bảo mật dữ liệu tổ chức, chế độ cách ly chặn gửi diff sang model/nhà cung cấp bên ngoài.",
                    "You are currently on a Business/Edu-isolated workspace ({0}). To protect organization data, workspace isolation blocks sending diffs to external models.", values: ["\(active.localWorkspaceName ?? active.name)"])
            )
            return
        }

        let diffSummary = edits.map { edit in
            let preview = edit.diffPreviewLines.prefix(120).joined(separator: "\n")
            return "=== \(edit.relativePath) (+\(edit.addedCount) -\(edit.removedCount)) ===\n\(preview)"
        }.joined(separator: "\n\n")

        let treeSnapshot = cachedWorkspaceTree.isEmpty ? workspace.workspaceSummaryTree() : cachedWorkspaceTree
        let originSessionID = aiService.activeSessionID
        let originRoot = workspace.rootURL
        let requestNotice = preferences.tr(
            "Đang gửi diff để model độc lập kiểm duyệt…",
            "Requesting independent cross-model code review…"
        )
        isReviewingAlternateModel = true
        statusNotice = requestNotice

        Task {
            defer { isReviewingAlternateModel = false }
            let result = await aiService.reviewChangesWithAlternateModel(
                diffSummary: diffSummary,
                workspaceTree: treeSnapshot
            )
            guard aiService.activeSessionID == originSessionID,
                  workspace.rootURL == originRoot else {
                if statusNotice == requestNotice {
                    statusNotice = nil
                }
                return
            }
            switch result {
            case .success(let outcome):
                let header = outcome.usedAlternateModel
                    ? preferences.tr(
                        "**Kiểm duyệt độc lập (\(outcome.modelLabel)):**",
                        "**Independent Cross-Model Review ({0}):**", values: ["\(outcome.modelLabel)"])
                    : preferences.tr(
                        "**Kiểm duyệt mã nguồn (\(outcome.modelLabel)):**\n_(Chỉ có 1 nhà cung cấp khả dụng — thêm provider khác trong Cấu hình AI để kiểm duyệt chéo độc lập.)_",
                        "**Code Review ({0}):**\n_(Only one eligible provider configured — add another provider in AI Settings for independent cross-model review.)_", values: ["\(outcome.modelLabel)"])
                var reviewMsg = AIChatMessage(
                    role: .assistant,
                    text: "\(header)\n\n\(outcome.reviewText)",
                    modelLabel: outcome.modelLabel,
                    modeRaw: AgentChatMode.ask.rawValue
                )
                reviewMsg.providerLabel = preferences.tr("Code Reviewer", "Code Reviewer")
                reviewMsg.workspacePath = WorkspaceManager.canonicalPath(originRoot)
                aiService.appendMessage(reviewMsg)
                statusNotice = nil

            case .failure(let err):
                statusNotice = preferences.tr("Review thất bại: ", "Cross-model review failed: ") + err.localizedDescription
            }
        }
    }
}
