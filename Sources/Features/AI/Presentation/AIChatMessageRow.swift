import Foundation
import SwiftUI
import UIKit

// MARK: - Bounded Image, Markdown Block & Inline AttributedString Caches

enum AIChatImageCache {
    static let shared: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 36 * 1024 * 1024
        return cache
    }()

    static func image(for attachment: AIAttachmentImage) -> UIImage? {
        let key = attachment.id.uuidString as NSString
        if let cached = shared.object(forKey: key) {
            return cached
        }
        guard let decoded = UIImage(data: attachment.jpegData) else { return nil }
        let pixelCost = Int(decoded.size.width * decoded.scale * decoded.size.height * decoded.scale * 4)
        shared.setObject(decoded, forKey: key, cost: max(1, pixelCost))
        return decoded
    }
}

private final class CachedMarkdownBlocks: NSObject {
    let blocks: [AIMarkdownBlock]
    init(_ blocks: [AIMarkdownBlock]) {
        self.blocks = blocks
    }
}

enum AIMarkdownBlockCache {
    private static let shared: NSCache<NSString, CachedMarkdownBlocks> = {
        let cache = NSCache<NSString, CachedMarkdownBlocks>()
        cache.countLimit = 160
        cache.totalCostLimit = 10 * 1024 * 1024
        return cache
    }()

    static func blocks(messageID: UUID, text: String) -> [AIMarkdownBlock] {
        let key = "\(messageID.uuidString):\(text.count):\(text.hashValue)" as NSString
        if let cached = shared.object(forKey: key) {
            return cached.blocks
        }
        let parsed = AIMarkdownBlockParser.parse(text)
        shared.setObject(CachedMarkdownBlocks(parsed), forKey: key, cost: max(1, text.utf8.count * 2))
        return parsed
    }
}

private final class CachedAttributedMarkdown: NSObject {
    let value: AttributedString
    init(_ value: AttributedString) {
        self.value = value
    }
}

enum AIInlineMarkdownCache {
    private static let shared: NSCache<NSString, CachedAttributedMarkdown> = {
        let cache = NSCache<NSString, CachedAttributedMarkdown>()
        cache.countLimit = 384
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func rendered(cacheKey: String, text: String) -> AttributedString {
        let nsKey = "\(cacheKey):\(text.count):\(text.hashValue)" as NSString
        if let cached = shared.object(forKey: nsKey) {
            return cached.value
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        shared.setObject(CachedAttributedMarkdown(parsed), forKey: nsKey, cost: max(1, text.utf8.count * 2))
        return parsed
    }
}

// MARK: - Pure AI Intermediary Branding & Theme Helpers

enum AIChatBrandingHelper {
    static func sanitizedName(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.hasPrefix("3012") && lower.contains("free") {
            return "Kilo Free"
        }
        if lower.hasPrefix("3012 ") {
            text = String(text.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cleanedLower = text.lowercased()
        if cleanedLower.isEmpty || cleanedLower == "3012" || cleanedLower == "ai" || cleanedLower == "agent" || cleanedLower == "coding agent" {
            return "Assistant"
        }
        return text
    }

    static func providerDisplayName(for profile: AIProviderProfile?) -> String {
        guard let profile else { return "Assistant" }
        switch profile.format {
        case .chatgptLocalOAuth, .codexAccount:
            return "ChatGPT"
        case .githubCopilot:
            return "GitHub Copilot"
        case .appleOnDevice:
            return "Apple On-Device"
        default:
            break
        }
        if profile.presetID == "builtin_free_ai" || profile.chatBrand == .kilo {
            return "Kilo Free"
        }
        if profile.presetID == "ai_horde_free" || profile.chatBrand == .aihorde {
            return "AI Horde"
        }
        if profile.presetID == "anthropic" || profile.chatBrand == .claude {
            return "Claude"
        }
        if profile.presetID == "gemini" || profile.chatBrand == .gemini {
            return "Gemini"
        }
        if profile.presetID == "openai" || profile.presetID == "openai_responses" || profile.chatBrand == .openai {
            return "ChatGPT"
        }
        if let brand = profile.chatBrand ?? profile.displayBrand, brand != .kilo {
            return brand.displayName
        }
        return sanitizedName(profile.name)
    }

    static func shortModelName(_ rawModel: String, fallback: String) -> String {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != "Chọn model",
              trimmed != "Chưa cấu hình" else {
            return fallback
        }
        let lower = trimmed.lowercased()
        if lower == "kilo-auto/free" {
            return "Kilo Free"
        }
        if lower == "openrouter/free" {
            return "OpenRouter Free"
        }
        if let slashIdx = trimmed.lastIndex(of: "/") {
            let tail = String(trimmed[trimmed.index(after: slashIdx)...]).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty {
                return tail
            }
        }
        return trimmed
    }

    static func assistantBrand(for message: AIChatMessage) -> AIProviderBrand? {
        if let brandID = message.providerBrandID, let parsed = AIProviderBrand(rawValue: brandID) {
            return parsed
        }
        if let model = message.modelLabel, let inferred = AIProviderBrand.model(model) {
            return inferred
        }
        if let provider = message.providerLabel {
            let low = provider.lowercased()
            if low.contains("chatgpt") || low.contains("openai") { return .openai }
            if low.contains("claude") || low.contains("anthropic") { return .claude }
            if low.contains("gemini") || low.contains("google") { return .gemini }
            if low.contains("deepseek") { return .deepseek }
            if low.contains("kilo") { return .kilo }
        }
        return nil
    }

    static func assistantLabel(for message: AIChatMessage) -> String {
        let providerFallback: String = {
            if let brand = assistantBrand(for: message) {
                if brand == .kilo { return "Kilo Free" }
                if brand == .openai { return "ChatGPT" }
                return brand.displayName
            }
            if let provider = message.providerLabel, !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return sanitizedName(provider)
            }
            return "Assistant"
        }()

        if let rawModel = message.modelLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !rawModel.isEmpty {
            return shortModelName(rawModel, fallback: providerFallback)
        }
        return providerFallback
    }

    static func modeShortPillTitle(_ mode: AgentChatMode) -> String {
        switch mode {
        case .ask: return "Chat"
        case .plan: return "Plan"
        case .agent: return "Agent"
        }
    }

    static func modeAccentColor(_ mode: AgentChatMode, theme: StudioAIChatTheme) -> Color {
        switch mode {
        case .ask: return theme.accent
        case .plan: return theme.warning
        case .agent: return theme.accentSecondary
        }
    }

    static func modeAccentColor(_ mode: AgentChatMode, palette: IDEColorPalette) -> Color {
        modeAccentColor(mode, theme: StudioAIChatTheme.resolve(for: palette))
    }

    static func permissionColor(_ level: AgentPermissionLevel) -> Color {
        switch level {
        case .readOnly: return .blue
        case .askEveryAction: return .orange
        case .workspaceSafeAuto: return .green
        case .fullAutoGuardrailed: return .purple
        }
    }

    static func permissionCompactCode(_ level: AgentPermissionLevel) -> String {
        switch level {
        case .readOnly: return "L0"
        case .askEveryAction: return "L1"
        case .workspaceSafeAuto: return "L2"
        case .fullAutoGuardrailed: return "L3"
        }
    }

    static func subtleHairlineColor(_ palette: IDEColorPalette) -> Color {
        StudioAIChatTheme.resolve(for: palette).border
    }

    static func elevatedSurfaceColor(_ palette: IDEColorPalette) -> Color {
        StudioAIChatTheme.resolve(for: palette).elevatedChip
    }

    static func userBubbleFill(_ palette: IDEColorPalette) -> Color {
        StudioAIChatTheme.resolve(for: palette).userBubble
    }

    static func userBubbleBorder(_ palette: IDEColorPalette) -> Color {
        StudioAIChatTheme.resolve(for: palette).border
    }
}

// MARK: - Full-Screen Image Lightbox Sheet

struct AIImageLightboxSheet: View {
    let attachment: AIAttachmentImage
    let isVietnamese: Bool
    let onDismiss: () -> Void

    @State private var scale: CGFloat = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let uiImage = AIChatImageCache.image(for: attachment) {
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(16)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    scale = min(4.0, max(1.0, value))
                                }
                                .onEnded { value in
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        scale = value < 1.1 ? 1.0 : min(4.0, value)
                                    }
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.18)) {
                                scale = scale > 1.05 ? 1.0 : 2.2
                            }
                        }
                }
            } else {
                Text(isVietnamese ? "Không thể hiển thị hình ảnh." : "Unable to display image.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.18))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(16)
            .accessibilityLabel(isVietnamese ? "Đóng xem ảnh" : "Close Image Preview")
        }
    }
}

