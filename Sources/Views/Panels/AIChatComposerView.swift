import Foundation
import SwiftUI
import UIKit

/// Self-contained Studio AI floating composer pill owning all typing, voice dictation,
/// image attachment, and `/` / `@` autocomplete state so keystrokes never trigger timeline redraws.
struct AIChatComposerView: View {
    private static let maxPendingImages = 4

    let activeChatMode: AgentChatMode
    let reasoningEffort: AIReasoningEffort
    let permissionLevel: AgentPermissionLevel
    let maxSteps: Int
    let autoVerifyAfterEdit: Bool
    let hasSessionToolGrants: Bool
    let isBusy: Bool
    let isSubmittingPrompt: Bool
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let workspaceRootPath: String
    let skills: [AgentSkill]
    let relativeFilePaths: [String]
    let activeTabTitle: String?
    let activeTabRelativePath: String?
    let hasSelectionSnippet: Bool
    @Binding var editDraftText: String?

    let onCaptureLivePreview: (() async -> Data?)?
    let onChangeMode: (AgentChatMode) -> Void
    let onChangeReasoningEffort: (AIReasoningEffort) -> Void
    let onChangePermission: (AgentPermissionLevel) -> Void
    let onChangeMaxSteps: (Int) -> Void
    let onToggleAutoVerify: () -> Void
    let onRevokeSessionGrants: () -> Void
    let onOpenSkillCreator: () -> Void
    let onCompact: () -> Void
    let onPreviewImage: (AIAttachmentImage) -> Void
    let onSubmitPrompt: (String, [AIAttachmentImage]) -> Void
    let onEnqueuePrompt: (String) -> Void
    let onStopGeneration: () -> Void

    @State private var promptInput: String = ""
    @State private var voiceBasePrompt: String = ""
    @StateObject private var voiceDictation = VoiceDictationService()
    @State private var pendingImages: [AIAttachmentImage] = []
    @State private var inFlightImageAttachments: Int = 0
    @State private var isCapturingLivePreview: Bool = false
    @State private var attachmentNotice: String? = nil

    private var theme: StudioAIChatTheme {
        StudioAIChatTheme.resolve(for: palette)
    }

    private enum TriggerMatch {
        case slash(query: String)
        case mention(query: String)
    }

    private var activeTrigger: TriggerMatch? {
        let text = promptInput
        guard !text.isEmpty else { return nil }
        let start = text.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map { text.index(after: $0) } ?? text.startIndex
        let token = String(text[start..<text.endIndex])
        if token.hasPrefix("/") {
            return .slash(query: String(token.dropFirst()).lowercased())
        }
        if token.hasPrefix("@") {
            return .mention(query: String(token.dropFirst()).lowercased())
        }
        return nil
    }

    private var canSend: Bool {
        !promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty
    }

