import Foundation
import SwiftUI

private struct InlineAIEditWorkspaceAcceptBar: View {
    @ObservedObject var workspace: WorkspaceManager
    let isDisabled: Bool
    let discardTitle: String
    let acceptTitle: String
    let onDiscard: () -> Void
    let onAccept: () -> Void

    var body: some View {
        let effectiveDisabled = isDisabled || workspace.isApplyingAgentCheckpoint
        HStack(spacing: 10) {
            Button(action: onDiscard) {
                Text(discardTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.secondary.opacity(0.16))
                    .foregroundColor(.primary)
                    .cornerRadius(9)
            }
            .buttonStyle(.plain)

            Button(action: onAccept) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(acceptTitle)
                }
                .font(.system(size: 13, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(effectiveDisabled ? Color.gray.opacity(0.55) : Color.green)
                .foregroundColor(.white)
                .cornerRadius(9)
            }
            .buttonStyle(.plain)
            .disabled(effectiveDisabled)
        }
        .padding(12)
        .background(Color(uiColor: .systemBackground))
    }
}

/// Cursor-style `Cmd+K` Inline AI Edit sheet: shows the exact selected code (or block around cursor),
/// generates a surgical replacement with live BoundedLineDiff preview, and applies it Undo-safely.
public struct InlineAIEditSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject private var vault = BiometricVaultService.shared

    let fileName: String
    let languageName: String
    let fullCode: String
    let targetRange: NSRange
    let originalSnippet: String
    let onApplyReplacement: (NSRange, String) -> Void

    private let workspace: WorkspaceManager?
    private let targetFileURL: URL?
    private let targetTabID: URL?
    private let expectedWorkspaceRootCanonical: String?

    @State private var instruction: String = ""
    @State private var generatedCode: String = ""
    @State private var hasGeneratedResult: Bool = false
    @State private var isGenerating: Bool = false
    @State private var statusMessage: String? = nil
    @State private var errorMessage: String? = nil
    @State private var streamTask: Task<Void, Never>? = nil
    @State private var activeGenerationID = UUID()

    @MainActor
    public init(
        fileName: String,
        languageName: String,
        fullCode: String,
        selectedRange: NSRange,
        aiService: AIAgentService,
        preferences: EditorPreferences,
        workspace: WorkspaceManager? = nil,
        fileURL: URL? = nil,
        targetTabID: URL? = nil,
        onApplyReplacement: @escaping (NSRange, String) -> Void
    ) {
        self.fileName = fileName
        self.languageName = languageName
        self.fullCode = fullCode
        self.aiService = aiService
        self.preferences = preferences
        self.workspace = workspace
        let resolvedTabID = targetTabID ?? workspace?.activeTabID
        self.targetTabID = resolvedTabID
        self.targetFileURL = fileURL
            ?? workspace?.openTabs.first(where: { $0.id == resolvedTabID })?.fileURL
            ?? workspace?.activeTab?.fileURL
        self.expectedWorkspaceRootCanonical = workspace.map { WorkspaceManager.canonicalPath($0.rootURL) }
        self.onApplyReplacement = onApplyReplacement

        let resolved = Self.resolveTargetRange(in: fullCode, selectedRange: selectedRange)
        self.targetRange = resolved.range
        self.originalSnippet = resolved.snippet
    }

    private static func resolveTargetRange(in fullCode: String, selectedRange: NSRange) -> (range: NSRange, snippet: String) {
        let ns = fullCode as NSString
        let safeLoc = max(0, min(selectedRange.location, ns.length))
        let safeLen = max(0, min(selectedRange.length, ns.length - safeLoc))
        if safeLen > 0 {
            let r = NSRange(location: safeLoc, length: safeLen)
            return (r, ns.substring(with: r))
        }
        // If no selection, capture the current line without consuming its trailing newline
        // so replacing the line never concatenates it into the next line.
        var lineRange = ns.lineRange(for: NSRange(location: safeLoc, length: 0))
        var snippet = ns.substring(with: lineRange)
        if snippet.hasSuffix("\r\n") && lineRange.length >= 2 {
            lineRange.length -= 2
            snippet = ns.substring(with: lineRange)
        } else if (snippet.hasSuffix("\n") || snippet.hasSuffix("\r")) && lineRange.length >= 1 {
            lineRange.length -= 1
            snippet = ns.substring(with: lineRange)
        }
        return (lineRange, snippet)
    }

    @MainActor
    private var isSensitiveFile: Bool {
        secretGuardBlockedReason(for: targetFileURL) != nil
    }

    @MainActor
    private func secretGuardBlockedReason(for candidateURL: URL?) -> String? {
        let secretMsg = preferences.tr(
            "3012 Secret Guard đã chặn file nhạy cảm (`\(fileName)`) để bảo vệ khóa và mật khẩu cục bộ.",
            "3012 Secret Guard blocked sensitive file (`{0}`) to protect local secrets and credentials.", values: ["\(fileName)"])
        let symlinkMsg = preferences.tr(
            "3012 Secret Guard đã chặn đường dẫn qua liên kết tượng trưng (symlink) cho `\(fileName)`.",
            "3012 Secret Guard blocked symbolic link path for `{0}`.", values: ["\(fileName)"])

        if AgentContextSecretGuard.isSensitivePath(fileName) {
            return secretMsg
        }

        if let url = candidateURL {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                return symlinkMsg
            }
            let canonicalTarget = WorkspaceManager.canonicalPath(url)
            if AgentContextSecretGuard.isSensitivePath(url.path)
                || AgentContextSecretGuard.isSensitivePath(url.lastPathComponent)
                || AgentContextSecretGuard.isSensitivePath(canonicalTarget) {
                return secretMsg
            }
            if let ws = workspace {
                let stdRoot = ws.rootURL.standardizedFileURL.path
                let stdPrefix = stdRoot.hasSuffix("/") ? stdRoot : (stdRoot + "/")
                let stdTarget = url.standardizedFileURL.path
                if stdTarget.hasPrefix(stdPrefix) {
                    let lexRel = String(stdTarget.dropFirst(stdPrefix.count))
                    if !lexRel.isEmpty {
                        if WorkspaceManager.hasSymlinkInRelativeChain(lexRel, under: ws.rootURL) {
                            return symlinkMsg
                        }
                        if AgentContextSecretGuard.isSensitivePath(lexRel) {
                            return secretMsg
                        }
                    }
                }
                if let insideRel = ws.relativePathIfInsideRoot(url) {
                    if WorkspaceManager.hasSymlinkInRelativeChain(insideRel, under: ws.rootURL) {
                        return symlinkMsg
                    }
                    if AgentContextSecretGuard.isSensitivePath(insideRel) {
                        return secretMsg
                    }
                }
            }
        } else if let ws = workspace, WorkspaceManager.isSafeRelativeSyncPath(fileName) {
            if WorkspaceManager.hasSymlinkInRelativeChain(fileName, under: ws.rootURL) {
                return symlinkMsg
            }
            let candidate = ws.rootURL.appendingPathComponent(fileName)
            if AgentContextSecretGuard.isSensitivePath(WorkspaceManager.canonicalPath(candidate)) {
                return secretMsg
            }
        } else if let projectRootPath = aiService.currentProjectPath,
                  WorkspaceManager.isSafeRelativeSyncPath(fileName) {
            let rootURL = URL(fileURLWithPath: projectRootPath)
            if WorkspaceManager.hasSymlinkInRelativeChain(fileName, under: rootURL) {
                return symlinkMsg
            }
            let candidate = rootURL.appendingPathComponent(fileName)
            if AgentContextSecretGuard.isSensitivePath(WorkspaceManager.canonicalPath(candidate)) {
                return secretMsg
            }
        }

        return nil
    }

    @MainActor
    private func validateLiveTargetState(requireSnippetMatch: Bool) -> String? {
        if appInteractions.isLocked() {
            return preferences.tr(
                "Ứng dụng đang khóa sinh trắc học — mở khóa trước khi gửi hoặc áp dụng bản sửa AI.",
                "App is locked by Biometric Vault — unlock before sending or applying AI edits."
            )
        }
        if let blocked = secretGuardBlockedReason(for: targetFileURL) {
            return blocked
        }
        if let ws = workspace {
            if ws.isApplyingAgentCheckpoint {
                return preferences.tr(
                    "Workspace đang áp dụng Checkpoint khác — vui lòng đợi hoàn tất rồi thử lại.",
                    "Another workspace checkpoint mutation is in progress — please try again shortly."
                )
            }
            if let expectedRoot = expectedWorkspaceRootCanonical,
               WorkspaceManager.canonicalPath(ws.rootURL) != expectedRoot {
                return preferences.tr(
                    "Dự án đang mở đã thay đổi — đã hủy thao tác để tránh ghi nhầm file.",
                    "The active workspace changed — operation aborted to prevent editing the wrong file."
                )
            }
            guard let activeTab = ws.activeTab,
                  (targetTabID == nil || (activeTab.id == targetTabID && ws.activeTabID == targetTabID)) else {
                return preferences.tr(
                    "Tab đang mở đã thay đổi hoặc bị đóng trong lúc AI xử lý — đã hủy áp dụng để tránh làm hỏng file.",
                    "The active editor tab changed or closed while AI was working — apply aborted to prevent modifying the wrong file."
                )
            }
            if activeTab.isReadOnlyLargeFile {
                return preferences.tr(
                    "File đang mở ở chế độ chỉ đọc (file lớn) — không thể áp dụng bản sửa.",
                    "This file is open in read-only large-file mode and cannot be edited."
                )
            }
            if activeTab.requiresDiskReview {
                return preferences.tr(
                    "File đang có xung đột đĩa chờ duyệt — hãy xử lý trước khi áp dụng bản sửa AI.",
                    "This file has a pending disk conflict review — resolve it before applying AI edits."
                )
            }
            if let liveBlocked = secretGuardBlockedReason(for: activeTab.fileURL) {
                return liveBlocked
            }
            if requireSnippetMatch {
                let liveNS = activeTab.content as NSString
                guard targetRange.location >= 0,
                      targetRange.length >= 0,
                      targetRange.location <= liveNS.length,
                      targetRange.location + targetRange.length <= liveNS.length,
                      liveNS.substring(with: targetRange) == originalSnippet else {
                    return preferences.tr(
                        "Đoạn code gốc đã bị thay đổi trong lúc AI đang tạo bản sửa — đã hủy áp dụng để tránh làm hỏng file. Hãy đóng và chạy lại ⌘K.",
                        "The original target range changed while AI was generating — apply aborted to avoid corrupting the file. Close and re-run Cmd+K."
                    )
                }
            }
        } else if requireSnippetMatch {
            let snapshotNS = fullCode as NSString
            guard targetRange.location >= 0,
                  targetRange.length >= 0,
                  targetRange.location <= snapshotNS.length,
                  targetRange.location + targetRange.length <= snapshotNS.length,
                  snapshotNS.substring(with: targetRange) == originalSnippet else {
                return preferences.tr(
                    "Vùng chọn gốc không còn hợp lệ — hãy đóng và thử lại ⌘K.",
                    "The target range is no longer valid — close and re-run Cmd+K."
                )
            }
        }
        return nil
    }

    @MainActor
    private func applyGeneratedEdit() {
        if let validationError = validateLiveTargetState(requireSnippetMatch: true) {
            errorMessage = validationError
            statusMessage = nil
            return
        }
        onApplyReplacement(targetRange, generatedCode)
        dismiss()
    }

    private var targetLineCount: Int {
        let normalized = originalSnippet.replacingOccurrences(of: "\r\n", with: "\n")
        let withoutTrailing = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
        return max(1, withoutTrailing.components(separatedBy: "\n").count)
    }

    private var quickPresets: [(title: String, prompt: String)] {
        [
            (preferences.tr("Sửa lỗi", "Fix Bugs"), "Find and fix bugs or edge cases in this snippet."),
            (preferences.tr("Tối ưu gọn", "Refactor"), "Refactor this snippet to be cleaner, faster, and easier to read."),
            (preferences.tr("Thêm chú thích", "Add Docs"), "Add clear concise doc comments explaining non-obvious logic."),
            (preferences.tr("Bắt lỗi an toàn", "Error Guard"), "Add proper error handling and input validation."),
            (preferences.tr("Viết lại Async", "Make Async"), "Modernize this code using clean async/await where appropriate.")
        ]
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                // Target Header
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil")
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(fileName) • \(languageName)")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                        Text(preferences.tr(
                            "Chỉnh sửa trực tiếp \(targetLineCount) dòng (hỗ trợ Hoàn tác Undo)",
                            "Inline edit {0} line(s) (Undo-safe)", values: ["\(targetLineCount)"]))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                    Spacer()
                    if let active = aiService.activeProfile {
                        Text(active.resolvedModelID.isEmpty ? active.name : active.resolvedModelID)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.15))
                            .foregroundColor(.accentColor)
                            .cornerRadius(5)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let secretBlockedText = secretGuardBlockedReason(for: targetFileURL) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "lock.shield.fill")
                                    .foregroundColor(.orange)
                                    .font(.system(size: 14))
                                Text(secretBlockedText)
                                .font(.caption)
                                .foregroundColor(.orange)
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.12))
                            .cornerRadius(8)
                        }

                        // Quick Preset Chips
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(quickPresets, id: \.title) { preset in
                                    Button {
                                        instruction = preset.prompt
                                        runInlineGeneration()
                                    } label: {
                                        Text(preset.title)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Color.accentColor.opacity(0.14))
                                            .foregroundColor(.accentColor)
                                            .cornerRadius(7)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isGenerating || isSensitiveFile)
                                }
                            }
                        }

                        // Prompt Input Row
                        HStack(spacing: 8) {
                            TextField(
                                preferences.tr("Mô tả cách sửa đoạn code này (⌘K)...", "Describe how to edit this code (Cmd+K)..."),
                                text: $instruction
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13))
                            .disabled(isSensitiveFile)
                            .onSubmit { runInlineGeneration() }

                            if isGenerating {
                                Button {
                                    activeGenerationID = UUID()
                                    streamTask?.cancel()
                                    streamTask = nil
                                    isGenerating = false
                                    hasGeneratedResult = false
                                    statusMessage = nil
                                } label: {
                                    Image(systemName: "stop.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(.red)
                                }
                            } else {
                                Button {
                                    runInlineGeneration()
                                } label: {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.system(size: 26))
                                        .foregroundColor((isSensitiveFile || instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? .gray : .accentColor)
                                }
                                .disabled(isSensitiveFile || instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundColor(.red)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.10))
                                .cornerRadius(7)
                        }

                        if let statusMessage {
                            HStack(spacing: 6) {
                                if isGenerating { ProgressView().scaleEffect(0.75) }
                                Text(statusMessage)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }

                        // Diff Preview or Original Snippet
                        if hasGeneratedResult {
                            let (diffLines, added, removed) = BoundedLineDiff.preview(oldText: originalSnippet, newText: generatedCode)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(preferences.tr("Xem trước Diff", "Diff Preview"))
                                        .font(.system(size: 12, weight: .bold))
                                    Spacer()
                                    Text("+\(added) / -\(removed)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(diffLines.prefix(120).enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(diffLineColor(line, palette: palette))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(diffLineBg(line))
                                    }
                                }
                                .padding(8)
                                .background(Color(hex: palette.editorBackground))
                                .cornerRadius(8)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(preferences.tr("Đoạn code đang chọn", "Target Code"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.secondary)
                                Text(originalSnippet)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(Color(hex: palette.editorBackground))
                                    .cornerRadius(8)
                            }
                        }
                    }
                    .padding(14)
                }

                // Bottom Accept / Reject Action Bar
                if hasGeneratedResult && !isGenerating {
                    Divider()
                    let discardTitle = preferences.tr("Bỏ qua", "Discard")
                    let acceptTitle = preferences.tr("Áp dụng vào Editor", "Accept Edit")
                    if let ws = workspace {
                        InlineAIEditWorkspaceAcceptBar(
                            workspace: ws,
                            isDisabled: vault.isLocked || isSensitiveFile,
                            discardTitle: discardTitle,
                            acceptTitle: acceptTitle,
                            onDiscard: {
                                generatedCode = ""
                                hasGeneratedResult = false
                                statusMessage = nil
                                errorMessage = nil
                            },
                            onAccept: {
                                applyGeneratedEdit()
                            }
                        )
                    } else {
                        let applyDisabled = vault.isLocked || isSensitiveFile
                        HStack(spacing: 10) {
                            Button {
                                generatedCode = ""
                                hasGeneratedResult = false
                                statusMessage = nil
                                errorMessage = nil
                            } label: {
                                Text(discardTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.secondary.opacity(0.16))
                                    .foregroundColor(.primary)
                                    .cornerRadius(9)
                            }
                            .buttonStyle(.plain)

                            Button {
                                applyGeneratedEdit()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle.fill")
                                    Text(acceptTitle)
                                }
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(applyDisabled ? Color.gray.opacity(0.55) : Color.green)
                                .foregroundColor(.white)
                                .cornerRadius(9)
                            }
                            .buttonStyle(.plain)
                            .disabled(applyDisabled)
                        }
                        .padding(12)
                        .background(Color(uiColor: .systemBackground))
                    }
                }
            }
            .navigationTitle(preferences.tr("Sửa nhanh AI (⌘K)", "Inline AI Edit (⌘K)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(preferences.tr("Đóng", "Close")) {
                        activeGenerationID = UUID()
                        streamTask?.cancel()
                        streamTask = nil
                        dismiss()
                    }
                }
            }
            .onDisappear {
                activeGenerationID = UUID()
                streamTask?.cancel()
                streamTask = nil
            }
        }
    }

    @MainActor
    private func runInlineGeneration() {
        if let validationError = validateLiveTargetState(requireSnippetMatch: true) {
            errorMessage = validationError
            statusMessage = nil
            return
        }

        let prompt = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isGenerating else { return }

        errorMessage = nil
        generatedCode = ""
        hasGeneratedResult = false
        isGenerating = true
        statusMessage = preferences.tr("Đang sinh bản sửa code...", "Generating inline edit...")

        let sysPrompt = """
        You are an ultra-precise inline code editor inside 3012 Mobile IDE.
        File: \(fileName) (\(languageName))
        Return ONLY the exact replacement code for the target snippet below — NO markdown fences, NO explanation, NO surrounding commentary. Preserve indentation style cleanly.
        """
        let contextClip = String(fullCode.prefix(4000))
        let userTurn = """
        Instruction: \(prompt)

        File context (truncated):
        \(contextClip)

        Target snippet to replace:
        \(originalSnippet)
        """

        streamTask?.cancel()
        let generationID = UUID()
        activeGenerationID = generationID
        streamTask = Task { @MainActor in
            defer {
                if activeGenerationID == generationID {
                    isGenerating = false
                    streamTask = nil
                }
            }
            let result = await aiService.collectSingleCompletionWithFallback(
                systemPrompt: sysPrompt,
                history: [AIChatTurn(role: .user, text: userTurn)]
            )
            guard !Task.isCancelled, activeGenerationID == generationID else { return }
            switch result {
            case .failure(let err):
                hasGeneratedResult = false
                errorMessage = err.localizedDescription
                statusMessage = nil
            case .success(let res):
                generatedCode = Self.normalizeReplacement(res.text, matching: originalSnippet)
                hasGeneratedResult = true
                let fallbackNote = res.switchedFrom.map { " (Fallback from \($0))" } ?? ""
                statusMessage = preferences.tr("Hoàn tất • ", "Ready • ") + res.modelLabel + fallbackNote
            }
        }
    }

    private static func stripOuterNewlines(_ text: String) -> String {
        var result = text
        while let first = result.first, first == "\r\n" || first == "\n" || first == "\r" {
            result.removeFirst()
        }
        while let last = result.last, last == "\r\n" || last == "\n" || last == "\r" {
            result.removeLast()
        }
        return result
    }

    private static func stripCodeFences(_ raw: String) -> String {
        let strippedOuter = stripOuterNewlines(raw)
        let leadingTrimmed = strippedOuter.drop(while: { $0 == " " || $0 == "\t" })
        guard leadingTrimmed.hasPrefix("```") else {
            return strippedOuter
        }
        var lines = strippedOuter
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return stripOuterNewlines(lines.joined(separator: "\n"))
    }

    private static func normalizeReplacement(_ raw: String, matching original: String) -> String {
        let usesCRLF = original.contains("\r\n")
            && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")
        var cleaned = stripCodeFences(raw)
        if usesCRLF {
            cleaned = cleaned
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r\n")
        } else {
            cleaned = cleaned.replacingOccurrences(of: "\r\n", with: "\n")
        }
        if original.hasSuffix("\r\n") {
            if !cleaned.isEmpty && !cleaned.hasSuffix("\r\n") {
                cleaned += "\r\n"
            }
        } else if original.hasSuffix("\n") {
            if !cleaned.isEmpty && !cleaned.hasSuffix("\n") {
                cleaned += "\n"
            }
        }
        return cleaned
    }

    private func diffLineColor(_ line: String, palette: IDEColorPalette) -> Color {
        if line.hasPrefix("+") { return .green }
        if line.hasPrefix("-") { return .red }
        if line.hasPrefix("@@") { return palette.isDark ? .cyan : .blue }
        return Color(hex: palette.foreground)
    }

    private func diffLineBg(_ line: String) -> Color {
        if line.hasPrefix("+") { return Color.green.opacity(0.14) }
        if line.hasPrefix("-") { return Color.red.opacity(0.14) }
        return .clear
    }
}