// MARK: - Styled Code Block View (24pt Canvas, Run, Apply, Insert & Copy Micro-Pills)

private struct AIChatCodeBlockView: View {
    let language: String
    let code: String
    let theme: StudioAIChatTheme
    let isVietnamese: Bool
    let onInsertCodeInEditor: ((String) -> Void)?
    let onOpenCodeCanvas: ((String, String) -> Void)?
    let onSmartApplyCode: ((String, String) -> Void)?
    let onRunCodeSnippet: ((String, String) -> Void)?

    @State private var didCopy: Bool = false
    @State private var didInsert: Bool = false

    private static let runnableLanguages: Set<String> = [
        "js", "javascript", "ts", "typescript",
        "py", "python",
        "c", "cpp", "c++",
        "swift", "go", "rs", "rust",
        "sql", "sqlite"
    ]

    private var canRunSnippet: Bool {
        guard onRunCodeSnippet != nil else { return false }
        let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.runnableLanguages.contains(normalized)
    }

    private var visibleActionCount: Int {
        var count = 1 // Copy
        if onOpenCodeCanvas != nil { count += 1 }
        if canRunSnippet { count += 1 }
        if onSmartApplyCode != nil { count += 1 }
        if onInsertCodeInEditor != nil { count += 1 }
        return count
    }