    private var canQueueText: Bool {
        !promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var placeholderText: String {
        if isBusy {
            return isVietnamese ? "Gõ tiếp để xếp hàng đợi…" : "Type next message to queue…"
        }
        switch activeChatMode {
        case .ask:
            return isVietnamese ? "Nhắn tin, /skill hoặc @file…" : "Message, /skill, or @file…"
        case .plan:
            return isVietnamese ? "Mô tả tính năng cần lập kế hoạch…" : "Describe feature to architect & plan…"
        case .agent:
            return isVietnamese ? "Giao việc lập trình (/fix, @file, ảnh)…" : "Describe a coding task (/fix, @file, image)…"
        }
    }

    private var pillBorderColor: Color {
        if voiceDictation.isRecording {
            return theme.destructive.opacity(0.70)
        }
        if isBusy {
            return theme.accent.opacity(theme.isDark ? 0.58 : 0.48)
        }
        return theme.border
    }

    private var pillBorderWidth: CGFloat {
        (voiceDictation.isRecording || isBusy) ? 0.8 : 0.5
    }

    var body: some View {
        VStack(spacing: 6) {
            if let trigger = activeTrigger {
                triggerAutocompleteBar(trigger: trigger)
            }

            if let notice = attachmentNotice ?? voiceDictation.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(theme.warning)
                    Text(notice)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)
                    if attachmentNotice != nil {
                        Button {
                            attachmentNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(theme.warning)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(theme.warning.opacity(theme.isDark ? 0.12 : 0.09))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.warning.opacity(0.28), lineWidth: 0.5)
                )
                .padding(.horizontal, 12)
            }

            // Studio AI Floating Pill Composer (cornerRadius: 22, 0.5pt hairline + busy glow)
            VStack(alignment: .leading, spacing: 8) {
                if !pendingImages.isEmpty || inFlightImageAttachments > 0 || isCapturingLivePreview {
                    pendingImagesStrip
                }

                // Auto-growing multi-line text input (1-5 lines on iOS 16+, clean TextField on iOS 15)
                Group {
                    if #available(iOS 16.0, *) {
                        TextField(placeholderText, text: $promptInput, axis: .vertical)
                            .lineLimit(1...5)
                    } else {
                        TextField(placeholderText, text: $promptInput)
                    }
                }
                .font(.system(size: 14.5))
                .foregroundColor(theme.textPrimary)
                .submitLabel(.send)
                .onSubmit {
                    handlePrimaryAction()
                }
                .padding(.horizontal, 5)
                .padding(.top, 2)

                // Compact 28pt Bottom Toolbar
                HStack(spacing: 6) {
                    attachmentPlusMenu

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            modeSelectorMenu
                            reasoningEffortMenu
                            if activeChatMode == .agent {
                                permissionBadgeMenu
                            }
                        }
                    }
                    .frame(height: 28)

                    voiceDictationButton

