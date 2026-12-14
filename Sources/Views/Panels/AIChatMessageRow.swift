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
        if cleanedLower.isEmpty || cleanedLower == "3012" || cleanedLower == "ai" || cleanedLower == "agent" {
            return "AI"
        }
        return text
    }

    static func providerDisplayName(for profile: AIProviderProfile?) -> String {
        guard let profile else { return "AI" }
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
            return "AI"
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

    static func modeAccentColor(_ mode: AgentChatMode, palette: IDEColorPalette) -> Color {
        switch mode {
        case .ask: return palette.isDark ? Color.cyan : Color.blue
        case .plan: return Color.orange
        case .agent: return Color(hex: palette.accent)
        }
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
        palette.isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.10)
    }

    static func elevatedSurfaceColor(_ palette: IDEColorPalette) -> Color {
        palette.isDark ? Color.white.opacity(0.065) : Color.black.opacity(0.045)
    }

    static func userBubbleFill(_ palette: IDEColorPalette) -> Color {
        palette.isDark
            ? Color(hex: palette.currentLineBackground)
            : Color(hex: palette.accent).opacity(0.11)
    }

    static func userBubbleBorder(_ palette: IDEColorPalette) -> Color {
        palette.isDark
            ? Color.white.opacity(0.10)
            : Color(hex: palette.accent).opacity(0.22)
    }

    static func primaryInkColor(_ palette: IDEColorPalette) -> Color {
        palette.isDark ? Color.white : Color.black
    }

    static func primaryInvertedInkColor(_ palette: IDEColorPalette) -> Color {
        palette.isDark ? Color.black : Color.white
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
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.18))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(16)
            .accessibilityLabel(isVietnamese ? "Đóng xem ảnh" : "Close Image Preview")
        }
    }
}

// MARK: - Styled Code Block View (Copy + Insert into Editor)

private struct AIChatCodeBlockView: View {
    let language: String
    let code: String
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let onInsertCodeInEditor: ((String) -> Void)?

    @State private var didCopy: Bool = false
    @State private var didInsert: Bool = false

    private var headerBg: Color {
        palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
    }

    private var bodyBg: Color {
        palette.isDark ? Color(hex: palette.sidebarBackground) : Color.black.opacity(0.03)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                    .clipShape(Capsule())

                Spacer(minLength: 4)

                if let onInsertCodeInEditor {
                    Button {
                        onInsertCodeInEditor(code)
                        didInsert = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_400_000_000)
                            didInsert = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: didInsert ? "checkmark" : "text.insert")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(
                                didInsert
                                    ? (isVietnamese ? "Đã chèn" : "Inserted")
                                    : (isVietnamese ? "Chèn vào Code" : "Insert")
                            )
                            .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(didInsert ? .green : Color(hex: palette.accent))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (didInsert ? Color.green : Color(hex: palette.accent)).opacity(0.14)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    UIPasteboard.general.string = code
                    didCopy = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        didCopy = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(
                            didCopy
                                ? (isVietnamese ? "Đã chép" : "Copied")
                                : (isVietnamese ? "Sao chép" : "Copy")
                        )
                        .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(didCopy ? .green : Color(hex: palette.gutterForeground))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(headerBg)

            Divider().overlay(AIChatBrandingHelper.subtleHairlineColor(palette))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(minWidth: 160, alignment: .leading)
            }
            .background(bodyBg)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.9)
        )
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
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    if isLiveThinking {
                        ProgressView()
                            .scaleEffect(0.65)
                    } else {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.purple)
                    }
                    Text(
                        isLiveThinking
                            ? (isVietnamese ? "Đang suy luận..." : "Thinking...")
                            : (isVietnamese ? "Quá trình suy luận" : "Thought process")
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))

                    if !durationBadge.isEmpty {
                        Text(durationBadge)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView {
                    Text(thinkingText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 180)
                .padding(.horizontal, 11)
                .padding(.bottom, 10)
            }
        }
        .background(Color.purple.opacity(palette.isDark ? 0.10 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.purple.opacity(0.24), lineWidth: 0.8)
        )
    }
}