    private var codeActionButtons: some View {
        HStack(spacing: 5) {
            if let onOpenCodeCanvas {
                StudioMicroPillButton(
                    title: "",
                    icon: "arrow.up.left.and.arrow.down.right",
                    tone: .neutral,
                    theme: theme,
                    height: 24,
                    horizontalPadding: 7
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onOpenCodeCanvas(language, code)
                }
                .accessibilityLabel(isVietnamese ? "Mở Code Canvas" : "Open Code Canvas")
            }

            if canRunSnippet, let onRunCodeSnippet {
                StudioMicroPillButton(
                    title: isVietnamese ? "Chạy" : "Run",
                    icon: "play.fill",
                    tone: .positive,
                    theme: theme,
                    height: 24,
                    horizontalPadding: 8
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onRunCodeSnippet(language, code)
                }
                .accessibilityLabel(isVietnamese ? "Chạy đoạn mã" : "Run Code Snippet")
            }

            if let onSmartApplyCode {
                StudioMicroPillButton(
                    title: isVietnamese ? "Áp dụng" : "Apply",
                    icon: "doc.badge.gearshape",
                    tone: .accent,
                    theme: theme,
                    height: 24,
                    horizontalPadding: 8
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onSmartApplyCode(language, code)
                }
                .accessibilityLabel(isVietnamese ? "Áp dụng vào file đang mở" : "Smart Apply to File")
            }

            if let onInsertCodeInEditor {
                StudioMicroPillButton(
                    title: didInsert
                        ? (isVietnamese ? "Đã chèn" : "Inserted")
                        : (isVietnamese ? "Chèn" : "Insert"),
                    icon: didInsert ? "checkmark" : "text.insert",
                    tone: didInsert ? .positive : (onSmartApplyCode == nil ? .accent : .neutral),
                    theme: theme,
                    height: 24,
                    horizontalPadding: 8
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onInsertCodeInEditor(code)
                    didInsert = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        didInsert = false
                    }
                }
            }

            StudioMicroPillButton(
                title: didCopy
                    ? (isVietnamese ? "Đã chép" : "Copied")
                    : (isVietnamese ? "Chép" : "Copy"),
                icon: didCopy ? "checkmark" : "doc.on.doc",
                tone: didCopy ? .positive : .neutral,
                theme: theme,
                height: 24,
                horizontalPadding: 8
            ) {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                UIPasteboard.general.string = code
                didCopy = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_400_000_000)
                    didCopy = false
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(theme.elevatedChip)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                    .fixedSize(horizontal: true, vertical: false)

                if visibleActionCount <= 2 {
                    Spacer(minLength: 4)
                    codeActionButtons
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        codeActionButtons
                    }
                    .frame(height: 24)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.codeHeader)

            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(theme.textPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(minWidth: 160, alignment: .leading)
            }
            .background(theme.codeBody)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }
}

// MARK: - Decoupled TTS Read-Aloud Leaf Button (Observes AISpeechService Only)

private struct StudioMessageSpeakButton: View {
    let messageID: UUID
    let text: String
    let theme: StudioAIChatTheme
    let isVietnamese: Bool

    @ObservedObject private var speech = AISpeechService.shared

    private var isThisMessageSpeaking: Bool {
        speech.isSpeaking && speech.speakingMessageID == messageID
    }

    var body: some View {
        StudioIconChipButton(
            systemImage: isThisMessageSpeaking ? "stop.circle.fill" : "speaker.wave.2",
            theme: theme,
            size: 26,
            iconSize: 11.5,
            tint: isThisMessageSpeaking ? theme.accent : theme.textSecondary,
            fill: isThisMessageSpeaking
                ? theme.accent.opacity(theme.isDark ? 0.18 : 0.12)
                : theme.elevatedChip,
            borderColor: isThisMessageSpeaking
                ? theme.accent.opacity(0.36)
                : theme.border,
            isDisabled: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            accessibilityLabel: isThisMessageSpeaking
                ? (isVietnamese ? "Dừng đọc phản hồi" : "Stop Reading Aloud")
                : (isVietnamese ? "Đọc phản hồi thành tiếng" : "Read Response Aloud")
        ) {
            AgentBackgroundCoordinator.shared.triggerLightHaptic()
            speech.toggle(messageID: messageID, text: text, isVietnamese: isVietnamese)
        }
    }
}

// MARK: - Shared Collapsible Thinking / Reasoning Disclosure Pill

struct AIChatThinkingDisclosureView: View {
    let thinkingText: String
    let durationSec: Double?
    let isLiveThinking: Bool
    let palette: IDEColorPalette
    let isVietnamese: Bool

    @State private var isExpanded: Bool = false

    private var durationBadge: String {
        if let dur = durationSec, dur > 0 {
            return String(format: "%.1fs", dur)
        }
        return isLiveThinking ? "…" : ""
    }

