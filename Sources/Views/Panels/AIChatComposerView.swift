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
    @Binding var editDraftImages: [AIAttachmentImage]?

    let sessionID: UUID?
    let autonomousFixLoopEnabled: Bool
    let handsFreeAutoSpeak: Bool
    @Binding var annotatedImageUpdate: AIAnnotatedImageUpdate?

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
    let onLoadDraft: (UUID) -> (text: String, images: [AIAttachmentImage])
    let onSaveDraft: (UUID, String, [AIAttachmentImage]) -> Void
    let onToggleAutonomousFixLoop: () -> Void
    let onToggleHandsFreeAutoSpeak: () -> Void
    let onAnnotateImage: (AIAttachmentImage) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isPromptFocused: Bool

    @State private var promptInput: String = ""
    @State private var voiceBasePrompt: String = ""
    @StateObject private var voiceDictation = VoiceDictationService()
    @State private var pendingImages: [AIAttachmentImage] = []
    @State private var inFlightImageAttachments: Int = 0
    @State private var isCapturingLivePreview: Bool = false
    @State private var attachmentNotice: String? = nil
    @State private var trackedSessionID: UUID?
    @State private var sessionGeneration: Int = 0
    @State private var hasClipboardImage: Bool = false

    init(
        activeChatMode: AgentChatMode,
        reasoningEffort: AIReasoningEffort,
        permissionLevel: AgentPermissionLevel,
        maxSteps: Int,
        autoVerifyAfterEdit: Bool,
        hasSessionToolGrants: Bool,
        isBusy: Bool,
        isSubmittingPrompt: Bool,
        palette: IDEColorPalette,
        isVietnamese: Bool,
        workspaceRootPath: String,
        skills: [AgentSkill],
        relativeFilePaths: [String],
        activeTabTitle: String?,
        activeTabRelativePath: String?,
        hasSelectionSnippet: Bool,
        editDraftText: Binding<String?>,
        editDraftImages: Binding<[AIAttachmentImage]?> = .constant(nil),
        sessionID: UUID? = nil,
        autonomousFixLoopEnabled: Bool = false,
        handsFreeAutoSpeak: Bool = false,
        annotatedImageUpdate: Binding<AIAnnotatedImageUpdate?> = .constant(nil),
        onCaptureLivePreview: (() async -> Data?)?,
        onChangeMode: @escaping (AgentChatMode) -> Void,
        onChangeReasoningEffort: @escaping (AIReasoningEffort) -> Void,
        onChangePermission: @escaping (AgentPermissionLevel) -> Void,
        onChangeMaxSteps: @escaping (Int) -> Void,
        onToggleAutoVerify: @escaping () -> Void,
        onRevokeSessionGrants: @escaping () -> Void,
        onOpenSkillCreator: @escaping () -> Void,
        onCompact: @escaping () -> Void,
        onPreviewImage: @escaping (AIAttachmentImage) -> Void,
        onSubmitPrompt: @escaping (String, [AIAttachmentImage]) -> Void,
        onEnqueuePrompt: @escaping (String) -> Void,
        onStopGeneration: @escaping () -> Void,
        onLoadDraft: @escaping (UUID) -> (text: String, images: [AIAttachmentImage]) = { _ in ("", []) },
        onSaveDraft: @escaping (UUID, String, [AIAttachmentImage]) -> Void = { _, _, _ in },
        onToggleAutonomousFixLoop: @escaping () -> Void = {},
        onToggleHandsFreeAutoSpeak: @escaping () -> Void = {},
        onAnnotateImage: @escaping (AIAttachmentImage) -> Void = { _ in }
    ) {
        self.activeChatMode = activeChatMode
        self.reasoningEffort = reasoningEffort
        self.permissionLevel = permissionLevel
        self.maxSteps = maxSteps
        self.autoVerifyAfterEdit = autoVerifyAfterEdit
        self.hasSessionToolGrants = hasSessionToolGrants
        self.isBusy = isBusy
        self.isSubmittingPrompt = isSubmittingPrompt
        self.palette = palette
        self.isVietnamese = isVietnamese
        self.workspaceRootPath = workspaceRootPath
        self.skills = skills
        self.relativeFilePaths = relativeFilePaths
        self.activeTabTitle = activeTabTitle
        self.activeTabRelativePath = activeTabRelativePath
        self.hasSelectionSnippet = hasSelectionSnippet
        self._editDraftText = editDraftText
        self._editDraftImages = editDraftImages
        self.sessionID = sessionID
        self._trackedSessionID = State(initialValue: sessionID)
        self.autonomousFixLoopEnabled = autonomousFixLoopEnabled
        self.handsFreeAutoSpeak = handsFreeAutoSpeak
        self._annotatedImageUpdate = annotatedImageUpdate
        self.onCaptureLivePreview = onCaptureLivePreview
        self.onChangeMode = onChangeMode
        self.onChangeReasoningEffort = onChangeReasoningEffort
        self.onChangePermission = onChangePermission
        self.onChangeMaxSteps = onChangeMaxSteps
        self.onToggleAutoVerify = onToggleAutoVerify
        self.onRevokeSessionGrants = onRevokeSessionGrants
        self.onOpenSkillCreator = onOpenSkillCreator
        self.onCompact = onCompact
        self.onPreviewImage = onPreviewImage
        self.onSubmitPrompt = onSubmitPrompt
        self.onEnqueuePrompt = onEnqueuePrompt
        self.onStopGeneration = onStopGeneration
        self.onLoadDraft = onLoadDraft
        self.onSaveDraft = onSaveDraft
        self.onToggleAutonomousFixLoop = onToggleAutonomousFixLoop
        self.onToggleHandsFreeAutoSpeak = onToggleHandsFreeAutoSpeak
        self.onAnnotateImage = onAnnotateImage
    }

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

    private var remainingImageSlots: Int {
        max(0, Self.maxPendingImages - (pendingImages.count + inFlightImageAttachments))
    }

    private var isAtImageCapacity: Bool {
        pendingImages.count >= Self.maxPendingImages || remainingImageSlots == 0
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

            if hasClipboardImage && (pendingImages.count + inFlightImageAttachments) < Self.maxPendingImages {
                HStack(spacing: 6) {
                    StudioMicroPillButton(
                        title: isVietnamese ? "Dán ảnh Clipboard" : "Paste Image",
                        icon: "doc.on.clipboard",
                        tone: .accent,
                        theme: theme,
                        height: 26,
                        horizontalPadding: 10
                    ) {
                        pasteClipboardImage()
                    }
                    .accessibilityLabel(isVietnamese ? "Dán ảnh từ Clipboard" : "Paste Image from Clipboard")

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
            }

            // Studio AI Floating Pill Composer (cornerRadius: 22, 0.5pt hairline + busy glow)
            VStack(alignment: .leading, spacing: 8) {
                if !pendingImages.isEmpty || inFlightImageAttachments > 0 || isCapturingLivePreview {
                    pendingImagesStrip
                }

                // Auto-growing multi-line text input (1-5 lines on iOS 16+ with Return newline; single-line on iOS 15).
                // Intentionally omits `ToolbarItemGroup(placement: .keyboard)` so iOS 26+ Liquid Glass floating
                // keyboard capsules never collide with or add a dead gap beneath this floating composer pill.
                Group {
                    if #available(iOS 16.0, *) {
                        TextField(placeholderText, text: $promptInput, axis: .vertical)
                            .lineLimit(1...5)
                            .focused($isPromptFocused)
                    } else {
                        TextField(placeholderText, text: $promptInput)
                            .focused($isPromptFocused)
                            .submitLabel(.send)
                            .onSubmit {
                                handlePrimaryAction()
                            }
                    }
                }
                .font(.system(size: 14.5))
                .foregroundColor(theme.textPrimary)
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
                                if autonomousFixLoopEnabled {
                                    StudioMicroPillButton(
                                        title: "Fix Loop",
                                        icon: "arrow.triangle.2.circlepath",
                                        tone: .positive,
                                        theme: theme,
                                        height: 26,
                                        horizontalPadding: 8
                                    ) {
                                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                        onToggleAutonomousFixLoop()
                                    }
                                    .accessibilityLabel(isVietnamese ? "Tắt vòng lặp tự sửa" : "Disable Autonomous Fix Loop")
                                }
                            }
                            if handsFreeAutoSpeak {
                                StudioIconChipButton(
                                    systemImage: "speaker.wave.2.fill",
                                    theme: theme,
                                    size: 26,
                                    iconSize: 11,
                                    tint: theme.accent,
                                    fill: theme.accent.opacity(theme.isDark ? 0.16 : 0.11),
                                    borderColor: theme.accent.opacity(0.30),
                                    accessibilityLabel: isVietnamese ? "Tắt tự đọc phản hồi" : "Disable Auto-Speak Replies"
                                ) {
                                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                    onToggleHandsFreeAutoSpeak()
                                }
                            }
                        }
                    }
                    .frame(height: 28)

                    if isPromptFocused {
                        Button {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            dismissKeyboard()
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Ẩn bàn phím" : "Dismiss Keyboard")
                    }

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
                        .keyboardShortcut(.return, modifiers: .command)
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
        .onAppear {
            trackedSessionID = sessionID
            if let activeID = sessionID, promptInput.isEmpty && pendingImages.isEmpty {
                let restored = onLoadDraft(activeID)
                if !restored.text.isEmpty || !restored.images.isEmpty {
                    promptInput = restored.text
                    pendingImages = restored.images
                }
            }
            refreshClipboardImageAvailability()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                refreshClipboardImageAvailability()
            }
        }
        .onChange(of: sessionID) { newSessionID in
            voiceDictation.stop()
            if let previousID = trackedSessionID, previousID != newSessionID {
                onSaveDraft(previousID, promptInput, pendingImages)
            }
            trackedSessionID = newSessionID
            sessionGeneration &+= 1
            if let newSessionID {
                let restored = onLoadDraft(newSessionID)
                promptInput = restored.text
                pendingImages = restored.images
            } else {
                promptInput = ""
                pendingImages = []
            }
        }
        .onChange(of: promptInput) { newText in
            if let activeID = trackedSessionID ?? sessionID {
                onSaveDraft(activeID, newText, pendingImages)
            }
        }
        .onChange(of: pendingImages) { newImages in
            if let activeID = trackedSessionID ?? sessionID {
                onSaveDraft(activeID, promptInput, newImages)
            }
        }
        .onChange(of: annotatedImageUpdate) { update in
            guard let update else { return }
            if let idx = pendingImages.firstIndex(where: { $0.id == update.targetID }) {
                pendingImages[idx] = update.replacement
            }
            annotatedImageUpdate = nil
            if let activeID = trackedSessionID ?? sessionID {
                onSaveDraft(activeID, promptInput, pendingImages)
            }
        }
        .onChange(of: editDraftText) { newDraft in
            guard let draft = newDraft else { return }
            promptInput = draft
            editDraftText = nil
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                isPromptFocused = true
            }
        }
        .onChange(of: editDraftImages) { newImages in
            guard let imgs = newImages else { return }
            pendingImages = imgs
            editDraftImages = nil
        }
        .onChange(of: workspaceRootPath) { _ in
            voiceDictation.stop()
            attachmentNotice = nil
        }
        .onDisappear {
            if let activeID = trackedSessionID ?? sessionID {
                onSaveDraft(activeID, promptInput, pendingImages)
            }
            voiceDictation.stop()
        }
    }

    // MARK: - Pending Images Strip

    private var pendingImagesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingImages) { img in
                    ZStack {
                        if let uiImg = AIChatImageCache.image(for: img) {
                            Button {
                                dismissKeyboard()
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
                    }
                    .frame(width: 52, height: 52)
                    .overlay(
                        Button {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            dismissKeyboard()
                            onAnnotateImage(img)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 18, height: 18)
                                .background(theme.accent)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Chú thích ảnh" : "Annotate Image")
                        .offset(x: -3, y: 3),
                        alignment: .bottomLeading
                    )
                    .overlay(
                        Button {
                            pendingImages.removeAll { $0.id == img.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(.white)
                                .background(Color.black.opacity(0.75).clipShape(Circle()))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Xoá ảnh" : "Remove Image")
                        .offset(x: 4, y: -4),
                        alignment: .topTrailing
                    )
                    .padding(.top, 4)
                    .padding(.leading, 4)
                    .padding(.trailing, 4)
                    .padding(.bottom, 4)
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

                if !pendingImages.isEmpty {
                    Text("\(pendingImages.count)/\(Self.maxPendingImages)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(isAtImageCapacity ? theme.warning : theme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(
                            isAtImageCapacity
                                ? theme.warning.opacity(theme.isDark ? 0.16 : 0.11)
                                : theme.elevatedChip
                        )
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(
                                isAtImageCapacity ? theme.warning.opacity(0.36) : theme.border,
                                lineWidth: 0.5
                            )
                        )
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Leading '+' Attachment & Context Menu (28x28pt)

    private var attachmentPlusMenu: some View {
        let imageSectionTitle: String = isAtImageCapacity
            ? (isVietnamese
                ? "Hình ảnh (Đã đạt tối đa \(Self.maxPendingImages)/\(Self.maxPendingImages))"
                : "Images (Limit reached \(Self.maxPendingImages)/\(Self.maxPendingImages))")
            : (!pendingImages.isEmpty
                ? (isVietnamese
                    ? "Hình ảnh (\(pendingImages.count)/\(Self.maxPendingImages))"
                    : "Images (\(pendingImages.count)/\(Self.maxPendingImages))")
                : (isVietnamese ? "Hình ảnh & Giao diện" : "Images & Visuals"))

        return Menu {
            Section(imageSectionTitle) {
                Button {
                    dismissKeyboard()
                    let remaining = remainingImageSlots
                    guard pendingImages.count < Self.maxPendingImages, remaining > 0 else {
                        attachmentNotice = isVietnamese
                            ? "Đã đạt giới hạn tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn."
                            : "Maximum \(Self.maxPendingImages) attached images per message reached."
                        return
                    }
                    let originSession = trackedSessionID ?? sessionID
                    let originGeneration = sessionGeneration
                    NativeDocumentPickerPresenter.shared.presentPhotoLibraryPicker(maxCount: remaining) { images in
                        guard sessionGeneration == originGeneration,
                              (trackedSessionID ?? sessionID) == originSession else {
                            return
                        }
                        let available = max(0, Self.maxPendingImages - (pendingImages.count + inFlightImageAttachments))
                        guard pendingImages.count < Self.maxPendingImages, available > 0 else {
                            attachmentNotice = isVietnamese
                                ? "Đã đạt giới hạn tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn."
                                : "Maximum \(Self.maxPendingImages) attached images per message reached."
                            return
                        }
                        for image in images.prefix(available) {
                            attachUIImage(image)
                        }
                        if images.count > available {
                            attachmentNotice = isVietnamese
                                ? "Chỉ đính kèm thêm \(available) ảnh (tối đa \(Self.maxPendingImages) ảnh/tin nhắn)."
                                : "Attached \(available) image(s) (maximum \(Self.maxPendingImages) per message)."
                        }
                    }
                } label: {
                    Label(
                        isAtImageCapacity
                            ? (isVietnamese
                                ? "Thư viện ảnh (\(Self.maxPendingImages)/\(Self.maxPendingImages))"
                                : "Photo Library (\(Self.maxPendingImages)/\(Self.maxPendingImages))")
                            : (isVietnamese ? "Thư viện ảnh" : "Photo Library"),
                        systemImage: "photo.on.rectangle"
                    )
                }
                .disabled(isAtImageCapacity)

                Button {
                    dismissKeyboard()
                    guard !isAtImageCapacity else {
                        attachmentNotice = isVietnamese
                            ? "Đã đạt giới hạn tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn."
                            : "Maximum \(Self.maxPendingImages) attached images per message reached."
                        return
                    }
                    let originSession = trackedSessionID ?? sessionID
                    let originGeneration = sessionGeneration
                    NativeDocumentPickerPresenter.shared.presentCameraPicker { image in
                        guard sessionGeneration == originGeneration,
                              (trackedSessionID ?? sessionID) == originSession else {
                            return
                        }
                        attachUIImage(image)
                    }
                } label: {
                    Label(isVietnamese ? "Chụp ảnh" : "Take Photo", systemImage: "camera")
                }
                .disabled(isAtImageCapacity)

                Button {
                    pasteClipboardImage()
                } label: {
                    Label(isVietnamese ? "Dán ảnh Clipboard" : "Paste Image from Clipboard", systemImage: "doc.on.clipboard")
                }
                .disabled(isAtImageCapacity)

                if onCaptureLivePreview != nil {
                    Button {
                        dismissKeyboard()
                        captureLivePreviewImage()
                    } label: {
                        Label(
                            isVietnamese ? "Chụp Live Web Preview" : "Capture Live Web Preview",
                            systemImage: "macwindow"
                        )
                    }
                    .disabled(isAtImageCapacity || isCapturingLivePreview)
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

            Section(isVietnamese ? "Tự động & Giọng nói" : "Automation & Voice") {
                Button {
                    dismissKeyboard()
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onToggleAutonomousFixLoop()
                } label: {
                    let label = isVietnamese ? "Vòng lặp tự sửa đến khi xanh" : "Autonomous Fix Loop"
                    if autonomousFixLoopEnabled {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Label(label, systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                Button {
                    dismissKeyboard()
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onToggleHandsFreeAutoSpeak()
                } label: {
                    let label = isVietnamese ? "Tự đọc phản hồi (TTS)" : "Auto-Speak Replies (TTS)"
                    if handsFreeAutoSpeak {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Label(label, systemImage: "speaker.wave.2")
                    }
                }
            }

            Divider()

            Button {
                dismissKeyboard()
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
                    dismissKeyboard()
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
                        dismissKeyboard()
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
                        dismissKeyboard()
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
                ForEach([4, 8, 12, 16, 24, 32], id: \.self) { limit in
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

                Button {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    onToggleAutonomousFixLoop()
                } label: {
                    let label = isVietnamese ? "Vòng lặp tự sửa đến khi xanh" : "Autonomous Fix Loop"
                    if autonomousFixLoopEnabled {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Label(label, systemImage: "arrow.triangle.2.circlepath")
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
                dismissKeyboard()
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
                        dismissKeyboard()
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
        let originSession = trackedSessionID ?? sessionID
        let originGeneration = sessionGeneration
        isCapturingLivePreview = true
        attachmentNotice = nil
        Task { @MainActor in
            let capturedData = await capture()
            isCapturingLivePreview = false
            guard sessionGeneration == originGeneration,
                  (trackedSessionID ?? sessionID) == originSession else {
                return
            }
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
        let originSession = trackedSessionID ?? sessionID
        let originGeneration = sessionGeneration
        inFlightImageAttachments += 1
        attachmentNotice = nil

        Task { @MainActor in
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(image)
            }.value
            inFlightImageAttachments = max(0, inFlightImageAttachments - 1)
            guard sessionGeneration == originGeneration,
                  (trackedSessionID ?? sessionID) == originSession else {
                return
            }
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

    private func dismissKeyboard() {
        isPromptFocused = false
        StudioKeyboardDismiss.dismiss()
    }

    private func refreshClipboardImageAvailability() {
        hasClipboardImage = UIPasteboard.general.hasImages
    }

    private func pasteClipboardImage() {
        if let clipImg = UIPasteboard.general.image {
            AgentBackgroundCoordinator.shared.triggerLightHaptic()
            attachUIImage(clipImg)
            hasClipboardImage = false
        } else {
            hasClipboardImage = false
            attachmentNotice = isVietnamese
                ? "Clipboard hiện chưa có hình ảnh."
                : "No image found in clipboard."
        }
    }

    private func handlePrimaryAction() {
        voiceDictation.stop()
        dismissKeyboard()
        if isBusy {
            enqueueCurrentPrompt()
            return
        }
        guard canSend, !isSubmittingPrompt else { return }
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        sessionGeneration &+= 1
        let targetSession = trackedSessionID ?? sessionID
        let textToSend = promptInput
        let imagesToSend = pendingImages
        promptInput = ""
        pendingImages = []
        attachmentNotice = nil
        if let targetSession {
            onSaveDraft(targetSession, "", [])
        }
        onSubmitPrompt(textToSend, imagesToSend)
    }

    private func enqueueCurrentPrompt() {
        dismissKeyboard()
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !pendingImages.isEmpty || inFlightImageAttachments > 0 {
            attachmentNotice = isVietnamese
                ? "Hàng đợi chỉ hỗ trợ văn bản — hãy gỡ ảnh đính kèm để xếp hàng đợi, hoặc chờ lượt hiện tại xong để gửi kèm ảnh."
                : "Queued prompts are text-only — remove attached images to queue now, or wait for the current turn to finish to send with images."
            return
        }
        AgentBackgroundCoordinator.shared.triggerLightHaptic()
        let targetSession = trackedSessionID ?? sessionID
        promptInput = ""
        attachmentNotice = nil
        if let targetSession {
            onSaveDraft(targetSession, "", pendingImages)
        }
        onEnqueuePrompt(trimmed)
    }
}