// MARK: - Shared Compact Grouped Tool Timeline

struct AIChatToolTimelineView: View {
    let steps: [AgentInlineToolStep]
    let palette: IDEColorPalette
    let isVietnamese: Bool

    @State private var isExpanded: Bool = false

    private var summaryInfo: (text: String, accent: Color, hasRunning: Bool, hasFailed: Bool) {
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
        let summaryText = segments.joined(separator: " • ") + (hasRunning ? "" : (hasFailed ? " !" : " ✓"))
        let accent: Color = hasRunning ? (palette.isDark ? .cyan : .blue) : (hasFailed ? .orange : .green)
        return (summaryText, accent, hasRunning, hasFailed)
    }

    private func toolStatusColor(_ raw: String) -> Color {
        switch raw {
        case OnDeviceAgentStepStatus.awaitingApproval.rawValue: return .orange
        case OnDeviceAgentStepStatus.running.rawValue: return palette.isDark ? .cyan : .blue
        case OnDeviceAgentStepStatus.succeeded.rawValue: return .green
        case OnDeviceAgentStepStatus.denied.rawValue: return palette.isDark ? .yellow : .orange
        case OnDeviceAgentStepStatus.failed.rawValue: return .red
        default: return .secondary
        }
    }

    var body: some View {
        let info = summaryInfo

        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    if info.hasRunning {
                        ProgressView()
                            .scaleEffect(0.65)
                    } else {
                        Image(systemName: info.hasFailed ? "exclamationmark.triangle.fill" : "wrench.and.screwdriver.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(info.accent)
                    }
                    Text(info.text)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                        let toolKind = AgentToolKind(rawValue: step.toolName)
                        let statusColor = toolStatusColor(step.statusRaw)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: toolKind?.symbol ?? "wrench")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(statusColor)
                                Text("#\(idx + 1) \(step.toolName)")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(step.summary)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if let ms = step.durationMs {
                                    Text("\(ms)ms")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Text(step.statusRaw)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(statusColor.opacity(0.16))
                                    .foregroundColor(statusColor)
                                    .clipShape(Capsule())
                            }
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(8)
                        .background(Color(hex: palette.sidebarBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 9)
            }
        }
        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(info.accent.opacity(0.28), lineWidth: 0.8)
        )
    }
}

