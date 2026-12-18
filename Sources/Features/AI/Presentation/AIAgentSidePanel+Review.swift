import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 9. Checkpoint-Safe Apply, Partial Hunk Apply, Undo, Time-Travel, Fork & Cross-Model Review

    func livePendingEdits(matching requested: [AgentProposedEdit], in messageID: UUID) -> [AgentProposedEdit] {
        guard let targetMsg = aiService.messages.first(where: { $0.id == messageID }) else {
            return requested.filter { $0.state == .pending }
        }
        let requestedIDs = Set(requested.map(\.id))
        return targetMsg.proposedEdits.filter { requestedIDs.contains($0.id) && $0.state == .pending }
    }

    func applyEditsSafely(_ edits: [AgentProposedEdit], messageID: UUID) {
        guard !edits.isEmpty, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let livePending = livePendingEdits(matching: edits, in: messageID)
        guard !livePending.isEmpty else { return }
        let priorCheckpointID = projectAgent.checkpoints.first?.id
        let appliedIDs = Set(livePending.map(\.id))

        Task {
            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
            projectAgent.errorMessage = nil
            await projectAgent.apply(livePending, messageID: messageID, workspace: workspace, ai: aiService)
            if projectAgent.errorMessage == nil,
               let latestCP = projectAgent.checkpoints.first,
               latestCP.id != priorCheckpointID,
               latestCP.state == .applied {
                aiService.mutateMessage(messageID) { msg in
                    msg.recordCheckpoint(latestCP.id)
                    for idx in msg.proposedEdits.indices where appliedIDs.contains(msg.proposedEdits[idx].id) {
                        if msg.proposedEdits[idx].state == .applied {
                            msg.proposedEdits[idx].checkpointID = latestCP.id
                        }
                    }
                }
            }
        }
    }

    func applyPartialHunkEdits(
        _ selections: [AgentPartialHunkSelection],
        messageID: UUID
    ) {
        guard !selections.isEmpty, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let targetMsg = aiService.messages.first(where: { $0.id == messageID })
        let canonicalRoot = WorkspaceManager.canonicalPath(workspace.rootURL)

        var filteredSelections: [AgentPartialHunkSelection] = []
        for selection in selections {
            if let targetMsg {
                guard let liveExisting = targetMsg.proposedEdits.first(where: { $0.id == selection.originalEditID }),
                      liveExisting.state == .pending,
                      liveExisting.previousContent == selection.resolvedEdit.previousContent,
                      (liveExisting.workspacePath == nil || liveExisting.workspacePath == canonicalRoot) else {
                    continue
                }
                var updated = selection.resolvedEdit
                if updated.workspacePath == nil {
                    updated.workspacePath = liveExisting.workspacePath ?? canonicalRoot
                }
                var updatedRemaining = selection.remainingPendingEdit
                if var remaining = updatedRemaining, remaining.workspacePath == nil {
                    remaining.workspacePath = liveExisting.workspacePath ?? canonicalRoot
                    updatedRemaining = remaining
                }
                filteredSelections.append(AgentPartialHunkSelection(
                    originalEditID: selection.originalEditID,
                    resolvedEdit: updated,
                    remainingPendingEdit: updatedRemaining,
                    acceptedHunkCount: selection.acceptedHunkCount,
                    totalHunkCount: selection.totalHunkCount
                ))
            } else {
                guard selection.resolvedEdit.state == .pending,
                      (selection.resolvedEdit.workspacePath == nil || selection.resolvedEdit.workspacePath == canonicalRoot) else {
                    continue
                }
                var updated = selection.resolvedEdit
                if updated.workspacePath == nil {
                    updated.workspacePath = canonicalRoot
                }
                filteredSelections.append(AgentPartialHunkSelection(
                    originalEditID: selection.originalEditID,
                    resolvedEdit: updated,
                    remainingPendingEdit: nil,
                    acceptedHunkCount: selection.acceptedHunkCount,
                    totalHunkCount: selection.totalHunkCount
                ))
            }
        }

        let editsToApply = filteredSelections.map(\.resolvedEdit)
        guard !editsToApply.isEmpty else {
            statusNotice = preferences.tr(
                "Không còn đề xuất hợp lệ đang chờ áp dụng.",
                "No live pending edits remain to apply."
            )
            return
        }

        let priorCheckpointID = projectAgent.checkpoints.first?.id
        Task {
            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
            projectAgent.errorMessage = nil
            await projectAgent.apply(editsToApply, messageID: messageID, workspace: workspace, ai: aiService)
            if projectAgent.errorMessage == nil,
               let latestCP = projectAgent.checkpoints.first,
               latestCP.id != priorCheckpointID,
               latestCP.state == .applied {
                if targetMsg != nil {
                    var partialRemainingFiles = 0
                    aiService.mutateMessage(messageID) { msg in
                        msg.recordCheckpoint(latestCP.id)
                        for selection in filteredSelections {
                            guard let idx = msg.proposedEdits.firstIndex(where: {
                                $0.id == selection.originalEditID && $0.state == .pending
                            }) else {
                                continue
                            }
                            if var remaining = selection.remainingPendingEdit {
                                remaining.state = .pending
                                remaining.workspacePath = remaining.workspacePath ?? canonicalRoot
                                msg.proposedEdits[idx] = remaining
                                partialRemainingFiles += 1
                            } else {
                                var appliedEdit = selection.resolvedEdit
                                appliedEdit.state = .applied
                                appliedEdit.checkpointID = latestCP.id
                                msg.proposedEdits[idx] = appliedEdit
                            }
                        }
                    }
                    if partialRemainingFiles > 0 {
                        statusNotice = preferences.tr(
                            "Đã áp dụng các hunk đã chọn kèm Checkpoint — các hunk chưa chọn vẫn giữ trạng thái chờ duyệt.",
                            "Applied selected hunks with Checkpoint — unapplied hunks remain pending review."
                        )
                    }
                } else {
                    let fileLabel = editsToApply.map(\.relativePath).joined(separator: ", ")
                    statusNotice = preferences.tr(
                        "Đã áp dụng vào \(fileLabel) kèm Checkpoint hoàn tác.",
                        "Applied changes to \(fileLabel) with rollback Checkpoint."
                    )
                }
            }
        }
    }

    // MARK: - 10. Smart Apply, Code Snippet Runner & Markdown Export

    func handleSmartApplyCode(language: String, code: String) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let tab = workspace.activeTab {
            guard !tab.isReadOnlyLargeFile else {
                statusNotice = preferences.tr(
                    "Từ chối Smart Apply: tệp \(tab.title) quá lớn và đang ở chế độ chỉ đọc.",
                    "Refused Smart Apply: \(tab.title) is open in read-only large-file mode."
                )
                return
            }

            guard let activeRel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
                statusNotice = preferences.tr(
                    "Smart Apply chỉ hỗ trợ tệp nằm bên trong thư mục dự án hiện tại.",
                    "Smart Apply only supports files inside the active workspace."
                )
                return
            }

            guard !WorkspaceManager.hasSymlinkInRelativeChain(activeRel, under: workspace.rootURL) else {
                statusNotice = preferences.tr(
                    "Từ chối Smart Apply qua liên kết tượng trưng (symlink): \(activeRel).",
                    "Refused Smart Apply through symbolic link path (\(activeRel))."
                )
                return
            }

            let canonicalTarget = WorkspaceManager.canonicalPath(tab.fileURL)
            guard !AgentContextSecretGuard.isSensitivePath(activeRel),
                  !AgentContextSecretGuard.isSensitivePath(canonicalTarget) else {
                statusNotice = preferences.tr(
                    "Từ chối áp dụng tự động vào file nhạy cảm (\(activeRel)).",
                    "Refused Smart Apply on protected sensitive file (\(activeRel))."
                )
                return
            }

            if tab.content == code {
                statusNotice = preferences.tr(
                    "Nội dung đoạn mã đã giống file đang mở (\(activeRel)).",
                    "Code snippet already matches the active file (\(activeRel))."
                )
                return
            }

            var proposed = AgentProposedEdit(
                relativePath: activeRel,
                oldContent: tab.content,
                newContent: code
            )
            proposed.workspacePath = WorkspaceManager.canonicalPath(workspace.rootURL)
            activeSheet = .hunkDiff(messageID: UUID(), edits: [proposed])
            return
        }

        if isBusy {
            statusNotice = preferences.tr(
                "Đang có phiên AI chạy — mở file mục tiêu hoặc chờ xong để Smart Apply.",
                "An AI turn is currently running — open a target file or wait to Smart Apply."
            )
            return
        }

        let cleanLang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let langTag = cleanLang.isEmpty ? "" : cleanLang
        let prompt = preferences.tr(
            "Hãy áp dụng an toàn đoạn mã dưới đây vào đúng file phù hợp trong dự án (dùng công cụ sửa file có Checkpoint):\n\n```\(langTag)\n\(code)\n```",
            "Safely apply the following code snippet to the appropriate file in this workspace using checkpointed file edits:\n\n```\(langTag)\n\(code)\n```"
        )
        aiService.activeChatMode = .agent
        executePrompt(prompt, mode: .agent, images: [])
    }

    private func resolvedCodeLanguage(from fenceLanguage: String, code: String) -> CodeLanguage? {
        let key = fenceLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "js", "javascript", "mjs", "cjs", "node":
            return .javascript
        case "ts", "typescript":
            return .typescript
        case "sql", "sqlite", "sqlite3":
            return .sql
        case "py", "python", "python3":
            return .python
        case "c":
            return .c
        case "cpp", "c++", "cc", "cxx", "hpp":
            return .cpp
        case "swift":
            return .swift
        case "rs", "rust":
            return .rust
        case "go", "golang":
            return .go
        case "rb", "ruby":
            return .ruby
        case "php":
            return .php
        case "lua":
            return .lua
        case "java":
            return .java
        case "kt", "kotlin":
            return .kotlin
        case "cs", "csharp", "c#":
            return .csharp
        case "sh", "bash", "zsh", "shell":
            return .shell
        case "dart":
            return .dart
        case "perl", "pl":
            return .perl
        case "r":
            return .r
        default:
            return CodeLanguage.sniffContentLanguage(code)
        }
    }

    func handleRunCodeSnippet(language: String, code: String) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isRunningCodeSnippet else {
            statusNotice = preferences.tr(
                "Đang chạy một đoạn mã khác — vui lòng đợi giây lát.",
                "Another code snippet is already running — please wait."
            )
            return
        }

        let lowerLang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerLang == "sql" || lowerLang == "sqlite" || lowerLang == "sqlite3" {
            isRunningCodeSnippet = true
            statusNotice = preferences.tr("Đang chạy SQLite (:memory:)…", "Running SQLite (:memory:)…")
            Task {
                defer { isRunningCodeSnippet = false }
                let result = await Task.detached(priority: .userInitiated) {
                    SQLiteRunnerCore.execute(sql: code, databasePath: ":memory:")
                }.value
                let cleanOut = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                let previewLine = cleanOut.components(separatedBy: .newlines).first ?? cleanOut
                guard !BiometricVaultService.shared.isLocked else { return }
                statusNotice = "SQLite: \(String(previewLine.prefix(120)))"
                activeAlert = .notice(
                    title: result.failed
                        ? preferences.tr("SQLite lỗi", "SQLite Error")
                        : preferences.tr("Kết quả SQLite (:memory:)", "SQLite Result (:memory:)"),
                    message: String(cleanOut.prefix(2400))
                )
            }
            return
        }

        guard let resolvedLang = resolvedCodeLanguage(from: language, code: code),
              resolvedLang != .html,
              resolvedLang != .css,
              resolvedLang != .scss,
              resolvedLang != .json,
              resolvedLang != .json5,
              resolvedLang != .yaml,
              resolvedLang != .toml,
              resolvedLang != .xml,
              resolvedLang != .markdown,
              resolvedLang != .plainText else {
            if lowerLang == "html" || lowerLang == "css" || lowerLang == "scss" {
                statusNotice = preferences.tr(
                    "Dùng Chèn hoặc Smart Apply rồi mở Live Preview để xem trực tiếp HTML/CSS.",
                    "Use Insert or Smart Apply, then open Live Preview to render HTML/CSS."
                )
            } else {
                statusNotice = preferences.tr(
                    "Ngôn ngữ này không chạy trực tiếp dạng snippet — hãy dùng Chèn hoặc Áp dụng vào file.",
                    "This language isn't directly runnable as a snippet — use Insert or Smart Apply instead."
                )
            }
            return
        }

        isRunningCodeSnippet = true
        statusNotice = preferences.tr(
            "Đang chạy đoạn mã \(resolvedLang.shortBadgeName)…",
            "Running \(resolvedLang.shortBadgeName) snippet…"
        )

        let rootSnapshot = workspace.rootURL
        Task {
            defer { isRunningCodeSnippet = false }
            let result = await runner.executeCodeSnapshot(
                code: code,
                language: resolvedLang,
                fileName: "snippet.\(resolvedLang.defaultExtension)",
                stdin: "",
                sshService: sshService,
                projectRoot: rootSnapshot,
                entryPath: nil,
                bypassCache: true
            )
            let cleanOut = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayOutput = cleanOut.isEmpty
                ? preferences.tr("(Không có đầu ra)", "(No output)")
                : cleanOut
            let firstLine = displayOutput.components(separatedBy: .newlines).first ?? displayOutput
            guard !BiometricVaultService.shared.isLocked else { return }
            statusNotice = "\(resolvedLang.shortBadgeName) (\(result.durationMs)ms): \(String(firstLine.prefix(110)))"
            activeAlert = .notice(
                title: "\(resolvedLang.shortBadgeName) · \(result.backend) (\(result.durationMs)ms)",
                message: String(displayOutput.prefix(2400))
            )
        }
    }
}
