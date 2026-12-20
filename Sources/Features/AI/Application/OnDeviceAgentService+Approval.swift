import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    // MARK: - Approval Continuation (Leak-Free + Cancellation-Safe)

    func requestApproval(
        runID: UUID,
        invocation: AgentToolInvocation,
        reason: String
    ) async -> OnDeviceAgentApprovalChoice {
        // Never leak a prior continuation if one somehow lingered
        if let prior = approvalContinuation {
            approvalContinuation = nil
            pendingApproval = nil
            prior.resume(returning: .stopRun)
        }

        let preview = buildApprovalPreview(for: invocation)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || self.activeRunID != runID {
                    continuation.resume(returning: .stopRun)
                    return
                }
                self.pendingApproval = OnDeviceAgentPendingApproval(
                    id: invocation.id,
                    invocation: invocation,
                    reason: reason,
                    previewText: preview
                )
                self.approvalContinuation = continuation
                AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                    title: L10n.tr("Cần duyệt thao tác", "Approval Required"),
                    body: "\(invocation.tool.interfaceTitle): \(invocation.targetSummary)"
                )
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeRunID == runID else { return }
                self.resolvePendingApproval(.stopRun)
            }
        }
    }

    func activityLabel(for invocation: AgentToolInvocation) -> String {
        let shortPath: String = {
            if let p = invocation.arguments["path"], !p.isEmpty {
                return (p as NSString).lastPathComponent
            }
            return invocation.targetSummary
        }()
        let language = AppLanguage.current
        if language != .vietnamese && language != .english {
            let title = invocation.tool.interfaceTitle
            switch invocation.tool {
            case .readFile, .patchFile, .applyUnifiedDiff, .writeFile, .deleteFile, .resolveMergeConflict:
                return "\(title) · \(shortPath)…"
            case .readMultipleFiles:
                let count = OnDeviceAgentPolicyEvaluator.parsePathList(from: invocation.arguments["paths"] ?? "").count
                return "\(title) · \(max(1, count))…"
            case .mcpTool:
                return "\(title) · \(invocation.arguments["tool_name"] ?? "MCP")…"
            case .batchReplaceInProject where invocation.arguments["dry_run"]?.lowercased() == "true":
                return L10n.tr("Xem trước thay thế", "Preview batch replace",
                               zh: "预览批量替换", ja: "一括置換のプレビュー", ko: "일괄 바꾸기 미리보기",
                               ru: "Просмотр замен", es: "Vista previa de sustituciones") + "…"
            default:
                return title + "…"
            }
        }
        switch invocation.tool {
        case .listFiles:
            return L10n.tr("Đang liệt kê file…", "Listing files…")
        case .readFile:
            return L10n.tr("Đang đọc \(shortPath)…", "Reading {0}…", values: ["\(shortPath)"])
        case .readMultipleFiles:
            let count = OnDeviceAgentPolicyEvaluator.parsePathList(from: invocation.arguments["paths"] ?? "").count
            return L10n.tr("Đang đọc \(max(1, count)) file…", "Reading {0} files…", values: ["\(max(1, count))"])
        case .searchCode, .grepRegex, .semanticSearch:
            return L10n.tr("Đang tìm kiếm code…", "Searching code…")
        case .findSymbol, .getFileOutline:
            return L10n.tr("Đang phân tích cấu trúc…", "Inspecting outline…")
        case .patchFile, .applyUnifiedDiff, .writeFile:
            return L10n.tr("Đang sửa \(shortPath)…", "Editing {0}…", values: ["\(shortPath)"])
        case .multiEdit:
            return L10n.tr("Đang sửa nhiều file…", "Applying multi-file edit…")
        case .batchReplaceInProject:
            let dry = (invocation.arguments["dry_run"] ?? "").lowercased() == "true"
            return dry
                ? L10n.tr("Đang xem trước thay thế…", "Previewing batch replace…")
                : L10n.tr("Đang thay thế hàng loạt…", "Applying batch replace…")
        case .renameMoveFile:
            return L10n.tr("Đang đổi tên / di chuyển file…", "Moving file…")
        case .deleteFile:
            return L10n.tr("Đang xóa \(shortPath)…", "Deleting {0}…", values: ["\(shortPath)"])
        case .undoLastCheckpoint:
            return L10n.tr("Đang hoàn tác Checkpoint…", "Restoring checkpoint…")
        case .resolveMergeConflict:
            return L10n.tr("Đang xử lý xung đột \(shortPath)…", "Resolving conflict in {0}…", values: ["\(shortPath)"])
        case .inspectLivePreview:
            return L10n.tr("Đang kiểm tra Live Preview…", "Inspecting Live Preview…")
        case .runHTTPRequest, .webFetchDocs:
            return L10n.tr("Đang gửi yêu cầu HTTP…", "Sending HTTP request…")
        case .webSearch:
            return L10n.tr("Đang tìm kiếm Web…", "Searching web…")
        case .gitStatus, .gitDiff, .gitLog, .gitLogAndBranch, .gitCommit:
            return L10n.tr("Đang kiểm tra Git…", "Inspecting Git…")
        case .getDiagnostics, .getConsoleLogs, .inspectBuildErrors:
            return L10n.tr("Đang kiểm tra lỗi…", "Inspecting diagnostics…")
        case .runLocalJS, .runLocalSQL, .runSSHCommand, .runTests, .runProjectTests:
            return L10n.tr("Đang chạy kiểm thử…", "Running tests…")
        case .triggerTheosBuild:
            return L10n.tr("Đang build Theos…", "Building Theos…")
        case .updateAgentTodo:
            return L10n.tr("Đang cập nhật checklist…", "Updating checklist…")
        case .delegateExplore:
            return L10n.tr("Sub-Agent đang khám phá code…", "Sub-agent exploring codebase…")
        case .saveProjectMemory:
            return L10n.tr("Đang lưu trí nhớ dự án…", "Saving project memory…")
        case .mcpTool:
            let name = invocation.arguments["tool_name"] ?? "MCP"
            return L10n.tr("Đang chạy MCP: \(name)…", "Running MCP: {0}…", values: ["\(name)"])
        }
    }

    private func buildApprovalPreview(for invocation: AgentToolInvocation) -> String {
        switch invocation.tool {
        case .patchFile:
            let p = invocation.arguments["path"] ?? ""
            let body = invocation.arguments["patch"] ?? invocation.rawBody
            return "File: \(p)\n" + String(body.prefix(600))
        case .applyUnifiedDiff:
            let p = invocation.arguments["path"] ?? ""
            let body = invocation.arguments["diff"] ?? invocation.rawBody
            return "Unified Diff: \(p)\n" + String(body.prefix(600))
        case .multiEdit:
            let body = invocation.arguments["edits"] ?? invocation.rawBody
            return "Multi-File Atomic Edit:\n" + String(body.prefix(600))
        case .batchReplaceInProject:
            let search = invocation.arguments["search"] ?? ""
            let replacement = invocation.arguments["replacement"] ?? ""
            let glob = invocation.arguments["glob"] ?? "*"
            return "Batch Replace (\(glob)):\nFind: \(String(search.prefix(200)))\nReplace: \(String(replacement.prefix(200)))"
        case .writeFile:
            let p = invocation.arguments["path"] ?? ""
            let content = invocation.arguments["content"] ?? invocation.rawBody
            let lines = content.components(separatedBy: "\n").count
            return "Write \(p) (\(lines) lines)\n" + String(content.prefix(500))
        case .renameMoveFile:
            let src = invocation.arguments["from"] ?? invocation.arguments["source"] ?? invocation.arguments["path"] ?? ""
            let dst = invocation.arguments["to"] ?? invocation.arguments["destination"] ?? invocation.arguments["new_path"] ?? ""
            return "Rename / Move: \(src) → \(dst)"
        case .deleteFile:
            return "Delete workspace file: \(invocation.arguments["path"] ?? "")"
        case .undoLastCheckpoint:
            return "Restore latest workspace Checkpoint to undo last edit"
        case .resolveMergeConflict:
            let p = invocation.arguments["path"] ?? ""
            let choice = invocation.arguments["choice"] ?? invocation.arguments["mode"] ?? "resolve"
            return "Resolve Merge Conflict in \(p) (\(choice))"
        case .saveProjectMemory:
            let cat = invocation.arguments["category"] ?? "note"
            let note = invocation.arguments["note"] ?? invocation.arguments["content"] ?? invocation.rawBody
            return "Save Project Memory [\(cat)]:\n" + String(note.prefix(400))
        case .runLocalJS:
            if let path = invocation.arguments["path"], !path.isEmpty {
                return "QuickJS Execute File: \(path)"
            }
            return "QuickJS Snippet:\n" + String((invocation.arguments["code"] ?? invocation.rawBody).prefix(400))
        case .runLocalSQL:
            let db = invocation.arguments["database"] ?? ":memory:"
            let sql = invocation.arguments["sql"] ?? invocation.rawBody
            return "SQLite (\(db)):\n" + String(sql.prefix(400))
        case .runSSHCommand, .runTests, .runProjectTests:
            if let path = invocation.arguments["path"], !path.isEmpty {
                return "Run local test file: \(path)"
            }
            let cmd = invocation.arguments["command"] ?? invocation.rawBody
            return "$ " + (cmd.isEmpty ? "(auto-detected workspace tests)" : cmd)
        case .triggerTheosBuild:
            return "Trigger Theos Build (.deb / .dylib)"
        case .gitCommit:
            let msg = invocation.arguments["message"] ?? ""
            return "git commit -m \"\(msg)\""
        case .webFetchDocs:
            return "HTTPS GET: \(invocation.arguments["url"] ?? "")"
        case .webSearch:
            let q = invocation.arguments["query"] ?? invocation.rawBody
            return "Web Search: \(String(q.prefix(200)))"
        case .runHTTPRequest:
            let method = (invocation.arguments["method"] ?? "GET").uppercased()
            let url = invocation.arguments["url"] ?? ""
            let body = invocation.arguments["body"] ?? ""
            return body.isEmpty ? "\(method) \(url)" : "\(method) \(url)\nBody: \(String(body.prefix(300)))"
        case .mcpTool:
            let server = invocation.arguments["server_name"] ?? ""
            let qName = invocation.arguments["qualified_name"] ?? invocation.arguments["tool_name"] ?? "mcp_tool"
            let rawArgs = invocation.arguments["arguments_json"] ?? invocation.rawBody
            let header = server.isEmpty ? "MCP Tool: \(qName)" : "MCP [\(server)]: \(qName)"
            return "\(header)\n" + String(rawArgs.prefix(500))
        default:
            return invocation.targetSummary
        }
    }

    func updateStep(_ id: UUID, mutate: (inout OnDeviceAgentStep) -> Void) {
        guard let idx = steps.firstIndex(where: { $0.id == id }) else { return }
        mutate(&steps[idx])
    }

    func syncInlineToolSteps(to messageID: UUID, in aiService: AIAgentService) {
        let inlineSteps: [AgentInlineToolStep] = steps.map { step in
            AgentInlineToolStep(
                id: step.id,
                toolName: step.tool.rawValue,
                summary: step.summary,
                statusRaw: step.status.rawValue,
                detail: String(step.detail.prefix(800)),
                durationMs: step.durationMs
            )
        }
        aiService.mutateMessage(messageID) {
            $0.toolSteps = inlineSteps
        }
        aiService.bumpStreamRevision()
    }
}

extension AgentToolKind {
    var interfaceTitle: String {
        L10n.tr(localizedName(isVietnamese: true), displayName)
    }
}
