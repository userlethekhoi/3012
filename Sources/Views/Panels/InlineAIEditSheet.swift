import SwiftUI

/// Cursor-style `Cmd+K` Inline AI Edit sheet: shows the exact selected code (or block around cursor),
/// generates a surgical replacement with live BoundedLineDiff preview, and applies it Undo-safely.
public struct InlineAIEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var preferences: EditorPreferences

    let fileName: String
    let languageName: String
    let fullCode: String
    let targetRange: NSRange
    let originalSnippet: String
    let onApplyReplacement: (NSRange, String) -> Void

    @State private var instruction: String = ""
    @State private var generatedCode: String = ""
    @State private var isGenerating: Bool = false
    @State private var statusMessage: String? = nil
    @State private var errorMessage: String? = nil
    @State private var streamTask: Task<Void, Never>? = nil
    @State private var activeGenerationID = UUID()

    public init(
        fileName: String,
        languageName: String,
        fullCode: String,
        selectedRange: NSRange,
        aiService: AIAgentService,
        preferences: EditorPreferences,
        onApplyReplacement: @escaping (NSRange, String) -> Void
    ) {
        self.fileName = fileName
        self.languageName = languageName
        self.fullCode = fullCode
        self.aiService = aiService
        self.preferences = preferences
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

    private var isSensitiveFile: Bool {
        AgentContextSecretGuard.isSensitivePath(fileName)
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
                            "Inline edit \(targetLineCount) line(s) (Undo-safe)"
                        ))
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
                        if isSensitiveFile {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "lock.shield.fill")
                                    .foregroundColor(.orange)
                                    .font(.system(size: 14))
                                Text(preferences.tr(
                                    "3012 Secret Guard đã chặn gửi file nhạy cảm (`\(fileName)`) lên Cloud AI để bảo vệ khóa và mật khẩu cục bộ.",
                                    "3012 Secret Guard blocked sending sensitive file (`\(fileName)`) to Cloud AI to protect local secrets and credentials."
                                ))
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
                        if !generatedCode.isEmpty {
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
                if !generatedCode.isEmpty && !isGenerating {
                    Divider()
                    HStack(spacing: 10) {
                        Button {
                            generatedCode = ""
                            statusMessage = nil
                        } label: {
                            Text(preferences.tr("Bỏ qua", "Discard"))
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.secondary.opacity(0.16))
                                .foregroundColor(.primary)
                                .cornerRadius(9)
                        }
                        .buttonStyle(.plain)

                        Button {
                            onApplyReplacement(targetRange, generatedCode)
                            dismiss()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                Text(preferences.tr("Áp dụng vào Editor", "Accept Edit"))
                            }
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .cornerRadius(9)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(Color(uiColor: .systemBackground))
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

    private func runInlineGeneration() {
        if isSensitiveFile {
            errorMessage = preferences.tr(
                "3012 Secret Guard đã chặn gửi `\(fileName)` lên Cloud AI.",
                "3012 Secret Guard blocked sending `\(fileName)` to Cloud AI."
            )
            statusMessage = nil
            return
        }

        let prompt = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isGenerating else { return }

        errorMessage = nil
        generatedCode = ""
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
                errorMessage = err.localizedDescription
                statusMessage = nil
            case .success(let res):
                generatedCode = Self.normalizeReplacement(res.text, matching: originalSnippet)
                let fallbackNote = res.switchedFrom.map { " (Fallback from \($0))" } ?? ""
                statusMessage = preferences.tr("Hoàn tất • ", "Ready • ") + res.modelLabel + fallbackNote

                if !res.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let projectName: String
                    if let path = aiService.currentProjectPath, !path.isEmpty {
                        let last = URL(fileURLWithPath: path).lastPathComponent
                        projectName = last.isEmpty ? "Workspace" : last
                    } else {
                        projectName = "Workspace"
                    }
                    let labelParts = res.modelLabel.components(separatedBy: " • ")
                    let providerName = labelParts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "AI"
                    let modelID = labelParts.count > 1
                        ? labelParts.dropFirst().joined(separator: " • ").trimmingCharacters(in: .whitespacesAndNewlines)
                        : res.modelLabel
                    let inputTokens = AITokenUsageStore.estimateTokens(for: sysPrompt + "\n" + userTurn)
                    let outputTokens = AITokenUsageStore.estimateTokens(for: res.text)
                    _ = MultiAgentOrchestratorService.shared.recordUsage(
                        projectName: projectName,
                        providerName: providerName,
                        modelID: modelID,
                        inputTokens: inputTokens,
                        outputTokens: outputTokens
                    )
                }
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
