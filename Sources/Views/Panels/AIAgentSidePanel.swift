import SwiftUI
import UIKit

private enum AIChatImageCache {
    static let shared: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        return cache
    }()

    static func image(for attachment: AIAttachmentImage) -> UIImage? {
        let key = attachment.id.uuidString as NSString
        if let cached = shared.object(forKey: key) {
            return cached
        }
        guard let decoded = UIImage(data: attachment.jpegData) else { return nil }
        shared.setObject(decoded, forKey: key)
        return decoded
    }
}

public struct AIAgentSidePanel: View {
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var sshService: SSHWorkspaceService
    var intelligence: CodeIntelligenceService?
    var gitService: GitService?
    var onClose: () -> Void

    @State private var promptInput: String = ""
    @State private var pendingImages: [AIAttachmentImage] = []
    @State private var attachmentNotice: String? = nil
    @State private var showProjectTools = false
    @State private var proposedCommand: String?
    @State private var showConfigSheet: Bool = false
    @State private var showSkillCreatorSheet: Bool = false
    @State private var newSkillCmd: String = ""
    @State private var newSkillTitle: String = ""
    @State private var newSkillInstruction: String = ""
    @State private var showContextInspector: Bool = false
    @StateObject private var voiceDictation = VoiceDictationService()
    @State private var voiceBasePrompt: String = ""
    @StateObject private var onDeviceAgent = OnDeviceAgentService()
    @State private var agentPanelMode: Int = 0 // 0 = Chat, 1 = On-Device Auto Agent

    public init(
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        preferences: EditorPreferences,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        intelligence: CodeIntelligenceService? = nil,
        gitService: GitService? = nil,
        onClose: @escaping () -> Void
    ) {
        self.aiService = aiService
        self.workspace = workspace
        self.runner = runner
        self.preferences = preferences
        self.projectAgent = projectAgent
        self.sshService = sshService
        self.intelligence = intelligence
        self.gitService = gitService
        self.onClose = onClose
    }

    private enum TriggerMatch {
        case slash(query: String, tokenRange: Range<String.Index>)
        case mention(query: String, tokenRange: Range<String.Index>)
    }

    private var activeTrigger: TriggerMatch? {
        let s = promptInput
        guard !s.isEmpty else { return nil }
        let start = s.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map { s.index(after: $0) } ?? s.startIndex
        let token = String(s[start..<s.endIndex])
        if token.hasPrefix("/") {
            return .slash(query: String(token.dropFirst()).lowercased(), tokenRange: start..<s.endIndex)
        }
        if token.hasPrefix("@") {
            return .mention(query: String(token.dropFirst()).lowercased(), tokenRange: start..<s.endIndex)
        }
        return nil
    }

    private var canSend: Bool {
        !promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty
    }

