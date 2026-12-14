import Foundation
import SwiftUI
import UIKit

/// Self-contained floating pill composer owning all typing, voice dictation, image attachment,
/// and `/` / `@` autocomplete state so keystrokes never trigger chat timeline redraws.
struct AIChatComposerView: View {
    private static let maxPendingImages = 4

    let activeChatMode: AgentChatMode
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
            return isVietnamese ? "Gõ tiếp để xếp hàng đợi..." : "Type next message to queue..."
        }
        switch activeChatMode {
        case .ask:
            return isVietnamese ? "Nhắn tin, /skill hoặc @file..." : "Message, /skill, or @file..."
        case .plan:
            return isVietnamese ? "Mô tả tính năng cần lập kế hoạch..." : "Describe feature to architect & plan..."
        case .agent:
            return isVietnamese ? "Giao việc lập trình (/fix, @file, ảnh)..." : "Describe a coding task (/fix, @file, image)..."
        }
    }

    private var pillFillColor: Color {
        palette.isDark
            ? Color(hex: palette.currentLineBackground)
            : Color(hex: palette.sidebarBackground)
    }

    private var pillBorderColor: Color {
        if voiceDictation.isRecording {
            return Color.red.opacity(0.65)
        }
        return palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.13)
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
                        .foregroundColor(.orange)
                    Text(notice)
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)
                    if attachmentNotice != nil {
                        Button {
                            attachmentNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.orange)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 12)
            }

            // Floating ChatGPT / Claude-style rounded pill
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
                .font(.system(size: 15))
                .foregroundColor(Color(hex: palette.foreground))
                .submitLabel(.send)
                .onSubmit {
                    handlePrimaryAction()
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)

                // Compact bottom toolbar inside the pill
                HStack(spacing: 7) {
                    attachmentPlusMenu

                    modeSelectorMenu

                    if activeChatMode == .agent {
                        permissionBadgeMenu
                    }

                    Spacer(minLength: 4)

                    voiceDictationButton

                    if isBusy {
                        if canQueueText {
                            Button {
                                enqueueCurrentPrompt()
                            } label: {
                                Image(systemName: "text.badge.plus")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.orange)
                                    .frame(width: 32, height: 32)
                                    .background(Color.orange.opacity(0.16))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isVietnamese ? "Xếp vào hàng đợi" : "Enqueue Prompt")
                        }

                        Button {
                            voiceDictation.stop()
                            onStopGeneration()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.red.opacity(0.90))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Dừng tạo phản hồi" : "Stop Generation")
                    } else {
                        let sendEnabled = canSend && !isSubmittingPrompt
                        Button {
                            handlePrimaryAction()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(
                                    sendEnabled
                                        ? AIChatBrandingHelper.primaryInvertedInkColor(palette)
                                        : Color(hex: palette.gutterForeground).opacity(0.55)
                                )
                                .frame(width: 34, height: 34)
                                .background(
                                    sendEnabled
                                        ? AIChatBrandingHelper.primaryInkColor(palette)
                                        : AIChatBrandingHelper.elevatedSurfaceColor(palette)
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!sendEnabled)
                        .accessibilityLabel(isVietnamese ? "Gửi tin nhắn" : "Send Message")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(pillFillColor)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(pillBorderColor, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.28 : 0.08),
                radius: 10,
                x: 0,
                y: 3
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

    // MARK: - Pending Images Strip (Inside Top of Pill)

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
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            pendingImages.removeAll { $0.id == img.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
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
                        ProgressView()
                            .scaleEffect(0.7)
                        Text(isCapturingLivePreview
                             ? (isVietnamese ? "Đang chụp..." : "Capturing...")
                             : (isVietnamese ? "Đang xử lý..." : "Processing..."))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 56)
                    .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Leading '+' Attachment & Context Menu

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
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color(hex: palette.foreground))
                .frame(width: 32, height: 32)
                .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                .clipShape(Circle())
        }
        .accessibilityLabel(isVietnamese ? "Đính kèm ảnh hoặc ngữ cảnh" : "Attach Image or Context")
    }

    // MARK: - Mode Selector Pill (Chat / Plan / Agent)

    private var modeSelectorMenu: some View {
        let accent = AIChatBrandingHelper.modeAccentColor(activeChatMode, palette: palette)

        return Menu {
            ForEach(AgentChatMode.allCases) { mode in
                Button {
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
                    .font(.system(size: 10.5, weight: .semibold))
                Text(AIChatBrandingHelper.modeShortPillTitle(activeChatMode))
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundColor(accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(accent.opacity(palette.isDark ? 0.16 : 0.12))
            .clipShape(Capsule())
        }
        .accessibilityLabel(isVietnamese ? "Chọn chế độ Chat, Plan hoặc Agent" : "Select Chat, Plan, or Agent Mode")
    }

    // MARK: - Permission Badge (Shown ONLY in Agent Mode)

    private var permissionBadgeMenu: some View {
        let permColor = AIChatBrandingHelper.permissionColor(permissionLevel)

        return Menu {
            Section(isVietnamese ? "Cấp quyền thao tác (L0–L3)" : "Action Permissions (L0–L3)") {
                ForEach(AgentPermissionLevel.allCases) { level in
                    Button {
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
            HStack(spacing: 3.5) {
                Image(systemName: permissionLevel.symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(AIChatBrandingHelper.permissionCompactCode(permissionLevel))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
            }
            .foregroundColor(permColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(permColor.opacity(palette.isDark ? 0.16 : 0.12))
            .clipShape(Capsule())
        }
        .accessibilityLabel(isVietnamese ? "Cấp quyền Agent" : "Agent Permission Level")
    }

    // MARK: - Voice Dictation Button

    private var voiceDictationButton: some View {
        Button {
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
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(voiceDictation.isRecording ? .white : Color(hex: palette.gutterForeground))
                .frame(width: 32, height: 32)
                .background(voiceDictation.isRecording ? Color.red : Color.clear)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isVietnamese ? "Nhập lệnh bằng giọng nói" : "Voice Dictation")
    }

    // MARK: - Live /Skill & @Mention Autocomplete Bar

    @ViewBuilder
    private func triggerAutocompleteBar(trigger: TriggerMatch) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                switch trigger {
                case .slash(let query):
                    let systemShortcuts: [(cmd: String, title: String)] = [
                        ("/compact", isVietnamese ? "Nén ngữ cảnh hội thoại" : "Compact Context"),
                        ("/memory", isVietnamese ? "Mở Bộ nhớ Dự án" : "Open Project Memory"),
                        ("/checkpoints", isVietnamese ? "Xem Checkpoints khôi phục" : "Restore Checkpoints"),
                        ("/sshtest", isVietnamese ? "Mở SSH Test & VPS" : "SSH Test & VPS"),
                        ("/config", isVietnamese ? "Cấu hình AI & MCP" : "AI & MCP Settings"),
                        ("/model", isVietnamese ? "Đổi Model đang dùng" : "Switch Active Model")
                    ].filter { query.isEmpty || $0.cmd.contains(query) || $0.title.lowercased().contains(query) }

                    ForEach(systemShortcuts, id: \.cmd) { item in
                        Button {
                            replaceActiveTriggerToken(with: "\(item.cmd) ")
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.cmd)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.isDark ? .cyan : .blue)
                                Text(item.title)
                                    .font(.system(size: 10))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(pillFillColor)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                            )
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
                            VStack(alignment: .leading, spacing: 1) {
                                Text(skill.slashCommand)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.title)
                                    .font(.system(size: 10))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(pillFillColor)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        onOpenSkillCreator()
                    } label: {
                        Label(isVietnamese ? "Tạo Skill mới" : "New Skill", systemImage: "plus.circle")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.orange.opacity(0.16))
                            .foregroundColor(.orange)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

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
                                .padding(.vertical, 7)
                                .background(pillFillColor)
                                .foregroundColor(
                                    builtins.contains(item)
                                        ? (palette.isDark ? .cyan : .blue)
                                        : Color(hex: palette.foreground)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                                )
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
        promptInput = ""
        onEnqueuePrompt(trimmed)
    }
}
