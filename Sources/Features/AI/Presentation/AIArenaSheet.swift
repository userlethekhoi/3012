import SwiftUI
import UIKit

/// AI Model Arena: run 2 configured AI profiles side-by-side on the exact same prompt & code context,
/// compare latency/quality live, and copy or adopt the winning response in 1 tap.
public struct AIArenaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences

    @State private var leftProfileID: UUID? = nil
    @State private var rightProfileID: UUID? = nil
    @State private var promptInput: String = ""
    @State private var includeActiveFile: Bool = true

    @State private var leftText: String = ""
    @State private var rightText: String = ""
    @State private var leftMeta: String = ""
    @State private var rightMeta: String = ""
    @State private var leftRunning: Bool = false
    @State private var rightRunning: Bool = false
    @State private var noticeBanner: String? = nil

    @State private var leftTask: Task<Void, Never>? = nil
    @State private var rightTask: Task<Void, Never>? = nil
    @State private var battleGeneration: UInt64 = 0

    public init(
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences
    ) {
        self.aiService = aiService
        self.workspace = workspace
        self.preferences = preferences
    }

    private var eligibleProfiles: [AIProviderProfile] {
        aiService.profiles.filter {
            $0.format != .codexAccount && !aiService.isProfileBusinessIsolated($0)
        }
    }

    private var isActiveProfileBusinessIsolated: Bool {
        aiService.activeProfile.map(aiService.isProfileBusinessIsolated) == true
    }

    private var isAnyRunning: Bool { leftRunning || rightRunning }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                if isActiveProfileBusinessIsolated {
                    VStack(spacing: 12) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 34))
                            .foregroundColor(.orange)
                        Text(preferences.tr(
                            "Đã chặn Arena bởi Cách ly Business/Edu",
                            "Arena Blocked by Business/Edu Isolation"
                        ))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        Text(preferences.tr(
                            "Bạn đang ở Workspace Business/Edu (\(aiService.activeProfile?.localWorkspaceName ?? aiService.activeProfile?.name ?? "Business")). Để bảo mật dữ liệu tổ chức, chế độ cách ly chặn chạy so sánh song song nhiều model bên ngoài. Hãy chuyển sang profile cá nhân để dùng AI Model Arena.",
                            "You are currently on a Business/Edu-isolated workspace ({0}). To protect organization data, workspace isolation blocks simultaneous cross-model Arena runs. Switch to a personal profile to use AI Model Arena.", values: ["\(aiService.activeProfile?.localWorkspaceName ?? aiService.activeProfile?.name ?? "Business")"]))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if eligibleProfiles.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.split.2x1")
                            .font(.system(size: 34))
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Chưa có cấu hình AI để so sánh", "No AI Profiles Configured"))
                            .font(.headline)
                        Text(preferences.tr(
                            "Thêm ít nhất 2 nhà cung cấp AI (như Groq Free, Gemini Free, GitHub Models, DeepSeek...) trong Cấu hình AI để so sánh trực tiếp trong Arena.",
                            "Add at least 2 AI providers (e.g. Groq Free, Gemini Free, GitHub Models, DeepSeek) in AI Settings to battle them side-by-side."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Model A vs Model B Selector Bar
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            profilePicker(label: "Model A", selection: $leftProfileID, accent: .blue)
                            Text("VS")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundColor(.orange)
                            profilePicker(label: "Model B", selection: $rightProfileID, accent: .purple)
                        }

                        HStack(spacing: 8) {
                            TextField(
                                preferences.tr("Nhập bài toán / yêu cầu code để 2 model đấu trực tiếp...", "Enter prompt to benchmark both models..."),
                                text: $promptInput
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                            .onSubmit { startArenaBattle() }

                            if isAnyRunning {
                                Button {
                                    stopBattle()
                                } label: {
                                    Image(systemName: "stop.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(.red)
                                }
                            } else {
                                Button {
                                    startArenaBattle()
                                } label: {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.system(size: 26))
                                        .foregroundColor(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : Color.accentColor)
                                }
                                .disabled(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        HStack {
                            if let tab = workspace.activeTab {
                                Toggle(preferences.tr("Đính kèm file \(tab.title)", "Attach {0}", values: ["\(tab.title)"]), isOn: $includeActiveFile)
                                    .font(.caption)
                            }
                            Spacer()
                            if let noticeBanner {
                                Text(noticeBanner)
                                    .font(.caption2.bold())
                                    .foregroundColor(.green)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))

                    Divider()

                    // Side-by-Side (Wide) or Stacked (Compact iPhone) Output Cards
                    GeometryReader { geo in
                        if geo.size.width >= 620 {
                            HStack(spacing: 10) {
                                arenaCard(title: L10n.tr("Mô hình A", "Model A"), accent: .blue, meta: leftMeta, text: leftText, running: leftRunning, palette: palette)
                                arenaCard(title: L10n.tr("Mô hình B", "Model B"), accent: .purple, meta: rightMeta, text: rightText, running: rightRunning, palette: palette)
                            }
                            .padding(10)
                        } else {
                            VStack(spacing: 10) {
                                arenaCard(title: L10n.tr("Mô hình A", "Model A"), accent: .blue, meta: leftMeta, text: leftText, running: leftRunning, palette: palette)
                                arenaCard(title: L10n.tr("Mô hình B", "Model B"), accent: .purple, meta: rightMeta, text: rightText, running: rightRunning, palette: palette)
                            }
                            .padding(10)
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("AI Model Arena", "AI model comparison"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        stopBattle()
                        dismiss()
                    }
                }
            }
            .onAppear {
                if leftProfileID == nil || !eligibleProfiles.contains(where: { $0.id == leftProfileID }) {
                    if let activeID = aiService.activeProfile?.id,
                       eligibleProfiles.contains(where: { $0.id == activeID }) {
                        leftProfileID = activeID
                    } else {
                        leftProfileID = eligibleProfiles.first?.id
                    }
                }
                if rightProfileID == nil || !eligibleProfiles.contains(where: { $0.id == rightProfileID }) {
                    rightProfileID = eligibleProfiles.first(where: { $0.id != leftProfileID })?.id ?? eligibleProfiles.first?.id
                }
            }
            .onDisappear {
                stopBattle()
            }
        }
    }

    @ViewBuilder
    private func profilePicker(label: String, selection: Binding<UUID?>, accent: Color) -> some View {
        Menu {
            ForEach(eligibleProfiles) { profile in
                Button {
                    selection.wrappedValue = profile.id
                } label: {
                    if selection.wrappedValue == profile.id {
                        Label("\(profile.name) (\(profile.resolvedModelID))", systemImage: "checkmark")
                    } else {
                        Text("\(profile.name) (\(profile.resolvedModelID))")
                    }
                }
            }
        } label: {
            let chosen = eligibleProfiles.first(where: { $0.id == selection.wrappedValue })
            HStack(spacing: 4) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(chosen?.name ?? label)
                    .font(.system(size: 11.5, weight: .bold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(accent.opacity(0.14))
            .foregroundColor(accent)
            .cornerRadius(7)
        }
    }

    @ViewBuilder
    private func arenaCard(
        title: String,
        accent: Color,
        meta: String,
        text: String,
        running: Bool,
        palette: IDEColorPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(accent)
                if running {
                    ProgressView().scaleEffect(0.65)
                }
                Text(meta)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                if !text.isEmpty && !running {
                    Button {
                        UIPasteboard.general.string = text
                        noticeBanner = preferences.tr("Đã chọn & chép kết quả \(title)!", "Copied {0} winner response!", values: ["\(title)"])
                    } label: {
                        Text(preferences.tr("Chọn & Chép", "Pick & Copy"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.20))
                            .foregroundColor(accent)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(hex: palette.headerBackground))

            Divider()

            ScrollView {
                Text(text.isEmpty ? (running ? "..." : preferences.tr("Chưa có phản hồi.", "No response yet.")) : text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .textSelection(.enabled)
            }
            .background(Color(hex: palette.editorBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(accent.opacity(0.35), lineWidth: 1))
    }

    private func stopBattle() {
        battleGeneration &+= 1
        leftTask?.cancel()
        rightTask?.cancel()
        leftTask = nil
        rightTask = nil
        leftRunning = false
        rightRunning = false
    }

    private func startArenaBattle() {
        guard !isActiveProfileBusinessIsolated else {
            stopBattle()
            noticeBanner = preferences.tr(
                "Đã chặn bởi Cách ly Business/Edu.",
                "Blocked by Business/Edu Isolation."
            )
            return
        }
        let cleanPrompt = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else { return }
        stopBattle()
        battleGeneration &+= 1
        let currentGen = battleGeneration
        noticeBanner = nil
        leftText = ""
        rightText = ""
        leftMeta = ""
        rightMeta = ""

        var fullUserPrompt = cleanPrompt
        if includeActiveFile,
           let active = workspace.activeTab,
           !active.isReadOnlyLargeFile,
           let rel = workspace.relativePathIfInsideRoot(active.fileURL),
           !WorkspaceManager.hasSymlinkInRelativeChain(rel, under: workspace.rootURL),
           !AgentContextSecretGuard.isSensitivePath(rel),
           !AgentContextSecretGuard.isSensitivePath(WorkspaceManager.canonicalPath(active.fileURL)) {
            let snippet = String(active.content.prefix(5000))
            let sanitizedSnippet = Self.redactInlineSecrets(in: snippet, relativePath: rel)
            fullUserPrompt += "\n\nActive File (\(rel)):\n```\n\(sanitizedSnippet)\n```"
        }
        let sysPrompt = "You are a senior software engineer competing in a live coding benchmark. Give a concise, accurate, directly usable answer."
        let history = [AIChatTurn(role: .user, text: fullUserPrompt)]

        let resolvedLeftID = leftProfileID.flatMap { id in
            eligibleProfiles.contains(where: { $0.id == id }) ? id : nil
        }
        let resolvedRightID = rightProfileID.flatMap { id in
            eligibleProfiles.contains(where: { $0.id == id }) ? id : nil
        }

        if let lid = resolvedLeftID {
            leftRunning = true
            leftTask = Task { @MainActor in
                defer {
                    if battleGeneration == currentGen {
                        leftRunning = false
                    }
                }
                let t0 = Date()
                let prepared = await aiService.streamDirectTurn(profileID: lid, systemPrompt: sysPrompt, history: history)
                guard battleGeneration == currentGen, !Task.isCancelled else { return }
                switch prepared {
                case .failure(let err):
                    guard battleGeneration == currentGen else { return }
                    leftMeta = "Error"
                    leftText = err.localizedDescription
                case .success(let req):
                    guard battleGeneration == currentGen else { return }
                    leftMeta = req.modelLabel
                    do {
                        for try await chunk in req.stream {
                            guard battleGeneration == currentGen, !Task.isCancelled else { return }
                            leftText += chunk
                        }
                        guard battleGeneration == currentGen, !Task.isCancelled else { return }
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        leftMeta = "\(req.modelLabel) • \(ms)ms • \(leftText.count) ch"
                    } catch {
                        guard battleGeneration == currentGen, !Task.isCancelled else { return }
                        leftText += "\n\n[Error] \(error.localizedDescription)"
                    }
                }
            }
        }

        if let rid = resolvedRightID {
            rightRunning = true
            rightTask = Task { @MainActor in
                defer {
                    if battleGeneration == currentGen {
                        rightRunning = false
                    }
                }
                let t0 = Date()
                let prepared = await aiService.streamDirectTurn(profileID: rid, systemPrompt: sysPrompt, history: history)
                guard battleGeneration == currentGen, !Task.isCancelled else { return }
                switch prepared {
                case .failure(let err):
                    guard battleGeneration == currentGen else { return }
                    rightMeta = "Error"
                    rightText = err.localizedDescription
                case .success(let req):
                    guard battleGeneration == currentGen else { return }
                    rightMeta = req.modelLabel
                    do {
                        for try await chunk in req.stream {
                            guard battleGeneration == currentGen, !Task.isCancelled else { return }
                            rightText += chunk
                        }
                        guard battleGeneration == currentGen, !Task.isCancelled else { return }
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        rightMeta = "\(req.modelLabel) • \(ms)ms • \(rightText.count) ch"
                    } catch {
                        guard battleGeneration == currentGen, !Task.isCancelled else { return }
                        rightText += "\n\n[Error] \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    // MARK: - Inline Secret Redaction

    private static let pemBlockRegex = try? NSRegularExpression(
        pattern: #"-----BEGIN (?:(?:RSA|EC|DSA|OPENSSH|ENCRYPTED|PGP) )?PRIVATE KEY-----[\s\S]*?(?:-----END (?:(?:RSA|EC|DSA|OPENSSH|ENCRYPTED|PGP) )?PRIVATE KEY-----|$)"#,
        options: []
    )

    private static let directSecretTokenRegexes: [(regex: NSRegularExpression?, template: String)] = [
        (try? NSRegularExpression(pattern: #"(?<![A-Z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Z0-9])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])(?:ghp_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}|gh[ousr]_[A-Za-z0-9]{36,})(?![A-Za-z0-9_])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])(?:sk-proj-[A-Za-z0-9_\-]{20,}|sk-[A-Za-z0-9]{20,}T3BlbkFJ[A-Za-z0-9]{20,}|sk-(?!ant-|or-v1-|live_|test_)[A-Za-z0-9]{32,})(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])sk-ant-(?:api\d{2}-)?[A-Za-z0-9_\-]{20,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])gsk_[A-Za-z0-9]{20,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])sk-or-v1-[A-Za-z0-9]{24,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])AIza[0-9A-Za-z_\-]{35}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])(?:sk|rk)_live_[0-9A-Za-z]{16,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])xox[baprs]-[0-9A-Za-z\-]{10,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"https://hooks\.slack\.com/services/T[A-Z0-9]{8,}/B[A-Z0-9]{8,}/[A-Za-z0-9]{20,}"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"https://(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks/\d{16,22}/[A-Za-z0-9_\-]{40,}"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![0-9A-Za-z_\-:])\d{8,11}:AA[A-Za-z0-9_\-]{30,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])eyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-\.])SG\.[A-Za-z0-9_\-]{16,}\.[A-Za-z0-9_\-]{16,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])npm_[A-Za-z0-9]{30,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])pypi-(?:AgEIcHlwaS5vcmc[A-Za-z0-9_\-]{20,}|[A-Za-z0-9_\-]{32,})(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])hf_[A-Za-z0-9]{24,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_\-])glpat-[A-Za-z0-9_\-]{12,}(?![A-Za-z0-9_\-])"#, options: []), "[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?i)\b(Bearer\s+)[A-Za-z0-9._\-+/=]{12,}"#, options: []), "$1[REDACTED]")
    ]

    private static let flaggedLineSecretRegexes: [(regex: NSRegularExpression?, template: String)] = [
        (try? NSRegularExpression(pattern: #"(?i)\b(postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|redis|rediss|amqps?)://([^/\s:@"'`]+):([^\s/"'`]{3,})@"#, options: []), "$1://$2:[REDACTED]@"),
        (try? NSRegularExpression(pattern: #"(?i)(\b(?:aws_secret_access_key|aws_secret_key|awssecretaccesskey)\b["']?\s*[:=]\s*["']?)([A-Za-z0-9/+=]{40})(?![A-Za-z0-9/+=])"#, options: []), "$1[REDACTED]"),
        (try? NSRegularExpression(pattern: #"(?i)(\b[A-Z0-9_]{0,32}(?:API_?KEY|SECRET_?KEY|ACCESS_?TOKEN|AUTH_?TOKEN|CLIENT_?SECRET|PRIVATE_?KEY|DB_?PASS(?:WORD)?|PASSWORD|PASSWD|WEBHOOK_?SECRET|SIGNING_?SECRET)[A-Z0-9_]{0,32}\b["']?\s*[:=]\s*["'])([^"'\r\n]{12,160})(["'])"#, options: []), "$1[REDACTED]$3")
    ]

    private static func redactInlineSecrets(in raw: String, relativePath: String) -> String {
        guard !raw.isEmpty else { return raw }

        var sanitized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if let pemRegex = pemBlockRegex {
            let fullRange = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
            sanitized = pemRegex.stringByReplacingMatches(in: sanitized, options: [], range: fullRange, withTemplate: "[REDACTED]")
        }

        for entry in directSecretTokenRegexes {
            guard let regex = entry.regex else { continue }
            let fullRange = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
            sanitized = regex.stringByReplacingMatches(in: sanitized, options: [], range: fullRange, withTemplate: entry.template)
        }

        let scannerFindings = PreCommitSecretScanner.scanFile(
            relativePath: relativePath,
            content: sanitized,
            maxFindings: 200
        )
        let flaggedLines = Set(scannerFindings.compactMap { $0.lineNumber > 0 ? $0.lineNumber : nil })
        if !flaggedLines.isEmpty {
            var lines = sanitized.components(separatedBy: "\n")
            for lineNo in flaggedLines {
                let idx = lineNo - 1
                guard lines.indices.contains(idx) else { continue }
                var line = lines[idx]
                for entry in flaggedLineSecretRegexes {
                    guard let regex = entry.regex else { continue }
                    let lineRange = NSRange(line.startIndex..<line.endIndex, in: line)
                    line = regex.stringByReplacingMatches(in: line, options: [], range: lineRange, withTemplate: entry.template)
                }
                lines[idx] = line
            }
            sanitized = lines.joined(separator: "\n")
        }

        let remainingFindings = PreCommitSecretScanner.scanFile(
            relativePath: relativePath,
            content: sanitized,
            maxFindings: 200
        )
        let remainingLines = Set(remainingFindings.compactMap { $0.lineNumber > 0 ? $0.lineNumber : nil })
        if !remainingLines.isEmpty {
            var lines = sanitized.components(separatedBy: "\n")
            for lineNo in remainingLines {
                let idx = lineNo - 1
                guard lines.indices.contains(idx) else { continue }
                lines[idx] = "[REDACTED]"
            }
            sanitized = lines.joined(separator: "\n")
        }

        return sanitized
    }
}