    public var body: some View {
        let palette = preferences.activePalette

        VStack(spacing: 0) {
            // Top Header Bar
            HStack(spacing: 6) {
                AIProviderLogo(brand: aiService.activeProfile?.chatBrand, size: 18)
                Text("Agent")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Color(hex: palette.foreground))

                // Provider & Model Menu
                Menu {
                    if !aiService.profiles.isEmpty {
                        Section(preferences.tr("Nhà cung cấp", "Providers")) {
                            ForEach(aiService.profiles) { profile in
                                Button {
                                    aiService.setActiveProfile(profile.id)
                                } label: {
                                    HStack {
                                        AIProviderLogo(brand: profile.displayBrand)
                                        Text(profile.name)
                                        if aiService.activeProfile?.id == profile.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    }
                    if let active = aiService.activeProfile {
                        Button {
                            Task { await aiService.refreshModels(for: active.id) }
                        } label: {
                            Label(preferences.tr("Kiểm tra model mới nhất", "Check Latest Models"), systemImage: "arrow.clockwise")
                        }
                    }
                    Button {
                        showConfigSheet = true
                    } label: {
                        Label(preferences.tr("Cấu hình AI...", "Configure AI..."), systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 3) {
                        if let active = aiService.activeProfile, active.isLocal {
                            Image(systemName: "wifi.slash")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        Text(aiService.modelName)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(4)
                    .foregroundColor(Color(hex: palette.gutterForeground))
                }

                // Multi-session Thread Switcher
                Menu {
                    Button {
                        aiService.createNewSession()
                    } label: {
                        Label(preferences.tr("Phiên chat mới", "New Chat Thread"), systemImage: "plus.bubble")
                    }
                    if !aiService.sessions.isEmpty {
                        Section(preferences.tr("Lịch sử phiên chat", "Chat Sessions")) {
                            ForEach(aiService.projectSessions) { session in
                                Button {
                                    aiService.switchSession(to: session.id)
                                } label: {
                                    if session.id == aiService.activeSessionID {
                                        Label(session.title, systemImage: "checkmark")
                                    } else {
                                        Text(session.title)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        showSkillCreatorSheet = true
                    } label: {
                        Label(preferences.tr("Quản lý '/' Skills...", "Manage '/' Skills..."), systemImage: "slash.circle")
                    }
                    if let currentID = aiService.activeSessionID, aiService.sessions.count > 1 {
                        Button(role: .destructive) {
                            aiService.deleteSession(id: currentID)
                        } label: {
                            Label(preferences.tr("Xóa phiên hiện tại", "Delete This Thread"), systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }

                Spacer(minLength: 4)
                Button {
                    proposedCommand = nil
                    showProjectTools = true
                } label: {
                    Image(systemName: "square.stack.3d.up")
                        .foregroundColor(Color(hex: palette.accent))
                }
                .accessibilityLabel("Project memory, checkpoints and SSH tests")

                Button {
                    aiService.clearConversation()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }

                Button {
                    showConfigSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: palette.foreground))
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(hex: palette.headerBackground))

            // Mode Switcher (Chat vs On-Device Auto Agent) + 4-Level Permission Matrix Shield
            HStack(spacing: 6) {
                Picker("", selection: $agentPanelMode) {
                    Text("Chat").tag(0)
                    Text(preferences.tr("Auto Agent", "Auto Agent")).tag(1)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 165)

                Spacer(minLength: 4)

                Menu {
                    Section(preferences.tr("Ma trận Cấp quyền On-Device Agent", "On-Device Agent Permission Matrix")) {
                        ForEach(AgentPermissionLevel.allCases) { level in
                            Button {
                                onDeviceAgent.permissionLevel = level
                            } label: {
                                if onDeviceAgent.permissionLevel == level {
                                    Label(level.title(isVietnamese: preferences.appLanguage == .vietnamese), systemImage: "checkmark")
                                } else {
                                    Text(level.title(isVietnamese: preferences.appLanguage == .vietnamese))
                                }
                            }
                        }
                    }
                    Section(preferences.tr("Giới hạn lượt tự động", "Max Autonomous Turns")) {
                        ForEach([4, 8, 12, 16], id: \.self) { limit in
                            Button {
                                onDeviceAgent.maxSteps = limit
                            } label: {
                                if onDeviceAgent.maxSteps == limit {
                                    Label("\(limit) \(preferences.tr("lượt", "turns"))", systemImage: "checkmark")
                                } else {
                                    Text("\(limit) \(preferences.tr("lượt", "turns"))")
                                }
                            }
                        }
                    }
                    if !onDeviceAgent.sessionAllowedTools.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            onDeviceAgent.resetSessionPermissions()
                        } label: {
                            Label(preferences.tr("Thu hồi quyền đã cấp phiên này", "Revoke Session Tool Grants"), systemImage: "lock.rotation")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: onDeviceAgent.permissionLevel.symbol)
                            .font(.system(size: 10, weight: .bold))
                        Text(onDeviceAgent.permissionLevel.shortBadge)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(permissionColor(onDeviceAgent.permissionLevel).opacity(0.18))
                    .foregroundColor(permissionColor(onDeviceAgent.permissionLevel))
                    .cornerRadius(6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(hex: palette.sidebarBackground))

            // Active Context & Quick /Skill + @Mention Bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let active = workspace.activeTab {
                        Button {
                            insertAtEnd("@\(workspace.relativePath(for: active.fileURL)) ")
                        } label: {
                            Label(active.title, systemImage: "doc.text.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color(hex: palette.accent).opacity(0.2))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(6)
                        }
                    }
                    if workspace.selectedSnippetInActiveTab() != nil {
                        Button {
                            insertAtEnd("@selection ")
                        } label: {
                            Label("@selection", systemImage: "selection.pin.in.out")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.purple.opacity(0.22))
                                .foregroundColor(.purple)
                                .cornerRadius(6)
                        }
                    }

                    ForEach([
                        ("/fix", preferences.tr("Sửa lỗi file đang mở với /fix", "/fix active file bugs")),
                        ("/ui", preferences.tr("Thiết kế / sửa UI với /ui", "/ui design & polish")),
                        ("/refactor", preferences.tr("Làm sạch & tối ưu với /refactor", "/refactor cleanly")),
                        ("@problems", nil),
                        ("@git", nil)
                    ], id: \.0) { chip, instantPrompt in
                        Button {
                            if let instantPrompt, promptInput.trimmingCharacters(in: .whitespaces).isEmpty {
                                promptInput = "\(chip) \(instantPrompt)"
                            } else {
                                insertAtEnd("\(chip) ")
                            }
                        } label: {
                            Text(chip)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(chip.hasPrefix("/") ? Color.orange : Color.cyan)
                                .cornerRadius(6)
                        }
                    }

                    Button {
                        showSkillCreatorSheet = true
                    } label: {
                        Label("+ /Skill", systemImage: "plus")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .cornerRadius(6)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showContextInspector.toggle()
                        }
                    } label: {
                        Label(estimatedContextBadge, systemImage: "eye")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(showContextInspector ? Color(hex: palette.accent).opacity(0.22) : Color(hex: palette.currentLineBackground))
                            .foregroundColor(showContextInspector ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                            .cornerRadius(6)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .background(Color(hex: palette.sidebarBackground))

            if showContextInspector {
                contextInspectorPanel(palette: palette)
            }

            Divider().overlay(Color.white.opacity(0.08))

            if agentPanelMode == 1 {
                onDeviceAutonomousAgentView(palette: palette)
            } else {
            // Messages Stream
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(aiService.messages) { msg in
                            messageBubble(msg, palette: palette)
                                .id(msg.id)
                        }
                        if aiService.isThinking && !(aiService.messages.last?.isStreaming ?? false) {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.8)
                                Text(preferences.tr("Đang chuẩn bị model...", "Preparing model..."))
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            .padding(.horizontal, 10)
                            .id("thinking-indicator")
                        }
                    }
                    .padding(10)
                }
                .onChange(of: aiService.messages.count) { _ in
                    if let lastID = aiService.messages.last?.id {
                        withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                    }
                }
                .onChange(of: aiService.streamRevision) { _ in
                    if let lastID = aiService.messages.last?.id {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
            } // end else (Chat mode)

            // Live /Skill and @Mention Autocomplete Popover
            if let trigger = activeTrigger {
                triggerAutocompleteBar(trigger: trigger, palette: palette)
            }

            // Pending Multimodal Image Strip
            if !pendingImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pendingImages) { img in
                            ZStack(alignment: .topTrailing) {
                                if let uiImg = AIChatImageCache.image(for: img) {
                                    Image(uiImage: uiImg)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 56, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(Color(hex: palette.accent).opacity(0.6), lineWidth: 1)
                                        )
                                }
                                Button {
                                    pendingImages.removeAll { $0.id == img.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundColor(.white)
                                        .background(Color.black.opacity(0.7).clipShape(Circle()))
                                }
                                .offset(x: 4, y: -4)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .background(Color(hex: palette.headerBackground).opacity(0.85))
            }

            if let attachmentNotice {
                Text(attachmentNotice)
                    .font(.system(size: 10.5))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: palette.headerBackground))
            }

            if let voiceErr = voiceDictation.errorMessage {
                Text(voiceErr)
                    .font(.system(size: 10.5))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: palette.headerBackground))
            }

            if let agentErr = projectAgent.errorMessage {
                HStack(spacing: 6) {
                    Text(agentErr)
                        .font(.system(size: 10.5))
                        .foregroundColor(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        projectAgent.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.orange)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.10))
            }

            if let historyError = aiService.historySaveError {
                Text(preferences.tr("Chưa lưu được lịch sử chat: ", "Chat history was not saved: ") + historyError)
                    .font(.system(size: 10.5))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
            }

            Divider().overlay(Color.white.opacity(0.1))

            // Composer Input Row
            HStack(alignment: .bottom, spacing: 6) {
                Menu {
                    Button {
                        NativeDocumentPickerPresenter.shared.presentPhotoLibraryPicker(maxCount: 4) { images in
                            for image in images {
                                attachUIImage(image)
                            }
                        }
                    } label: {
                        Label(preferences.tr("Chọn ảnh từ Thư viện", "Choose Photo from Library"), systemImage: "photo.on.rectangle")
                    }

                    Button {
                        NativeDocumentPickerPresenter.shared.presentCameraPicker { image in
                            attachUIImage(image)
                        }
                    } label: {
                        Label(preferences.tr("Chụp ảnh bằng Camera", "Take Photo with Camera"), systemImage: "camera")
                    }

                    Button {
                        if let clipImg = UIPasteboard.general.image {
                            attachUIImage(clipImg)
                        } else {
                            attachmentNotice = preferences.tr("Clipboard hiện chưa có hình ảnh.", "No image found in clipboard.")
                        }
                    } label: {
                        Label(preferences.tr("Dán ảnh từ Clipboard", "Paste Image from Clipboard"), systemImage: "doc.on.clipboard")
                    }

                    Divider()

                    Button {
                        insertAtEnd("/")
                    } label: {
                        Label(preferences.tr("Gắn Skill ('/')", "Insert '/' Skill"), systemImage: "slash.circle")
                    }

                    Button {
                        insertAtEnd("@")
                    } label: {
                        Label(preferences.tr("Tag File / Context ('@')", "Tag File / Context ('@')"), systemImage: "at")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(Color(hex: palette.accent))
                        .frame(width: 28, height: 32)
                }

                Group {
                    if #available(iOS 16.0, *) {
                        TextField(
                            preferences.tr("Gõ / (Skill), @ (File) hoặc đính ảnh...", "Type / (Skill), @ (File) or attach image..."),
                            text: $promptInput,
                            axis: .vertical
                        )
                        .lineLimit(1...4)
                    } else {
                        TextField(
                            preferences.tr("Gõ / (Skill), @ (File) hoặc đính ảnh...", "Type / (Skill), @ (File) or attach image..."),
                            text: $promptInput
                        )
                    }
                }
                .font(.system(size: 13))
                .padding(8)
                .background(Color(hex: palette.editorBackground))
                .foregroundColor(Color(hex: palette.foreground))
                .cornerRadius(8)

                // Voice Dictation Toggle
                Button {
                    if voiceDictation.isRecording {
                        voiceDictation.stop()
                    } else {
                        voiceBasePrompt = promptInput
                        let localeID = preferences.appLanguage == .vietnamese ? "vi-VN" : "en-US"
                        voiceDictation.toggle(localeIdentifier: localeID) { spoken in
                            let prefix = voiceBasePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            promptInput = prefix.isEmpty ? spoken : "\(prefix) \(spoken)"
                        }
                    }
                } label: {
                    Image(systemName: voiceDictation.isRecording ? "mic.circle.fill" : "mic.circle")
                        .font(.system(size: 22))
                        .foregroundColor(voiceDictation.isRecording ? .red : Color(hex: palette.gutterForeground))
                        .frame(width: 28, height: 32)
                }
                .accessibilityLabel(preferences.tr("Nhập lệnh bằng giọng nói", "Voice Dictation"))

                if (agentPanelMode == 1 ? onDeviceAgent.isRunning : aiService.isThinking) {
                    Button {
                        if agentPanelMode == 1 {
                            onDeviceAgent.stop()
                        } else {
                            aiService.stopGenerating()
                        }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(.red.opacity(0.85))
                    }
                } else {
                    Button {
                        voiceDictation.stop()
                        let current = promptInput
                        let imgs = pendingImages
                        promptInput = ""
                        pendingImages = []
                        attachmentNotice = nil
                        if agentPanelMode == 1 {
                            onDeviceAgent.startGoal(
                                goal: current,
                                aiService: aiService,
                                workspace: workspace,
                                runner: runner,
                                projectAgent: projectAgent,
                                sshService: sshService,
                                gitService: gitService
                            )
                        } else {
                            submitPrompt(current, images: imgs)
                        }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(!canSend ? .gray : Color(hex: palette.accent))
                    }
                    .disabled(!canSend)
                }
            }
            .padding(8)
            .background(Color(hex: palette.headerBackground))
        }
        .background(Color(hex: palette.sidebarBackground))
        .task {
            await aiService.refreshStaleModelsIfNeeded()
        }
        .onChange(of: workspace.rootURL) { _ in
            showProjectTools = false
            proposedCommand = nil
            voiceDictation.stop()
            onDeviceAgent.stop()
        }
        .onDisappear {
            voiceDictation.stop()
        }
        .sheet(isPresented: $showProjectTools) {
            ProjectAgentToolsSheet(projectAgent: projectAgent, workspace: workspace, ai: aiService,
                                   ssh: sshService, initialCommand: proposedCommand) { result in
                submitPrompt("Phân tích kết quả SSH test thực tế dưới đây, tiếp tục công việc và đề xuất sửa lỗi nếu cần. / Analyze this actual SSH test result and propose fixes if needed.\n\n" + result.evidence)
            }
        }
        .sheet(isPresented: $showConfigSheet) {
            AIProviderSettingsSheet(aiService: aiService)
        }
        .sheet(isPresented: $showSkillCreatorSheet) {
            skillCreatorSheet
        }
    }

    // MARK: - On-Device Autonomous Agent View (4-Level Permission Matrix + Live Tool Timeline)
    private func permissionColor(_ level: AgentPermissionLevel) -> Color {
        switch level {
        case .readOnly: return .blue
        case .askEveryAction: return .orange
        case .workspaceSafeAuto: return .green
        case .fullAutoGuardrailed: return .purple
        }
    }

    @ViewBuilder
    private func onDeviceAutonomousAgentView(palette: IDEColorPalette) -> some View {
        let isVN = preferences.appLanguage == .vietnamese
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // Permission Policy Summary Card
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: onDeviceAgent.permissionLevel.symbol)
                            .foregroundColor(permissionColor(onDeviceAgent.permissionLevel))
                        Text(onDeviceAgent.permissionLevel.title(isVietnamese: isVN))
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.foreground))
                        Spacer()
                        if !onDeviceAgent.steps.isEmpty && !onDeviceAgent.isRunning {
                            Button(preferences.tr("Xóa log", "Clear")) {
                                onDeviceAgent.clearLog()
                            }
                            .font(.system(size: 10, weight: .semibold))
                        }
                    }
                    Text(onDeviceAgent.permissionLevel.detail(isVietnamese: isVN))
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .padding(9)
                .background(Color(hex: palette.editorBackground))
                .cornerRadius(8)

                // Status Banner
                if let banner = onDeviceAgent.statusBanner {
                    HStack(spacing: 6) {
                        if onDeviceAgent.isRunning {
                            ProgressView().scaleEffect(0.7)
                        } else {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(Color(hex: palette.accent))
                        }
                        Text(banner)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(hex: palette.foreground))
                        Spacer()
                        Button(preferences.tr("Checkpoints", "Checkpoints")) {
                            showProjectTools = true
                        }
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(hex: palette.accent))
                    }
                    .padding(8)
                    .background(Color(hex: palette.accent).opacity(0.12))
                    .cornerRadius(7)
                }

                // Interactive Approval Request Card (blocks execution until user explicitly approves/denies)
                if let approval = onDeviceAgent.pendingApproval {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "hand.raised.fill")
                                .foregroundColor(.orange)
                            Text(preferences.tr("Yêu cầu cấp quyền thao tác", "Action Approval Required"))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.orange)
                            Spacer()
                            Text(approval.invocation.tool.rawValue)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.20))
                                .foregroundColor(.orange)
                                .cornerRadius(4)
                        }

                        Text(approval.reason)
                            .font(.system(size: 11))
                            .foregroundColor(Color(hex: palette.foreground))

                        ScrollView {
                            Text(approval.previewText)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 110)
                        .padding(7)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(6)

                        HStack(spacing: 6) {
                            Button {
                                onDeviceAgent.resolvePendingApproval(.approveOnce)
                            } label: {
                                Text(preferences.tr("Duyệt 1 lần", "Approve Once"))
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(Color.green)
                                    .foregroundColor(.black)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)

                            if approval.invocation.tool != .deleteFile {
                                Button {
                                    onDeviceAgent.resolvePendingApproval(.allowToolForSession)
                                } label: {
                                    Text(preferences.tr("Cho cả phiên", "Allow Session"))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(Color.blue.opacity(0.22))
                                        .foregroundColor(.blue)
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                onDeviceAgent.resolvePendingApproval(.deny)
                            } label: {
                                Text(preferences.tr("Từ chối", "Deny"))
                                    .font(.system(size: 11, weight: .bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.red.opacity(0.22))
                                    .foregroundColor(.red)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.55), lineWidth: 1.2))
                    .cornerRadius(9)
                }

                // Live Tool Steps Timeline
                if onDeviceAgent.steps.isEmpty && onDeviceAgent.assistantNarrative.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(preferences.tr(
                            "Giao 1 mục tiêu bên dưới — Agent sẽ tự đọc cây dự án, tìm code, đề xuất/áp dụng bản vá có Checkpoint, và chạy thử QuickJS hoặc SSH test đúng theo mức quyền bạn chọn.",
                            "Enter a goal below — the Agent will inspect files, search code, patch with automatic Checkpoints, and run local QuickJS or SSH tests strictly within your chosen permission level."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .padding(10)
                } else {
                    ForEach(onDeviceAgent.steps) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: step.tool.symbol)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(stepStatusColor(step.status))
                                Text("#\(step.stepIndex) \(step.tool.rawValue)")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(step.summary)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                                Spacer()
                                if let ms = step.durationMs {
                                    Text("\(ms)ms")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Text(step.status.rawValue)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(stepStatusColor(step.status).opacity(0.18))
                                    .foregroundColor(stepStatusColor(step.status))
                                    .cornerRadius(4)
                            }
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(5)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(8)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(7)
                    }

                    if !onDeviceAgent.assistantNarrative.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preferences.tr("Tóm tắt Agent", "Agent Summary"))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(Color(hex: palette.accent))
                            Text(onDeviceAgent.assistantNarrative)
                                .font(.system(size: 12))
                                .foregroundColor(Color(hex: palette.foreground))
                                .textSelection(.enabled)
                        }
                        .padding(9)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(8)
                    }
                }
            }
            .padding(10)
        }
    }

    private func stepStatusColor(_ status: OnDeviceAgentStepStatus) -> Color {
        switch status {
        case .awaitingApproval: return .orange
        case .running: return .cyan
        case .succeeded: return .green
        case .denied: return .yellow
        case .failed: return .red
        }
    }

    // MARK: - Trigger Popover View
    @ViewBuilder
    private func triggerAutocompleteBar(trigger: TriggerMatch, palette: IDEColorPalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                switch trigger {
                case .slash(let query, let range):
                    let systemShortcuts: [(cmd: String, title: String)] = [
                        ("/memory", preferences.tr("Mở Bộ nhớ Dự án", "Open Project Memory")),
                        ("/checkpoints", preferences.tr("Xem Checkpoints khôi phục", "Open Restore Checkpoints")),
                        ("/sshtest", preferences.tr("Mở SSH Test & VPS Agent", "Open SSH Test & VPS Agent")),
                        ("/config", preferences.tr("Cấu hình AI & Model", "Configure AI & Models")),
                        ("/model", preferences.tr("Đổi Model đang dùng", "Switch Active Model"))
                    ].filter { query.isEmpty || $0.cmd.contains(query) || $0.title.lowercased().contains(query) }
                    ForEach(systemShortcuts, id: \.cmd) { item in
                        Button {
                            promptInput.replaceSubrange(range, with: item.cmd)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.cmd)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(.cyan)
                                Text(item.title)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(7)
                        }
                    }
                    let matched = aiService.allSkills.filter {
                        query.isEmpty || $0.slashCommand.lowercased().contains(query) || $0.title.lowercased().contains(query)
                    }
                    ForEach(matched) { skill in
                        Button {
                            promptInput.replaceSubrange(range, with: "\(skill.slashCommand) ")
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(skill.slashCommand)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.title)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(7)
                        }
                    }
                    Button {
                        showSkillCreatorSheet = true
                    } label: {
                        Label(preferences.tr("Tạo Skill mới", "New Skill"), systemImage: "plus.circle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.18))
                            .foregroundColor(.orange)
                            .cornerRadius(7)
                    }

                case .mention(let query, let range):
                    let builtins = ["@active", "@selection", "@problems", "@terminal", "@git"]
                    let files = workspace.flattenFiles(in: workspace.fileTree).map { "@\(workspace.relativePath(for: $0))" }
                    let candidates = (builtins + files).filter {
                        query.isEmpty || $0.lowercased().contains(query)
                    }
                    ForEach(Array(candidates.prefix(14)), id: \.self) { item in
                        Button {
                            promptInput.replaceSubrange(range, with: "\(item) ")
                        } label: {
                            Text(item)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(builtins.contains(item) ? .cyan : Color(hex: palette.foreground))
                                .cornerRadius(7)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(hex: palette.headerBackground))
    }

    // MARK: - Custom Slash Skill Manager Sheet
    private var skillCreatorSheet: some View {
        CompatibleNavigationContainer {
            Form {
                Section(preferences.tr("Tạo '/' Skill mới cho AI Agent", "Create New '/' Agent Skill")) {
                    TextField("/command (vd: /api, /clean)", text: $newSkillCmd)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(preferences.tr("Tên ngắn gọn", "Short Title"), text: $newSkillTitle)
                    TextField(preferences.tr("Chỉ dẫn chi tiết cho AI khi gọi skill này...", "Instruction injected when calling this skill..."), text: $newSkillInstruction)
                    Button {
                        aiService.addCustomSkill(slashCommand: newSkillCmd, title: newSkillTitle, instruction: newSkillInstruction)
                        newSkillCmd = ""
                        newSkillTitle = ""
                        newSkillInstruction = ""
                    } label: {
                        Label(preferences.tr("Lưu Slash Skill", "Save Slash Skill"), systemImage: "checkmark.circle.fill")
                    }
                    .disabled(newSkillCmd.trimmingCharacters(in: .whitespaces).isEmpty || newSkillInstruction.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section(preferences.tr("Tất cả Skills (/cmd)", "Available Slash Skills")) {
                    ForEach(aiService.allSkills) { skill in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(skill.slashCommand) — \(skill.title)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.summary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if !skill.isBuiltIn {
                                Button(role: .destructive) {
                                    aiService.deleteCustomSkill(id: skill.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle(preferences.tr("Slash Skills (/)", "Agent '/' Skills"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) { showSkillCreatorSheet = false }
                }
            }
        }
    }

    // MARK: - Helpers
    private func insertAtEnd(_ token: String) {
        if !promptInput.isEmpty && !promptInput.hasSuffix(" ") && !promptInput.hasSuffix("\n") && token != "/" && token != "@" {
            promptInput += " "
        }
        promptInput += token
    }

    private func attachUIImage(_ image: UIImage) {
        guard let compressed = NativeDocumentPickerPresenter.downscaleAndCompress(image) else { return }
        pendingImages.append(AIAttachmentImage(
            jpegData: compressed.data,
            width: compressed.width,
            height: compressed.height
        ))
        attachmentNotice = nil
    }

    // MARK: - Message Bubbles & Diff Cards
    @ViewBuilder
    private func messageBubble(_ msg: AIChatMessage, palette: IDEColorPalette) -> some View {
        if msg.role == .system {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                Text(msg.text)
                    .font(.system(size: 11))
                    .textSelection(.enabled)
            }
            .foregroundColor(Color(hex: palette.gutterForeground))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(hex: palette.currentLineBackground).opacity(0.6))
            .cornerRadius(8)
        } else {
            chatBubble(msg, palette: palette)
        }
    }

    private func renderedMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    @ViewBuilder
    private func chatBubble(_ msg: AIChatMessage, palette: IDEColorPalette) -> some View {
        let pendingEditsCount = msg.proposedEdits.filter { $0.state == .pending }.count

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                if msg.role == .user {
                    Image(systemName: "person").font(.system(size: 9.5, weight: .semibold))
                } else {
                    AIProviderLogo(brand: msg.providerBrandID.flatMap(AIProviderBrand.init(rawValue:)) ?? AIProviderBrand.model(msg.modelLabel ?? ""), size: 15)
                }
                Text(msg.role == .user ? "Bạn" : "3012 Agent")
                    .font(.system(size: 10, weight: .bold))
                if let model = msg.modelLabel, msg.role == .assistant {
                    Text(model)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .lineLimit(1)
                }
                if let provider = msg.providerLabel, msg.role == .assistant {
                    Text(provider).font(.system(size: 9)).lineLimit(1)
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                Spacer()
            }
            .foregroundColor(msg.role == .user ? Color(hex: palette.accent) : .green)

            if !msg.attachedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(msg.attachedImages) { img in
                            if let uiImg = AIChatImageCache.image(for: img) {
                                Image(uiImage: uiImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }

            if msg.isStreaming && msg.text.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7)
                    Text("Đang kết nối model...")
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
            } else {
                Text(renderedMarkdown(msg.isStreaming ? msg.text + " ▍" : msg.text))
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(hex: palette.foreground))
                    .textSelection(.enabled)
            }

            if pendingEditsCount > 1 {
                HStack(spacing: 8) {
                    Button {
                        let pending = msg.proposedEdits.filter { $0.state == .pending }
                        Task { await projectAgent.apply(pending, messageID: msg.id, workspace: workspace, ai: aiService) }
                    } label: {
                        Label(preferences.tr("Accept All (\(pendingEditsCount))", "Accept All (\(pendingEditsCount))"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.85))
                            .foregroundColor(.black)
                            .cornerRadius(6)
                    }

                    Button {
                        aiService.rejectAllEdits(in: msg.id)
                    } label: {
                        Label(preferences.tr("Reject All", "Reject All"), systemImage: "xmark.circle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.red.opacity(0.18))
                            .foregroundColor(.red)
                            .cornerRadius(6)
                    }
                }
            }

            if let command = msg.proposedTestCommand {
                VStack(alignment: .leading, spacing: 5) {
                    Text(command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Duyệt SSH test / Review SSH test") {
                        proposedCommand = command
                        showProjectTools = true
                    }
                    .disabled(msg.proposedEdits.contains(where: { $0.state == .pending }) ||
                              msg.workspacePath != WorkspaceManager.canonicalPath(workspace.rootURL))
                    if msg.proposedEdits.contains(where: { $0.state == .pending }) {
                        Text("Áp dụng hoặc bỏ qua diff trước khi test / Resolve pending edits before testing").font(.caption2)
                    }
                }
            }
            if msg.pendingCodexOperationID != nil && !msg.isStreaming && msg.role == .assistant {
                Button {
                    let generationRoot = workspace.rootURL
                    Task {
                        await aiService.resumeCodexStream(messageID: msg.id) { relPath in
                            safeExistingFileReader(relPath, expectedRoot: generationRoot)
                        }
                    }
                } label: {
                    Label(preferences.tr("Tiếp tục nhận phản hồi Codex", "Resume Codex Stream"), systemImage: "arrow.clockwise.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(hex: palette.accent).opacity(0.22))
                        .foregroundColor(Color(hex: palette.accent))
                        .cornerRadius(6)
                }
                .disabled(aiService.isThinking)
            }

            ForEach(msg.proposedEdits) { edit in
                diffCard(messageID: msg.id, edit: edit, palette: palette)
            }
        }
        .padding(9)
        .background(
            msg.role == .user
                ? Color(hex: palette.accent).opacity(0.14)
                : Color(hex: palette.editorBackground)
        )
        .cornerRadius(10)
    }

    @ViewBuilder
    private func diffCard(messageID: UUID, edit: AgentProposedEdit, palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "doc.text.fill")
                    .foregroundColor(Color(hex: palette.accent))
                Text(edit.relativePath)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                Text("+\(edit.addedCount) -\(edit.removedCount)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Spacer()
                switch edit.state {
                case .applied:
                    HStack(spacing: 6) {
                        Label("Đã áp dụng", systemImage: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.green)
                        if edit.previousContent != nil || !edit.existedBeforeEdit {
                            Button {
                                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                aiService.revertAppliedEdit(
                                    messageID: messageID,
                                    editID: edit.id,
                                    restoreHandler: { edit in
                                        workspace.applyProposedAgentEdit(edit, reverting: true)
                                    }
                                )
                            } label: {
                                Text("Undo")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.22))
                                    .foregroundColor(.orange)
                                    .cornerRadius(4)
                            }
                            .disabled(projectAgent.isApplying || workspace.isApplyingAgentCheckpoint)
                        }
                    }
                case .rejected:
                    Label("Đã bỏ qua", systemImage: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                case .pending:
                    EmptyView()
                }
            }

            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(edit.diffPreviewLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(
                                line.hasPrefix("+") ? Color.green :
                                (line.hasPrefix("-") ? Color.red : Color(hex: palette.gutterForeground))
                            )
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 150)
            .background(Color.black.opacity(0.28))
            .cornerRadius(6)

            if edit.state == .pending {
                HStack(spacing: 8) {
                    Button {
                        Task { await projectAgent.apply([edit], messageID: messageID, workspace: workspace, ai: aiService) }
                    } label: {
                        Label("Accept & Save", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(0.85))
                            .foregroundColor(.black)
                            .cornerRadius(6)
                    }

                    Button {
                        aiService.markEditState(messageID: messageID, editID: edit.id, newState: .rejected)
                    } label: {
                        Label("Reject", systemImage: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.2))
                            .foregroundColor(.red)
                            .cornerRadius(6)
                    }
                }
            }
        }
        .padding(8)
        .background(Color(hex: palette.currentLineBackground))
        .cornerRadius(8)
        .disabled(projectAgent.isApplying)
    }

    private var estimatedContextChars: Int {
        let activeChars: Int = {
            guard let tab = workspace.activeTab else { return 0 }
            let rel = workspace.relativePath(for: tab.fileURL)
            return AgentContextSecretGuard.isSensitivePath(rel) ? 0 : tab.content.count
        }()
        let memCap = aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        let memChars = projectAgent.memory.context(maxCharacters: memCap).count
        let treeChars = workspace.workspaceSummaryTree().count
        let consoleChars = min(1800, runner.consoleOutput.count)
        return activeChars + memChars + treeChars + consoleChars + promptInput.count
    }

    private var estimatedContextBadge: String {
        let approxTokens = max(1, estimatedContextChars / 4)
        if approxTokens >= 1000 {
            return String(format: "~%.1fk tok", Double(approxTokens) / 1000.0)
        }
        return "~\(approxTokens) tok"
    }

    @ViewBuilder
    private func contextInspectorPanel(palette: IDEColorPalette) -> some View {
        let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let isActiveSensitive = activeRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false
        let diagCount = intelligence?.diagnostics.count ?? 0
        let gitCount = gitService?.changedFiles.count ?? 0
        let memLen = projectAgent.memory.context(maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000).count

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(preferences.tr("Ngữ cảnh sẽ gửi cho AI", "Context Inspector"), systemImage: "eye.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                Spacer()
                Text(estimatedContextBadge)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
            }
            HStack(spacing: 8) {
                Text(preferences.tr("File đang mở:", "Active:") + " \(activeRel ?? "—")")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(isActiveSensitive ? .orange : Color(hex: palette.foreground))
                    .lineLimit(1)
                if isActiveSensitive {
                    Text(preferences.tr("Đã ẩn (.env/key)", "Protected"))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.orange)
                }
            }
            Text("Memory: \(memLen) chars • @problems: \(diagCount) • @git: \(gitCount) • Secret Guard: ON")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(Color(hex: palette.gutterForeground))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(hex: palette.currentLineBackground).opacity(0.85))
    }

    private func safeExistingFileReader(_ relPath: String, expectedRoot: URL) -> String? {
        guard workspace.rootURL == expectedRoot,
              WorkspaceManager.isSafeRelativeSyncPath(relPath),
              !AgentContextSecretGuard.isSensitivePath(relPath) else { return nil }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let url = workspace.rootURL.appendingPathComponent(clean)
        let canonRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let canonTarget = WorkspaceManager.canonicalPath(url)
        guard canonTarget == canonRoot || canonTarget.hasPrefix(canonRoot + "/") else { return nil }
        if let tab = workspace.openTabs.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            return tab.isReadOnlyLargeFile ? nil : tab.content
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: 256 * 1024)
    }

    private func submitPrompt(_ text: String, images: [AIAttachmentImage] = []) {
        if images.isEmpty, ["/config", "/model"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            showConfigSheet = true
            return
        }
        let localCommand = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if images.isEmpty, ["/memory", "/checkpoints", "/sshtest"].contains(localCommand.lowercased()) {
            proposedCommand = nil
            showProjectTools = true
            return
        }
        let generationRoot = workspace.rootURL
        let activePath = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let activeCode: String? = {
            guard let tab = workspace.activeTab, !tab.isReadOnlyLargeFile else { return nil }
            if let activePath, AgentContextSecretGuard.isSensitivePath(activePath) { return nil }
            return tab.content
        }()
        let snippet = workspace.selectedSnippetInActiveTab()
        let tree = workspace.workspaceSummaryTree()
        let lastOut = runner.consoleOutput

        let diagText: String = {
            guard let intel = intelligence, !intel.diagnostics.isEmpty else { return "" }
            return intel.diagnostics.prefix(20).map { "Line \($0.line) [\($0.severity)]: \($0.message)" }.joined(separator: "\n")
        }()

        let gitText: String = {
            guard let git = gitService, !git.changedFiles.isEmpty else { return "" }
            return "Branch: \(git.currentBranch)\n" + git.changedFiles.prefix(15).map { "[\($0.statusBadge)] \($0.relativePath) (+\($0.addedLines)/-\($0.removedLines))" }.joined(separator: "\n")
        }()

        Task {
            await projectAgent.activate(generationRoot)
            guard workspace.rootURL == generationRoot else { return }
            await projectAgent.record("request", text, project: generationRoot)
            await aiService.sendPrompt(
                userPrompt: text,
                workspaceTree: tree,
                activeFilePath: activePath,
                activeFileContent: activeCode,
                selectedSnippet: snippet,
                lastConsoleOutput: lastOut,
                attachedImages: images,
                diagnosticsSummary: diagText,
                gitDiffSummary: gitText,
                workspaceRootPath: WorkspaceManager.canonicalPath(generationRoot),
                projectMemoryContext: projectAgent.memory.context(maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000),
                existingFileReader: { relPath in
                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                }
            )
            if workspace.rootURL == generationRoot, let reply = aiService.messages.last, reply.role == .assistant, !reply.isStreaming {
                let paths = reply.proposedEdits.map(\.relativePath).joined(separator: ", ")
                await projectAgent.record("agent response", String(reply.text.prefix(1800)) + "\nProposed files: " + paths, project: generationRoot)
            }
        }
    }
}