                    if isBusy {
                        if canQueueText {
                            StudioMicroPillButton(
                                title: isVietnamese ? "Xếp" : "Queue",
                                icon: "text.badge.plus",
                                tone: .warning,
                                theme: theme,
                                height: 26,
                                horizontalPadding: 8
                            ) {
                                enqueueCurrentPrompt()
                            }
                            .accessibilityLabel(isVietnamese ? "Xếp vào hàng đợi" : "Enqueue Prompt")
                        }

                        Button {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            voiceDictation.stop()
                            onStopGeneration()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 30, height: 30)
                                .background(theme.destructive)
                                .clipShape(Circle())
                                .overlay(
                                    Circle()
                                        .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Dừng tạo phản hồi" : "Stop Generation")
                    } else {
                        let sendEnabled = canSend && !isSubmittingPrompt
                        Button {
                            handlePrimaryAction()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(sendEnabled ? .white : theme.textSecondary.opacity(0.65))
                                .frame(width: 30, height: 30)
                                .background(sendEnabled ? theme.accent : theme.elevatedChip)
                                .clipShape(Circle())
                                .overlay(
                                    Circle()
                                        .stroke(
                                            sendEnabled ? theme.accent.opacity(0.45) : theme.border,
                                            lineWidth: 0.5
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!sendEnabled)
                        .accessibilityLabel(isVietnamese ? "Gửi tin nhắn" : "Send Message")
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.top, 9)
            .padding(.bottom, 8)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(pillBorderColor, lineWidth: pillBorderWidth)
            )
            .shadow(
                color: isBusy
                    ? theme.accent.opacity(theme.isDark ? 0.24 : 0.14)
                    : theme.shadow,
                radius: isBusy ? 10 : 8,
                x: 0,
                y: isBusy ? 0 : 2
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .onChange(of: editDraftText) { newDraft in
            guard let draft = newDraft else { return }
            promptInput = draft
            editDraftText = nil
        }
        .onChange(of: workspaceRootPath) { _ in
            voiceDictation.stop()
            attachmentNotice = nil
        }
        .onDisappear {
            voiceDictation.stop()
        }
    }

    // MARK: - Pending Images Strip

    private var pendingImagesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingImages) { img in
                    ZStack(alignment: .topTrailing) {
                        if let uiImg = AIChatImageCache.image(for: img) {
                            Button {
                                onPreviewImage(img)
                            } label: {
                                Image(uiImage: uiImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 52, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(theme.border, lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            pendingImages.removeAll { $0.id == img.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(.white)
                                .background(Color.black.opacity(0.75).clipShape(Circle()))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 4, y: -4)
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 4)
                }

                if inFlightImageAttachments > 0 || isCapturingLivePreview {
                    HStack(spacing: 6) {
                        StudioThinkingRingView(size: 13, lineWidth: 1.6)
                        Text(isCapturingLivePreview
                             ? (isVietnamese ? "Đang chụp…" : "Capturing…")
                             : (isVietnamese ? "Đang xử lý…" : "Processing…"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 52)
                    .background(theme.elevatedChip)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(theme.border, lineWidth: 0.5)
                    )
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Leading '+' Attachment & Context Menu (28x28pt)

    private var attachmentPlusMenu: some View {
        Menu {
            Section(isVietnamese ? "Hình ảnh & Giao diện" : "Images & Visuals") {
                Button {
                    let remaining = max(1, Self.maxPendingImages - (pendingImages.count + inFlightImageAttachments))
                    NativeDocumentPickerPresenter.shared.presentPhotoLibraryPicker(maxCount: remaining) { images in
                        for image in images {
                            attachUIImage(image)
                        }
                    }
                } label: {
                    Label(isVietnamese ? "Thư viện ảnh" : "Photo Library", systemImage: "photo.on.rectangle")
                }

                Button {
                    NativeDocumentPickerPresenter.shared.presentCameraPicker { image in
                        attachUIImage(image)
                    }
                } label: {
                    Label(isVietnamese ? "Chụp ảnh" : "Take Photo", systemImage: "camera")
                }

                Button {
                    if let clipImg = UIPasteboard.general.image {
                        attachUIImage(clipImg)
                    } else {
                        attachmentNotice = isVietnamese
                            ? "Clipboard hiện chưa có hình ảnh."
                            : "No image found in clipboard."
                    }
                } label: {
                    Label(isVietnamese ? "Dán ảnh Clipboard" : "Paste Image from Clipboard", systemImage: "doc.on.clipboard")
                }

                if onCaptureLivePreview != nil {
                    Button {
                        captureLivePreviewImage()
                    } label: {
                        Label(
                            isVietnamese ? "Chụp Live Web Preview" : "Capture Live Web Preview",
                            systemImage: "macwindow"
                        )
                    }
                }
            }

            Section(isVietnamese ? "Ngữ cảnh mã nguồn" : "Code Context") {
                if let activePath = activeTabRelativePath,
                   let activeTitle = activeTabTitle,
                   !AgentContextSecretGuard.isSensitivePath(activePath) {
                    Button {
                        insertAtEnd("@\(activePath) ")
                    } label: {
                        Label(
                            isVietnamese ? "File đang mở (\(activeTitle))" : "Active File (\(activeTitle))",
                            systemImage: "doc.text"
                        )
                    }
                }

                Button {
                    insertAtEnd("@")
                } label: {
                    Label(isVietnamese ? "Gắn file (@file)" : "Attach File (@file)", systemImage: "at")
                }

                if hasSelectionSnippet {
                    Button {
                        insertAtEnd("@selection ")
                    } label: {
                        Label(isVietnamese ? "Đoạn đang chọn (@selection)" : "Selected Code (@selection)", systemImage: "selection.pin.in.out")
                    }
                }

                Button {
                    insertAtEnd("@problems ")
                } label: {
                    Label(isVietnamese ? "Lỗi chẩn đoán (@problems)" : "Diagnostics (@problems)", systemImage: "exclamationmark.triangle")
                }

                Button {
                    insertAtEnd("@terminal ")
                } label: {
                    Label(isVietnamese ? "Log Terminal (@terminal)" : "Terminal Output (@terminal)", systemImage: "terminal")
                }

                Button {
                    insertAtEnd("@git ")
                } label: {
                    Label(isVietnamese ? "Thay đổi Git (@git)" : "Git Diff (@git)", systemImage: "arrow.triangle.branch")
                }

                Button {
                    insertAtEnd("/")
                } label: {
                    Label(isVietnamese ? "Lệnh & Skills (/)" : "Commands & Skills (/)", systemImage: "slash.circle")
                }
            }

            Divider()

            Button {
                onCompact()
            } label: {
                Label(
                    isVietnamese ? "Nén ngữ cảnh (/compact)" : "Compact Context (/compact)",
                    systemImage: "arrow.down.right.and.arrow.up.left"
                )
            }
            .disabled(isBusy)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .frame(width: 28, height: 28)
                .background(theme.elevatedChip)
                .clipShape(Circle())
                .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
        }
        .accessibilityLabel(isVietnamese ? "Đính kèm ảnh hoặc ngữ cảnh" : "Attach Image or Context")
    }

    // MARK: - Mode Selector Micro-Pill (26pt: Chat / Plan / Agent)

    private var modeSelectorMenu: some View {
        let accent = AIChatBrandingHelper.modeAccentColor(activeChatMode, theme: theme)

        return Menu {
            ForEach(AgentChatMode.allCases) { mode in
                Button {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onChangeMode(mode)
                } label: {
                    let title = "\(AIChatBrandingHelper.modeShortPillTitle(mode)) — \(mode.detail(isVietnamese: isVietnamese))"
                    if activeChatMode == mode {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(AIChatBrandingHelper.modeShortPillTitle(mode), systemImage: mode.symbol)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: activeChatMode.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(AIChatBrandingHelper.modeShortPillTitle(activeChatMode))
                    .font(.system(size: 11.5, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundColor(accent)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(accent.opacity(theme.isDark ? 0.16 : 0.11))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(accent.opacity(0.30), lineWidth: 0.5))
        }
        .accessibilityLabel(isVietnamese ? "Chọn chế độ Chat, Plan hoặc Agent" : "Select Chat, Plan, or Agent Mode")
    }

    // MARK: - Reasoning Effort Micro-Pill (26pt: Nhanh / Cân bằng / Sâu)

    private var reasoningEffortMenu: some View {
        let effortColor: Color = {
            switch reasoningEffort {
            case .fast: return theme.positive
            case .balanced: return theme.accent
            case .deep: return theme.accentSecondary
            }
        }()

        return Menu {
            Section(isVietnamese ? "Mức suy luận (Reasoning Effort)" : "Reasoning Effort") {
                ForEach(AIReasoningEffort.allCases) { effort in
                    Button {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        onChangeReasoningEffort(effort)
                    } label: {
                        let label = effort.localizedLabel(isVietnamese: isVietnamese)
                        if reasoningEffort == effort {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Label(label, systemImage: effort.symbolName)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: reasoningEffort.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                Text(reasoningEffort.localizedLabel(isVietnamese: isVietnamese))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(effortColor)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(effortColor.opacity(theme.isDark ? 0.14 : 0.10))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(effortColor.opacity(0.28), lineWidth: 0.5))
        }
        .accessibilityLabel(isVietnamese ? "Chọn mức độ suy luận AI" : "Select AI Reasoning Effort")
    }

    // MARK: - Permission Micro-Pill (26pt, Shown ONLY in Agent Mode)

    private var permissionBadgeMenu: some View {
        let permColor = AIChatBrandingHelper.permissionColor(permissionLevel)

        return Menu {
            Section(isVietnamese ? "Cấp quyền thao tác (L0–L3)" : "Action Permissions (L0–L3)") {
                ForEach(AgentPermissionLevel.allCases) { level in
                    Button {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        onChangePermission(level)
                    } label: {
                        if permissionLevel == level {
                            Label(level.title(isVietnamese: isVietnamese), systemImage: "checkmark")
                        } else {
                            Text(level.title(isVietnamese: isVietnamese))
                        }
                    }
                }
            }

            Section(isVietnamese ? "Giới hạn lượt tự động" : "Max Autonomous Turns") {
                ForEach([4, 8, 12, 16], id: \.self) { limit in
                    Button {
                        onChangeMaxSteps(limit)
                    } label: {
                        let unit = isVietnamese ? "lượt" : "turns"
                        if maxSteps == limit {
                            Label("\(limit) \(unit)", systemImage: "checkmark")
                        } else {
                            Text("\(limit) \(unit)")
                        }
                    }
                }
            }

            Section(isVietnamese ? "Kiểm chứng sau khi sửa" : "Post-Edit Verification") {
                Button {
                    onToggleAutoVerify()
                } label: {
                    let label = isVietnamese ? "Tự kiểm tra & Tự sửa lỗi" : "Auto-Verify & Self-Heal"
                    if autoVerifyAfterEdit {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }

            if hasSessionToolGrants {
                Divider()
                Button(role: .destructive) {
                    onRevokeSessionGrants()
                } label: {
                    Label(
                        isVietnamese ? "Thu hồi quyền đã cấp phiên này" : "Revoke Session Tool Grants",
                        systemImage: "lock.rotation"
                    )
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: permissionLevel.symbol)
                    .font(.system(size: 9.5, weight: .bold))
                Text(AIChatBrandingHelper.permissionCompactCode(permissionLevel))
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            }
            .foregroundColor(permColor)
            .padding(.horizontal, 7.5)
            .frame(height: 26)
            .background(permColor.opacity(theme.isDark ? 0.16 : 0.11))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(permColor.opacity(0.30), lineWidth: 0.5))
        }
        .accessibilityLabel(isVietnamese ? "Cấp quyền Agent" : "Agent Permission Level")
    }

    // MARK: - Voice Dictation Button (28x28pt)

    private var voiceDictationButton: some View {
        Button {
            AgentBackgroundCoordinator.shared.triggerLightHaptic()
            if voiceDictation.isRecording {
                voiceDictation.stop()
            } else {
                voiceBasePrompt = promptInput
                let localeID = isVietnamese ? "vi-VN" : "en-US"
                voiceDictation.toggle(localeIdentifier: localeID) { spoken in
                    let prefix = voiceBasePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    promptInput = prefix.isEmpty ? spoken : "\(prefix) \(spoken)"
                }
            }
        } label: {
            Image(systemName: voiceDictation.isRecording ? "mic.fill" : "mic")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(voiceDictation.isRecording ? .white : theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(voiceDictation.isRecording ? theme.destructive : Color.clear)
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(
                        voiceDictation.isRecording ? theme.destructive.opacity(0.45) : Color.clear,
                        lineWidth: 0.5
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isVietnamese ? "Nhập lệnh bằng giọng nói" : "Voice Dictation")
    }

    // MARK: - Live /Skill & @Mention Autocomplete Bar

    @ViewBuilder
    private func triggerAutocompleteBar(trigger: TriggerMatch) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                switch trigger {
                case .slash(let query):
                    let systemShortcuts: [(cmd: String, title: String)] = [
                        ("/compact", isVietnamese ? "Nén ngữ cảnh" : "Compact Context"),
                        ("/quota", isVietnamese ? "Token & Hạn mức" : "Tokens & Quotas"),
                        ("/memory", isVietnamese ? "Bộ nhớ Dự án" : "Project Memory"),
                        ("/checkpoints", isVietnamese ? "Checkpoints khôi phục" : "Checkpoints"),
                        ("/sshtest", isVietnamese ? "SSH Test & VPS" : "SSH Test & VPS"),
                        ("/config", isVietnamese ? "Cấu hình AI & MCP" : "AI & MCP Settings"),
                        ("/model", isVietnamese ? "Đổi Model đang dùng" : "Switch Model")
                    ].filter { query.isEmpty || $0.cmd.contains(query) || $0.title.lowercased().contains(query) }

                    ForEach(systemShortcuts, id: \.cmd) { item in
                        Button {
                            replaceActiveTriggerToken(with: "\(item.cmd) ")
                        } label: {
                            HStack(spacing: 5) {
                                Text(item.cmd)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(theme.accent)
                                Text(item.title)
                                    .font(.system(size: 11))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(theme.surface)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }

                    let matchedSkills = skills.filter {
                        query.isEmpty
                            || $0.slashCommand.lowercased().contains(query)
                            || $0.title.lowercased().contains(query)
                    }
                    ForEach(matchedSkills) { skill in
                        Button {
                            replaceActiveTriggerToken(with: "\(skill.slashCommand) ")
                        } label: {
                            HStack(spacing: 5) {
                                Text(skill.slashCommand)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(theme.warning)
                                Text(skill.title)
                                    .font(.system(size: 11))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(theme.surface)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }

                    StudioMicroPillButton(
                        title: isVietnamese ? "Tạo Skill" : "New Skill",
                        icon: "plus.circle",
                        tone: .warning,
                        theme: theme,
                        height: 28
                    ) {
                        onOpenSkillCreator()
                    }

                case .mention(let query):
                    let builtins = ["@active", "@selection", "@problems", "@terminal", "@git"]
                    let safeFiles = relativeFilePaths
                        .filter { !AgentContextSecretGuard.isSensitivePath($0) }
                        .map { "@\($0)" }
                    let candidates = (builtins + safeFiles).filter {
                        query.isEmpty || $0.lowercased().contains(query)
                    }

                    ForEach(Array(candidates.prefix(14)), id: \.self) { item in
                        Button {
                            replaceActiveTriggerToken(with: "\(item) ")
                        } label: {
                            Text(item)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(theme.surface)
                                .foregroundColor(
                                    builtins.contains(item) ? theme.accent : theme.textPrimary
                                )
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
    }

    // MARK: - Composer Helpers

    private func insertAtEnd(_ token: String) {
        if !promptInput.isEmpty && !promptInput.hasSuffix(" ") && !promptInput.hasSuffix("\n") {
            promptInput += " "
        }
        promptInput += token
    }

    private func replaceActiveTriggerToken(with replacement: String) {
        guard !promptInput.isEmpty else {
            promptInput = replacement
            return
        }
        let start = promptInput.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map { promptInput.index(after: $0) } ?? promptInput.startIndex
        promptInput.replaceSubrange(start..<promptInput.endIndex, with: replacement)
    }

    private func captureLivePreviewImage() {
        guard let capture = onCaptureLivePreview, !isCapturingLivePreview else { return }
        let currentTotal = pendingImages.count + inFlightImageAttachments
        guard currentTotal < Self.maxPendingImages else {
            attachmentNotice = isVietnamese
                ? "Tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn."
                : "Maximum \(Self.maxPendingImages) attached images per message."
            return
        }
        isCapturingLivePreview = true
        attachmentNotice = nil
        Task {
            let capturedData = await capture()
            isCapturingLivePreview = false
            if let capturedData, let image = UIImage(data: capturedData) {
                attachUIImage(image)
            } else {
                attachmentNotice = isVietnamese
                    ? "Không chụp được Live Web Preview — hãy mở xem trước web trước."
                    : "Could not capture Live Web Preview — open web preview first."
            }
        }
    }

    private func attachUIImage(_ image: UIImage) {
        let currentTotal = pendingImages.count + inFlightImageAttachments
        guard currentTotal < Self.maxPendingImages else {
            attachmentNotice = isVietnamese
                ? "Tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn."
                : "Maximum \(Self.maxPendingImages) attached images per message."
            return
        }
        inFlightImageAttachments += 1
        attachmentNotice = nil

        Task {
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(image)
            }.value
            inFlightImageAttachments = max(0, inFlightImageAttachments - 1)
            guard let compressed else { return }
            guard pendingImages.count < Self.maxPendingImages else {
                attachmentNotice = isVietnamese
                    ? "Tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn."
                    : "Maximum \(Self.maxPendingImages) attached images per message."
                return
            }
            pendingImages.append(AIAttachmentImage(
                jpegData: compressed.data,
                width: compressed.width,
                height: compressed.height
            ))
        }
    }

    private func handlePrimaryAction() {
        voiceDictation.stop()
        if isBusy {
            enqueueCurrentPrompt()
            return
        }
        guard canSend, !isSubmittingPrompt else { return }
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        let textToSend = promptInput
        let imagesToSend = pendingImages
        promptInput = ""
        pendingImages = []
        attachmentNotice = nil
        onSubmitPrompt(textToSend, imagesToSend)
    }

    private func enqueueCurrentPrompt() {
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        promptInput = ""
        onEnqueuePrompt(trimmed)
    }
}