    var body: some View {
        let theme = StudioAIChatTheme.resolve(for: palette)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    if isLiveThinking {
                        StudioThinkingRingView(size: 12, lineWidth: 1.5)
                    } else {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(theme.accentSecondary)
                    }
                    Text(
                        isLiveThinking
                            ? (isVietnamese ? "Đang suy luận…" : "Reasoning…")
                            : (isVietnamese ? "Quá trình suy luận" : "Thought process")
                    )
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                    if !durationBadge.isEmpty {
                        Text(durationBadge)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(theme.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(theme.textSecondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView {
                    Text(thinkingText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(theme.textSecondary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 180)
                .padding(.horizontal, 10)
                .padding(.bottom, 9)
            }
        }
        .background(theme.accentSecondary.opacity(theme.isDark ? 0.09 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.accentSecondary.opacity(0.24), lineWidth: 0.5)
        )
    }
}

// MARK: - Shared Compact Grouped Tool Timeline

struct AIChatToolTimelineView: View {
    let steps: [AgentInlineToolStep]
    let palette: IDEColorPalette
    let isVietnamese: Bool

    @State private var isExpanded: Bool = false

    private func summaryInfo(theme: StudioAIChatTheme) -> (text: String, accent: Color, hasRunning: Bool, hasFailed: Bool) {
        var readCount = 0
        var editCount = 0
        var checkCount = 0
        var hasRunning = false
        var hasFailed = false

        for step in steps {
            if step.statusRaw == OnDeviceAgentStepStatus.running.rawValue
                || step.statusRaw == OnDeviceAgentStepStatus.awaitingApproval.rawValue {
                hasRunning = true
            } else if step.statusRaw == OnDeviceAgentStepStatus.failed.rawValue
                || step.statusRaw == OnDeviceAgentStepStatus.denied.rawValue {
                hasFailed = true
            }
            if let kind = AgentToolKind(rawValue: step.toolName) {
                if kind.isFileMutation {
                    editCount += 1
                } else if kind.isCommandExecution || kind == .getDiagnostics || kind == .getConsoleLogs || kind == .gitCommit {
                    checkCount += 1
                } else {
                    readCount += 1
                }
            } else {
                readCount += 1
            }
        }

        var segments: [String] = [
            isVietnamese
                ? "Đã dùng \(steps.count) công cụ"
                : "Used \(steps.count) tool\(steps.count == 1 ? "" : "s")"
        ]
        if readCount > 0 {
            segments.append(isVietnamese ? "\(readCount) đọc" : "\(readCount) read")
        }
        if editCount > 0 {
            segments.append(isVietnamese ? "\(editCount) sửa" : "\(editCount) edit")
        }
        if checkCount > 0 {
            segments.append(isVietnamese ? "\(checkCount) kiểm tra" : "\(checkCount) check")
        }
        let summaryText = segments.joined(separator: " · ") + (hasRunning ? "" : (hasFailed ? " !" : " ✓"))
        let accent: Color = hasRunning ? theme.accent : (hasFailed ? theme.warning : theme.positive)
        return (summaryText, accent, hasRunning, hasFailed)
    }

    private func toolStatusColor(_ raw: String, theme: StudioAIChatTheme) -> Color {
        switch raw {
        case OnDeviceAgentStepStatus.awaitingApproval.rawValue: return theme.warning
        case OnDeviceAgentStepStatus.running.rawValue: return theme.accent
        case OnDeviceAgentStepStatus.succeeded.rawValue: return theme.positive
        case OnDeviceAgentStepStatus.denied.rawValue: return theme.warning
        case OnDeviceAgentStepStatus.failed.rawValue: return theme.destructive
        default: return theme.textSecondary
        }
    }

    var body: some View {
        let theme = StudioAIChatTheme.resolve(for: palette)
        let info = summaryInfo(theme: theme)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    if info.hasRunning {
                        StudioThinkingRingView(size: 12, lineWidth: 1.5)
                    } else {
                        Image(systemName: info.hasFailed ? "exclamationmark.triangle.fill" : "wrench.and.screwdriver")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(info.accent)
                    }
                    Text(info.text)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(theme.textSecondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                        let toolKind = AgentToolKind(rawValue: step.toolName)
                        let statusColor = toolStatusColor(step.statusRaw, theme: theme)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: toolKind?.symbol ?? "wrench")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(statusColor)
                                Text("#\(idx + 1) \(step.toolName)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(theme.textPrimary)
                                Text(step.summary)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if let ms = step.durationMs {
                                    Text("\(ms)ms")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(theme.textSecondary)
                                }
                                Text(step.statusRaw)
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(statusColor.opacity(0.14))
                                    .foregroundColor(statusColor)
                                    .clipShape(Capsule())
                            }
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(8)
                        .background(theme.codeBody)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(theme.border, lineWidth: 0.5)
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(info.accent.opacity(0.24), lineWidth: 0.5)
        )
    }
}

// MARK: - Leaf View 1: Active Streaming Assistant Message (ONLY view observing live streamState)

struct ActiveStreamingAssistantView: View {
    let message: AIChatMessage
    @ObservedObject var streamState: AIAgentStreamState
    let palette: IDEColorPalette
    let isVietnamese: Bool

    private var isMatchingActiveStream: Bool {
        streamState.isStreaming && streamState.activeMessageID == message.id
    }

    private var liveText: String {
        if isMatchingActiveStream {
            return streamState.streamingText.count >= message.text.count
                ? streamState.streamingText
                : message.text
        }
        return message.text
    }

    private var liveReasoning: String {
        if isMatchingActiveStream && !streamState.streamingReasoning.isEmpty {
            return streamState.streamingReasoning
        }
        return message.thinkingText ?? ""
    }

    private var resolvedLiveStatus: String {
        if isMatchingActiveStream,
           let status = streamState.liveStatus?.trimmingCharacters(in: .whitespacesAndNewlines),
           !status.isEmpty {
            return status
        }
        if !liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return isVietnamese ? "Đang phân tích…" : "Analyzing…"
        }
        return isVietnamese ? "Đang kết nối…" : "Connecting…"
    }

    var body: some View {
        let theme = StudioAIChatTheme.resolve(for: palette)
        let brand = AIChatBrandingHelper.assistantBrand(for: message)
        let label = AIChatBrandingHelper.assistantLabel(for: message)
        let mode = message.modeRaw.flatMap(AgentChatMode.init(rawValue:))

        VStack(alignment: .leading, spacing: 10) {
            // Compact borderless assistant meta line
            HStack(spacing: 7) {
                AIProviderLogo(
                    brand: brand,
                    size: 15,
                    tint: theme.textPrimary
                )

                Text(label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)

                if let mode, mode == .plan || mode == .agent {
                    let modeAccent = AIChatBrandingHelper.modeAccentColor(mode, theme: theme)
                    Text(AIChatBrandingHelper.modeShortPillTitle(mode))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(modeAccent.opacity(theme.isDark ? 0.16 : 0.11))
                        .foregroundColor(modeAccent)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(modeAccent.opacity(0.28), lineWidth: 0.5))
                }

                StudioThinkingRingView(size: 12, lineWidth: 1.5)

                Spacer(minLength: 0)
            }

            if !liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AIChatThinkingDisclosureView(
                    thinkingText: liveReasoning,
                    durationSec: message.thinkingDurationSec,
                    isLiveThinking: liveText.isEmpty,
                    palette: palette,
                    isVietnamese: isVietnamese
                )
            }

            if !message.toolSteps.isEmpty {
                AIChatToolTimelineView(
                    steps: message.toolSteps,
                    palette: palette,
                    isVietnamese: isVietnamese
                )
            }

            if liveText.isEmpty {
                // Instant 0ms TTFT indicator so users NEVER see a frozen empty bubble
                HStack(spacing: 8) {
                    StudioThinkingRingView(size: 13, lineWidth: 1.7)
                    Text(resolvedLiveStatus)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(2)
                }
                .padding(.vertical, 2)
            } else {
                // Lightweight plain Text during active streaming for locked 60-120fps scrolling
                Text(liveText + " ▍")
                    .font(.system(size: 14.5))
                    .foregroundColor(theme.textPrimary)
                    .lineSpacing(4.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Leaf View 2: Throttled Stream Auto-Scroll Trigger (Max 1 scroll per 120ms)

struct StreamAutoScrollTriggerView: View {
    @ObservedObject var streamState: AIAgentStreamState
    let autoFollowBottom: Bool
    let scrollProxy: ScrollViewProxy

    @State private var lastScrollAt: TimeInterval = 0

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: streamState.tick) { _ in
                guard autoFollowBottom, streamState.isStreaming else { return }
                let now = Date().timeIntervalSinceReferenceDate
                guard now - lastScrollAt >= 0.12 else { return }
                lastScrollAt = now
                scrollProxy.scrollTo("agent-chat-bottom", anchor: .bottom)
            }
    }
}

// MARK: - Completed Message Row (User Bubble / Full-Width Editorial Assistant Prose / System Note)

struct AIChatMessageRow: View {
    let message: AIChatMessage
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let isBusy: Bool
    let isApplyingEdits: Bool
    let isReviewingAlternateModel: Bool
    let canRunSSHTest: Bool
    let onPreviewImage: (AIAttachmentImage) -> Void
    let onInsertCodeInEditor: ((String) -> Void)?
    let onEditAndResend: () -> Void
    let onRegenerate: () -> Void
    let onTimeTravel: () -> Void
    let onFork: () -> Void
    let onReviewHunks: ([AgentProposedEdit]) -> Void
    let onAcceptEdits: ([AgentProposedEdit]) -> Void
    let onRejectAllEdits: () -> Void
    let onRejectSingleEdit: (UUID) -> Void
    let onUndoEdit: (AgentProposedEdit) -> Void
    let onCrossModelReview: ([AgentProposedEdit]) -> Void
    let onExecutePlan: (AgentExecutionPlan) -> Void
    let onReviewSSHTest: (String) -> Void
    let onResumeCodexStream: () -> Void
    var onOpenCodeCanvas: ((_ language: String, _ code: String) -> Void)? = nil
    var onSmartApplyCode: ((_ language: String, _ code: String) -> Void)? = nil
    var onRunCodeSnippet: ((_ language: String, _ code: String) -> Void)? = nil
    var onRetryErrorMessage: (() -> Void)? = nil
    var onOpenModelSwitcherForError: (() -> Void)? = nil

    @State private var isSystemExpanded: Bool = false
    @State private var didCopyMessage: Bool = false

    private var theme: StudioAIChatTheme {
        StudioAIChatTheme.resolve(for: palette)
    }

    var body: some View {
        switch message.role {
        case .system:
            systemMessageView
        case .user:
            userMessageView
        case .assistant:
            assistantMessageView
        }
    }

    // MARK: System Note

    private var systemMessageView: some View {
        let isLong = message.text.count > 160

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(theme.textSecondary)
                .padding(.top, 2)

            Text(isLong && !isSystemExpanded ? String(message.text.prefix(140)) + "…" : message.text)
                .font(.system(size: 12))
                .foregroundColor(theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isLong {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isSystemExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isSystemExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    // MARK: User Message Bubble (Right-Aligned Editorial Bubble)

    private var userMessageView: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 48)

            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachedImages.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(message.attachedImages) { img in
                                if let uiImg = AIChatImageCache.image(for: img) {
                                    Button {
                                        onPreviewImage(img)
                                    } label: {
                                        Image(uiImage: uiImg)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 80, height: 80)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(theme.border, lineWidth: 0.5)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: CGFloat(message.attachedImages.count) * 88, alignment: .trailing)
                }

                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 14.5))
                        .foregroundColor(theme.textPrimary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme.userBubble)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(theme.border, lineWidth: 0.5)
                        )
                        .contextMenu {
                            userContextMenuButtons
                        }
                }