// MARK: - Leaf View 1: Active Streaming Assistant Message (ONLY view observing live stream text)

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

    var body: some View {
        let brand = AIChatBrandingHelper.assistantBrand(for: message)
        let label = AIChatBrandingHelper.assistantLabel(for: message)
        let mode = message.modeRaw.flatMap(AgentChatMode.init(rawValue:))

        VStack(alignment: .leading, spacing: 10) {
            // Compact borderless assistant meta line
            HStack(spacing: 7) {
                AIProviderLogo(
                    brand: brand,
                    size: 16,
                    tint: Color(hex: palette.foreground)
                )

                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)

                if let mode, mode == .plan || mode == .agent {
                    Text(AIChatBrandingHelper.modeShortPillTitle(mode))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AIChatBrandingHelper.modeAccentColor(mode, palette: palette).opacity(0.16))
                        .foregroundColor(AIChatBrandingHelper.modeAccentColor(mode, palette: palette))
                        .clipShape(Capsule())
                }

                ProgressView()
                    .scaleEffect(0.62)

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
                if liveReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.toolSteps.isEmpty {
                    Text(isVietnamese ? "Đang kết nối..." : "Connecting...")
                        .font(.system(size: 14))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
            } else {
                // Lightweight plain Text during active streaming for locked 60-120fps scrolling
                Text(liveText + " ▍")
                    .font(.system(size: 15))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineSpacing(4)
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

// MARK: - Completed Message Row (User Bubble / Full-Width Borderless Assistant Prose / System Note)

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

    @State private var isSystemExpanded: Bool = false
    @State private var didCopyMessage: Bool = false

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
                .foregroundColor(Color(hex: palette.gutterForeground))
                .padding(.top, 2)

            Text(isLong && !isSystemExpanded ? String(message.text.prefix(140)) + "…" : message.text)
                .font(.system(size: 12))
                .foregroundColor(Color(hex: palette.gutterForeground))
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
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: User Message Bubble (Right-Aligned ~82% Max Width)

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
                                            .frame(width: 82, height: 82)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: CGFloat(message.attachedImages.count) * 90, alignment: .trailing)
                }

                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AIChatBrandingHelper.userBubbleFill(palette))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(AIChatBrandingHelper.userBubbleBorder(palette), lineWidth: 0.8)
                        )
                        .contextMenu {
                            userContextMenuButtons
                        }
                }

                // Subtle inline action strip under user bubble
                HStack(spacing: 12) {
                    Button {
                        copyMessageText()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: didCopyMessage ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                            if didCopyMessage {
                                Text(isVietnamese ? "Đã chép" : "Copied")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                        }
                        .foregroundColor(didCopyMessage ? .green : Color(hex: palette.gutterForeground))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isVietnamese ? "Sao chép" : "Copy")

                    Button {
                        onEditAndResend()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pencil")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(isVietnamese ? "Sửa" : "Edit")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)

                    Menu {
                        userContextMenuButtons
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .frame(width: 24, height: 20)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.trailing, 4)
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

    // MARK: Assistant Full-Width Borderless Prose

    private var assistantMessageView: some View {
        let brand = AIChatBrandingHelper.assistantBrand(for: message)
        let label = AIChatBrandingHelper.assistantLabel(for: message)
        let mode = message.modeRaw.flatMap(AgentChatMode.init(rawValue:))
        let pendingEditsCount = message.proposedEdits.filter { $0.state == .pending }.count
        let blocks = AIMarkdownBlockCache.blocks(messageID: message.id, text: message.text)

        return VStack(alignment: .leading, spacing: 10) {
            // Compact top meta line: [Logo] <modelOrProvider> + Plan/Agent badge only
            HStack(spacing: 7) {
                AIProviderLogo(
                    brand: brand,
                    size: 16,
                    tint: Color(hex: palette.foreground)
                )

                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let mode, mode == .plan || mode == .agent {
                    Text(AIChatBrandingHelper.modeShortPillTitle(mode))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AIChatBrandingHelper.modeAccentColor(mode, palette: palette).opacity(0.16))
                        .foregroundColor(AIChatBrandingHelper.modeAccentColor(mode, palette: palette))
                        .clipShape(Capsule())
                }

                Spacer(minLength: 0)
            }

            // Attached Images (if any on assistant)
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
                                        .frame(width: 82, height: 82)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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

            // Structured Markdown Blocks
            if !blocks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(blocks) { block in
                        markdownBlockView(block)
                    }
                }
            } else if !message.text.isEmpty {
                Text(message.text)
                    .font(.system(size: 15))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }

            // Execution Plan Card
            if let plan = message.executionPlan {
                executionPlanCard(plan: plan)
            }

            // Multi-Edit Summary & Cross-Model Review Row
            if !message.proposedEdits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if pendingEditsCount > 1 {
                            Button {
                                let pending = message.proposedEdits.filter { $0.state == .pending }
                                onAcceptEdits(pending)
                            } label: {
                                Label(
                                    isVietnamese ? "Duyệt tất cả (\(pendingEditsCount))" : "Accept All (\(pendingEditsCount))",
                                    systemImage: "checkmark.circle.fill"
                                )
                                .font(.system(size: 11.5, weight: .bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.green)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isApplyingEdits)

                            Button {
                                onRejectAllEdits()
                            } label: {
                                Label(
                                    isVietnamese ? "Từ chối hết" : "Reject All",
                                    systemImage: "xmark.circle"
                                )
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.red.opacity(0.16))
                                .foregroundColor(.red)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            onCrossModelReview(message.proposedEdits)
                        } label: {
                            HStack(spacing: 5) {
                                if isReviewingAlternateModel {
                                    ProgressView()
                                        .scaleEffect(0.6)
                                } else {
                                    Image(systemName: "checkmark.shield")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                Text(isVietnamese ? "Review model khác" : "Cross-Model Review")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.purple.opacity(0.16))
                            .foregroundColor(.purple)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isReviewingAlternateModel || isBusy)
                    }
                }
            }

            // Per-File Diff Cards
            ForEach(message.proposedEdits) { edit in
                diffCard(edit: edit)
            }

            // Proposed SSH Test Command
            if let command = message.proposedTestCommand {
                VStack(alignment: .leading, spacing: 6) {
                    Text(command)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(hex: palette.sidebarBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    let hasPending = message.proposedEdits.contains(where: { $0.state == .pending })
                    Button {
                        onReviewSSHTest(command)
                    } label: {
                        Label(
                            isVietnamese ? "Duyệt SSH test" : "Review SSH test",
                            systemImage: "terminal"
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(hex: palette.accent).opacity(0.18))
                        .foregroundColor(Color(hex: palette.accent))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(hasPending || !canRunSSHTest)

                    if hasPending {
                        Text(
                            isVietnamese
                                ? "Áp dụng hoặc bỏ qua diff trước khi chạy SSH test"
                                : "Resolve pending edits before running SSH test"
                        )
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
                .padding(10)
                .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                )
            }

            // Resume Interrupted Codex Stream
            if message.pendingCodexOperationID != nil && !message.isStreaming {
                Button {
                    onResumeCodexStream()
                } label: {
                    Label(
                        isVietnamese ? "Tiếp tục nhận phản hồi Codex" : "Resume Codex Stream",
                        systemImage: "arrow.clockwise.circle.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(hex: palette.accent).opacity(0.18))
                    .foregroundColor(Color(hex: palette.accent))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }

            // Subtle Bottom Action Bar (Copy, Regenerate, More ...)
            HStack(spacing: 14) {
                Button {
                    copyMessageText()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: didCopyMessage ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .medium))
                        if didCopyMessage {
                            Text(isVietnamese ? "Đã chép" : "Copied")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .foregroundColor(didCopyMessage ? .green : Color(hex: palette.gutterForeground))
                    .frame(height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isVietnamese ? "Sao chép" : "Copy")

                Button {
                    onRegenerate()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(isVietnamese ? "Tạo lại phản hồi" : "Regenerate Response")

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
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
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
                .font(.system(size: 15))
                .foregroundColor(Color(hex: palette.foreground))
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

        case .heading(let level, let text):
            let fontSize: CGFloat = {
                switch level {
                case 1: return 19
                case 2: return 17
                case 3: return 15.5
                default: return 14.5
                }
            }()
            Text(AIInlineMarkdownCache.rendered(cacheKey: keyPrefix, text: text))
                .font(.system(size: fontSize, weight: .bold))
                .foregroundColor(Color(hex: palette.foreground))
                .padding(.top, level <= 2 ? 4 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

        case .codeBlock(let language, let code):
            AIChatCodeBlockView(
                language: language,
                code: code,
                palette: palette,
                isVietnamese: isVietnamese,
                onInsertCodeInEditor: onInsertCodeInEditor
            )

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                        Text(AIInlineMarkdownCache.rendered(cacheKey: "\(keyPrefix)-\(idx)", text: item))
                            .font(.system(size: 15))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }

        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color(hex: palette.accent).opacity(0.75))
                    .frame(width: 3)

                Text(AIInlineMarkdownCache.rendered(cacheKey: keyPrefix, text: text))
                    .font(.system(size: 14.5))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .lineSpacing(3.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .horizontalRule:
            Divider()
                .overlay(AIChatBrandingHelper.subtleHairlineColor(palette))
                .padding(.vertical, 2)
        }
    }

    // MARK: Execution Plan Card

    private func executionPlanCard(plan: AgentExecutionPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "list.bullet.rectangle.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.orange)
                Text(plan.title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Color(hex: palette.foreground))
                Spacer()
                if plan.isApproved {
                    Label(isVietnamese ? "Đã duyệt" : "Approved", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.green)
                }
            }

            if !plan.targetFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(plan.targetFiles, id: \.self) { file in
                            Text(file)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color(hex: palette.accent).opacity(0.16))
                                .foregroundColor(Color(hex: palette.accent))
                                .clipShape(Capsule())
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(plan.steps.enumerated()), id: \.element.id) { idx, step in
                    HStack(alignment: .top, spacing: 7) {
                        Text("\(idx + 1).")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(Color(hex: palette.foreground))
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                        }
                    }
                }
            }

            Button {
                onExecutePlan(plan)
            } label: {
                Label(
                    isVietnamese ? "Thực thi Plan (Agent)" : "Execute Plan (Agent)",
                    systemImage: "play.fill"
                )
                .font(.system(size: 12.5, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(isBusy ? Color.secondary.opacity(0.22) : Color.orange)
                .foregroundColor(isBusy ? .secondary : .white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
        }
        .padding(12)
        .background(Color.orange.opacity(palette.isDark ? 0.10 : 0.07))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.36), lineWidth: 1)
        )
    }

    // MARK: Per-File Diff Card

    private func diffCard(edit: AgentProposedEdit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: edit.existedBeforeEdit ? "doc.text.fill" : "doc.badge.plus")
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: palette.accent))
                Text(edit.relativePath)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("+\(edit.addedCount) -\(edit.removedCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Spacer(minLength: 4)

                switch edit.state {
                case .applied:
                    HStack(spacing: 6) {
                        Label(isVietnamese ? "Đã áp dụng" : "Applied", systemImage: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.green)
                        if edit.checkpointID != nil || edit.previousContent != nil || !edit.existedBeforeEdit {
                            Button {
                                onUndoEdit(edit)
                            } label: {
                                Text(isVietnamese ? "Hoàn tác" : "Undo")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.20))
                                    .foregroundColor(.orange)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isApplyingEdits)
                        }
                    }
                case .rejected:
                    Label(isVietnamese ? "Đã bỏ qua" : "Rejected", systemImage: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.secondary)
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
                                line.hasPrefix("+") ? Color.green :
                                (line.hasPrefix("-") ? Color.red : Color(hex: palette.gutterForeground))
                            )
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 160)
            .background(Color(hex: palette.sidebarBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            if edit.state == .pending {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            onReviewHunks([edit])
                        } label: {
                            Label(
                                isVietnamese ? "Duyệt Hunk" : "Review Hunks",
                                systemImage: "text.magnifyingglass"
                            )
                            .font(.system(size: 11.5, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.accent).opacity(0.18))
                            .foregroundColor(Color(hex: palette.accent))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            onAcceptEdits([edit])
                        } label: {
                            Label(
                                isVietnamese ? "Áp dụng" : "Accept",
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.system(size: 11.5, weight: .bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            onRejectSingleEdit(edit.id)
                        } label: {
                            Label(
                                isVietnamese ? "Bỏ qua" : "Reject",
                                systemImage: "xmark"
                            )
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.16))
                            .foregroundColor(.red)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(11)
        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
        )
        .disabled(isApplyingEdits)
    }

    private func copyMessageText() {
        UIPasteboard.general.string = message.text
        didCopyMessage = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            didCopyMessage = false
        }
    }
}