                // Refined 24-26pt micro-controls under user bubble
                HStack(spacing: 6) {
                    StudioMicroPillButton(
                        title: didCopyMessage ? (isVietnamese ? "Đã chép" : "Copied") : "",
                        icon: didCopyMessage ? "checkmark" : "doc.on.doc",
                        tone: didCopyMessage ? .positive : .neutral,
                        theme: theme,
                        height: 24,
                        horizontalPadding: didCopyMessage ? 8 : 7
                    ) {
                        copyMessageText()
                    }
                    .accessibilityLabel(isVietnamese ? "Sao chép" : "Copy")

                    StudioMicroPillButton(
                        title: isVietnamese ? "Sửa" : "Edit",
                        icon: "pencil",
                        tone: .neutral,
                        theme: theme,
                        height: 24,
                        horizontalPadding: 8,
                        isDisabled: isBusy
                    ) {
                        onEditAndResend()
                    }

                    Menu {
                        userContextMenuButtons
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(theme.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(theme.elevatedChip)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
                            .contentShape(Circle())
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxWidth: 540, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var userContextMenuButtons: some View {
        Button {
            copyMessageText()
        } label: {
            Label(isVietnamese ? "Sao chép" : "Copy", systemImage: "doc.on.doc")
        }

        Button {
            onEditAndResend()
        } label: {
            Label(isVietnamese ? "Sửa & gửi lại" : "Edit & Resend", systemImage: "pencil")
        }
        .disabled(isBusy)

        Divider()

        Button {
            onTimeTravel()
        } label: {
            Label(isVietnamese ? "Quay lại mốc này (Time-Travel)" : "Time-Travel to Here", systemImage: "clock.arrow.circlepath")
        }

        Button {
            onFork()
        } label: {
            Label(isVietnamese ? "Rẽ nhánh hội thoại (Fork)" : "Fork Thread Here", systemImage: "arrow.triangle.branch")
        }
    }

    // MARK: Assistant Full-Width Editorial Prose

    private var assistantMessageView: some View {
        let brand = AIChatBrandingHelper.assistantBrand(for: message)
        let label = AIChatBrandingHelper.assistantLabel(for: message)
        let mode = message.modeRaw.flatMap(AgentChatMode.init(rawValue:))
        let pendingEditsCount = message.proposedEdits.filter { $0.state == .pending }.count
        let blocks = AIMarkdownBlockCache.blocks(messageID: message.id, text: message.text)

        return VStack(alignment: .leading, spacing: 10) {
            // Compact top meta line: [Logo] <modelOrProvider> + Plan/Agent micro-badge
            HStack(spacing: 7) {
                AIProviderLogo(
                    brand: brand,
                    size: 15,
                    tint: theme.textPrimary
                )

                Text(label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let mode, mode == .plan || mode == .agent {
                    let modeAccent = AIChatBrandingHelper.modeAccentColor(mode, theme: theme)
                    Text(AIChatBrandingHelper.modeShortPillTitle(mode))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(modeAccent.opacity(theme.isDark ? 0.16 : 0.11))
                        .foregroundColor(modeAccent)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(modeAccent.opacity(0.28), lineWidth: 0.5))
                }

                Spacer(minLength: 0)
            }

            // Attached Images
            if !message.attachedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(message.attachedImages) { img in
                            if let uiImg = AIChatImageCache.image(for: img) {
                                Button {
                                    onPreviewImage(img)
                                } label: {
                                    Image(uiImage: uiImg)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 80, height: 80)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(theme.border, lineWidth: 0.5)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Collapsible Thinking / Reasoning
            if let thinking = message.thinkingText,
               !thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AIChatThinkingDisclosureView(
                    thinkingText: thinking,
                    durationSec: message.thinkingDurationSec,
                    isLiveThinking: false,
                    palette: palette,
                    isVietnamese: isVietnamese
                )
            }

            // Compact Grouped Tool Timeline
            if !message.toolSteps.isEmpty {
                AIChatToolTimelineView(
                    steps: message.toolSteps,
                    palette: palette,
                    isVietnamese: isVietnamese
                )
            }

            // Structured Markdown Blocks (14.5pt Editorial Prose)
            if !blocks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(blocks) { block in
                        markdownBlockView(block)
                    }
                }
            } else if !message.text.isEmpty {
                Text(message.text)
                    .font(.system(size: 14.5))
                    .foregroundColor(theme.textPrimary)
                    .lineSpacing(4.5)
                    .textSelection(.enabled)
            }

            // Clickable Web Search Citation Chips (26pt)
            if !message.webCitations.isEmpty {
                webCitationsStrip(citations: message.webCitations)
            }

            // 1-Tap Error Recovery Actions (Retry / Switch Model)
            if message.isErrorReply && !isBusy && (onRetryErrorMessage != nil || onOpenModelSwitcherForError != nil) {
                HStack(spacing: 7) {
                    if let onRetryErrorMessage {
                        StudioMicroPillButton(
                            title: isVietnamese ? "Thử lại" : "Retry",
                            icon: "arrow.clockwise",
                            tone: .accent,
                            theme: theme,
                            height: 26,
                            horizontalPadding: 10
                        ) {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            onRetryErrorMessage()
                        }
                    }

                    if let onOpenModelSwitcherForError {
                        StudioMicroPillButton(
                            title: isVietnamese ? "Đổi Model" : "Switch Model",
                            icon: "slider.horizontal.3",
                            tone: .neutral,
                            theme: theme,
                            height: 26,
                            horizontalPadding: 10
                        ) {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            onOpenModelSwitcherForError()
                        }
                    }

                    Spacer(minLength: 0)
                }
            }

            // Execution Plan Card
            if let plan = message.executionPlan {
                executionPlanCard(plan: plan)
            }

            // Multi-Edit Summary & Cross-Model Review Row (26pt Micro-Pills)
            if !message.proposedEdits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if pendingEditsCount > 1 {
                            StudioMicroPillButton(
                                title: isVietnamese
                                    ? "Duyệt tất cả (\(pendingEditsCount))"
                                    : "Accept All (\(pendingEditsCount))",
                                icon: "checkmark",
                                tone: .solidPositive,
                                theme: theme,
                                height: 26,
                                isDisabled: isApplyingEdits
                            ) {
                                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                let pending = message.proposedEdits.filter { $0.state == .pending }
                                onAcceptEdits(pending)
                            }

                            StudioMicroPillButton(
                                title: isVietnamese ? "Từ chối hết" : "Reject All",
                                icon: "xmark",
                                tone: .destructive,
                                theme: theme,
                                height: 26,
                                isDisabled: isApplyingEdits
                            ) {
                                onRejectAllEdits()
                            }
                        }

                        StudioMicroPillButton(
                            title: isVietnamese ? "Review model khác" : "Cross-Model",
                            icon: "checkmark.shield",
                            tone: .custom(theme.accentSecondary),
                            theme: theme,
                            height: 26,
                            isLoading: isReviewingAlternateModel,
                            isDisabled: isBusy
                        ) {
                            onCrossModelReview(message.proposedEdits)
                        }
                    }
                }
            }

            // Per-File Diff Cards
            ForEach(message.proposedEdits) { edit in
                diffCard(edit: edit)
            }

            // Proposed SSH Test Command
            if let command = message.proposedTestCommand {
                VStack(alignment: .leading, spacing: 7) {
                    Text(command)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(theme.textPrimary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.codeBody)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(theme.border, lineWidth: 0.5)
                        )

                    let hasPending = message.proposedEdits.contains(where: { $0.state == .pending })
                    StudioMicroPillButton(
                        title: isVietnamese ? "Duyệt SSH test" : "Review SSH test",
                        icon: "terminal",
                        tone: .accent,
                        theme: theme,
                        height: 26,
                        isDisabled: hasPending || !canRunSSHTest
                    ) {
                        onReviewSSHTest(command)
                    }

                    if hasPending {
                        Text(
                            isVietnamese
                                ? "Áp dụng hoặc bỏ qua diff trước khi chạy SSH test"
                                : "Resolve pending edits before running SSH test"
                        )
                        .font(.system(size: 11))
                        .foregroundColor(theme.textSecondary)
                    }
                }
                .padding(10)
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )
            }

            // Resume Interrupted Codex Stream
            if message.pendingCodexOperationID != nil && !message.isStreaming {
                StudioMicroPillButton(
                    title: isVietnamese ? "Tiếp tục nhận phản hồi Codex" : "Resume Codex Stream",
                    icon: "arrow.clockwise",
                    tone: .accent,
                    theme: theme,
                    height: 26,
                    isDisabled: isBusy
                ) {
                    onResumeCodexStream()
                }
            }

            // Crisp 26pt Bottom Micro-Action Bar (Copy, Speak, Regenerate, More ...)
            HStack(spacing: 6) {
                StudioMicroPillButton(
                    title: didCopyMessage ? (isVietnamese ? "Đã chép" : "Copied") : "Copy",
                    icon: didCopyMessage ? "checkmark" : "doc.on.doc",
                    tone: didCopyMessage ? .positive : .neutral,
                    theme: theme,
                    height: 26,
                    horizontalPadding: 8
                ) {
                    copyMessageText()
                }

                StudioMessageSpeakButton(
                    messageID: message.id,
                    text: message.text,
                    theme: theme,
                    isVietnamese: isVietnamese
                )

                StudioIconChipButton(
                    systemImage: "arrow.clockwise",
                    theme: theme,
                    size: 26,
                    iconSize: 11.5,
                    tint: theme.textSecondary,
                    fill: theme.elevatedChip,
                    isDisabled: isBusy,
                    accessibilityLabel: isVietnamese ? "Tạo lại phản hồi" : "Regenerate Response"
                ) {
                    onRegenerate()
                }

                Menu {
                    Button {
                        onTimeTravel()
                    } label: {
                        Label(
                            isVietnamese ? "Quay lại mốc này (Time-Travel)" : "Time-Travel to Here",
                            systemImage: "clock.arrow.circlepath"
                        )
                    }

                    Button {
                        onFork()
                    } label: {
                        Label(
                            isVietnamese ? "Rẽ nhánh hội thoại (Fork)" : "Fork Thread Here",
                            systemImage: "arrow.triangle.branch"
                        )
                    }

                    if !message.proposedEdits.isEmpty {
                        Divider()
                        Button {
                            onCrossModelReview(message.proposedEdits)
                        } label: {
                            Label(
                                isVietnamese ? "Review bằng model khác" : "Cross-Model Review",
                                systemImage: "checkmark.shield"
                            )
                        }
                        .disabled(isReviewingAlternateModel || isBusy)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(theme.elevatedChip)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .accessibilityLabel(isVietnamese ? "Tùy chọn khác" : "More Options")

                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button {
                copyMessageText()
            } label: {
                Label(isVietnamese ? "Sao chép nội dung" : "Copy Text", systemImage: "doc.on.doc")
            }
            Button {
                onRegenerate()
            } label: {
                Label(isVietnamese ? "Tạo lại" : "Regenerate", systemImage: "arrow.clockwise")
            }
            .disabled(isBusy)
            Button {
                onTimeTravel()
            } label: {
                Label(isVietnamese ? "Quay lại mốc này" : "Time-Travel to Here", systemImage: "clock.arrow.circlepath")
            }
            Button {
                onFork()
            } label: {
                Label(isVietnamese ? "Rẽ nhánh hội thoại" : "Fork Thread Here", systemImage: "arrow.triangle.branch")
            }
        }
    }

    // MARK: Markdown Block Renderer

    @ViewBuilder
    private func markdownBlockView(_ block: AIMarkdownBlock) -> some View {
        let keyPrefix = "\(message.id.uuidString):\(block.id)"

        switch block.kind {
        case .paragraph(let text):
            Text(AIInlineMarkdownCache.rendered(cacheKey: keyPrefix, text: text))
                .font(.system(size: 14.5))
                .foregroundColor(theme.textPrimary)
                .lineSpacing(4.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

        case .heading(let level, let text):
            let fontSize: CGFloat = {
                switch level {
                case 1: return 18
                case 2: return 16.5
                case 3: return 15
                default: return 14
                }
            }()
            Text(AIInlineMarkdownCache.rendered(cacheKey: keyPrefix, text: text))
                .font(.system(size: fontSize, weight: .bold))
                .foregroundColor(theme.textPrimary)
                .padding(.top, level <= 2 ? 4 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

        case .codeBlock(let language, let code):
            AIChatCodeBlockView(
                language: language,
                code: code,
                theme: theme,
                isVietnamese: isVietnamese,
                onInsertCodeInEditor: onInsertCodeInEditor,
                onOpenCodeCanvas: onOpenCodeCanvas,
                onSmartApplyCode: onSmartApplyCode,
                onRunCodeSnippet: onRunCodeSnippet
            )

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundColor(theme.textSecondary)
                        Text(AIInlineMarkdownCache.rendered(cacheKey: "\(keyPrefix)-\(idx)", text: item))
                            .font(.system(size: 14.5))
                            .foregroundColor(theme.textPrimary)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }

        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(theme.accent.opacity(0.75))
                    .frame(width: 2.5)

                Text(AIInlineMarkdownCache.rendered(cacheKey: keyPrefix, text: text))
                    .font(.system(size: 14))
                    .foregroundColor(theme.textSecondary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(theme.border, lineWidth: 0.5)
            )

        case .horizontalRule:
            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)
                .padding(.vertical, 3)
        }
    }

    // MARK: Execution Plan Card

    private func executionPlanCard(plan: AgentExecutionPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.warning)
                Text(plan.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                if plan.isApproved {
                    Label(isVietnamese ? "Đã duyệt" : "Approved", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(theme.positive)
                }
            }

            if !plan.targetFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(plan.targetFiles, id: \.self) { file in
                            Text(file)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(theme.accent.opacity(theme.isDark ? 0.14 : 0.10))
                                .foregroundColor(theme.accent)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.accent.opacity(0.28), lineWidth: 0.5))
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(plan.steps.enumerated()), id: \.element.id) { idx, step in
                    HStack(alignment: .top, spacing: 7) {
                        Text("\(idx + 1).")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.warning)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(step.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(theme.textPrimary)
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(theme.textSecondary)
                            }
                        }
                    }
                }
            }

            HStack {
                StudioMicroPillButton(
                    title: isVietnamese ? "Thực thi Plan" : "Execute Plan",
                    icon: "play.fill",
                    tone: .warning,
                    theme: theme,
                    height: 28,
                    horizontalPadding: 12,
                    isDisabled: isBusy
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onExecutePlan(plan)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.warning.opacity(0.32), lineWidth: 0.5)
        )
    }

    // MARK: Per-File Diff Card (Slim 26pt Micro-Pills)

    private func diffCard(edit: AgentProposedEdit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: edit.existedBeforeEdit ? "doc.text" : "doc.badge.plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(theme.accent)
                Text(edit.relativePath)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("+\(edit.addedCount) -\(edit.removedCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                Spacer(minLength: 4)

                switch edit.state {
                case .applied:
                    HStack(spacing: 6) {
                        Label(isVietnamese ? "Đã áp dụng" : "Applied", systemImage: "checkmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(theme.positive)
                        if edit.checkpointID != nil || edit.previousContent != nil || !edit.existedBeforeEdit {
                            StudioMicroPillButton(
                                title: isVietnamese ? "Hoàn tác" : "Undo",
                                icon: "arrow.uturn.backward",
                                tone: .warning,
                                theme: theme,
                                height: 24,
                                horizontalPadding: 8,
                                isDisabled: isApplyingEdits
                            ) {
                                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                onUndoEdit(edit)
                            }
                        }
                    }
                case .rejected:
                    Label(isVietnamese ? "Đã bỏ qua" : "Rejected", systemImage: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(theme.textSecondary)
                case .pending:
                    EmptyView()
                }
            }

            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(edit.diffPreviewLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(
                                line.hasPrefix("+") ? theme.positive :
                                (line.hasPrefix("-") ? theme.destructive : theme.textSecondary)
                            )
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 156)
            .background(theme.codeBody)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.border, lineWidth: 0.5)
            )

            if edit.state == .pending {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        StudioMicroPillButton(
                            title: "Diff",
                            icon: "text.magnifyingglass",
                            tone: .accent,
                            theme: theme,
                            height: 26
                        ) {
                            onReviewHunks([edit])
                        }

                        StudioMicroPillButton(
                            title: isVietnamese ? "Áp dụng" : "Accept",
                            icon: "checkmark",
                            tone: .solidPositive,
                            theme: theme,
                            height: 26
                        ) {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            onAcceptEdits([edit])
                        }

                        StudioMicroPillButton(
                            title: isVietnamese ? "Bỏ qua" : "Reject",
                            icon: "xmark",
                            tone: .destructive,
                            theme: theme,
                            height: 26
                        ) {
                            onRejectSingleEdit(edit.id)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
        .disabled(isApplyingEdits)
    }

    // MARK: Web Search Citation Chips

    private func webCitationsStrip(citations: [AIWebSearchResult]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(citations) { citation in
                    Button {
                        openCitationURL(citation.url)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(theme.accent)

                            if !citation.domain.isEmpty {
                                Text(citation.domain)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(theme.textPrimary)
                                    .lineLimit(1)
                            }

                            let displayTitle = shortCitationTitle(citation.title)
                            if !displayTitle.isEmpty {
                                Text(displayTitle)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(theme.elevatedChip)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(theme.border, lineWidth: 0.5)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(citation.domain) \(citation.title)")
                }
            }
        }
    }

    private func shortCitationTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 28 else { return trimmed }
        return String(trimmed.prefix(27)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    @MainActor
    private func openCitationURL(_ rawURL: String) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentToolkitV3Core.isAllowedAgentHTTPURL(trimmed, allowedLiveServerPort: nil),
              let url = URL(string: trimmed) else {
            return
        }
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    private func copyMessageText() {
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        UIPasteboard.general.string = message.text
        didCopyMessage = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            didCopyMessage = false
        }
    }
}
