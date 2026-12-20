import Foundation
import SwiftUI
import UIKit

struct AIProviderProfileEditor: View {
    @ObservedObject var aiService: AIAgentService
    let profileID: UUID

    enum ProfileEditorSheet: String, Identifiable {
        case curlImport
        case customPostInspector

        var id: String { rawValue }
    }

    @Environment(\.dismiss) var dismiss
    @State var draftProfile: AIProviderProfile? = nil
    @State var apiKeyInput: String = ""
    @State private var loadedAPIKeySnapshot: String = ""
    @State private var hasLoadedKey: Bool = false
    @State private var keySaveTask: Task<Void, Never>? = nil
    @State private var keySaveGeneration: UInt64 = 0
    @State private var profileSaveTask: Task<Void, Never>? = nil
    @State private var profileSaveGeneration: UInt64 = 0
    @State var revealKey: Bool = false
    @StateObject var modelList = ProviderModelListViewModel()
    @State var activeSheet: ProfileEditorSheet? = nil
    @State private var activeCodexAlert: CodexAccountAlert? = nil
    @State var isRunningCodexAction: Bool = false
    @State var curlImportText: String = ""
    @State var curlImportAutoPlaceholders: Bool = true
    @State var curlImportError: String? = nil
    @State var templateNotice: String? = nil

    let templateTokens: [String] = [
        "{{model}}",
        "{{messages}}",
        "{{responses_input}}",
        "{{gemini_contents}}",
        "{{prompt}}",
        "{{system}}",
        "{{stream}}",
        "{{api_key}}"
    ]

    var editableManualFormats: [AIAPIFormat] {
        AIAPIFormat.allCases.filter {
            ![.appleOnDevice, .codexAccount, .chatgptLocalOAuth, .githubCopilot].contains($0)
        }
    }

    var body: some View {
        Form {
            if let binding = profileBinding {
                let format = binding.wrappedValue.format
                if format == .codexAccount {
                    CodexAccountSection(
                        ai: aiService,
                        service: aiService.codexAccount,
                        profileID: profileID,
                        externalBusy: isRunningCodexAction,
                        onRequestAlert: { codexAlert in
                            activeCodexAlert = codexAlert
                        }
                    )
                    Section(L10n.tr("Model Codex", "Codex model")) {
                        TextField(L10n.tr("Tên hiển thị", "Display name"), text: binding.name)
                        if binding.wrappedValue.cachedModels.isEmpty {
                            Text(L10n.tr("Chưa tải được danh sách model Codex. Hãy kết nối SSH và bấm Cập nhật model.", "No Codex models loaded yet. Connect SSH and tap Refresh."))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            Picker(L10n.tr("Model", "Model"), selection: binding.fixedModelID) {
                                ForEach(binding.wrappedValue.cachedModels, id: \.id) { model in
                                    Text(model.displayName).tag(model.id)
                                }
                            }
                        }
                        Button(L10n.tr("Cập nhật model theo tài khoản", "Update models for this account")) {
                            Task { await aiService.refreshModels(for: profileID) }
                        }
                        .disabled(aiService.isRefreshing(profileID))
                    }
                    accountProfileActionSection
                } else if format == .chatgptLocalOAuth || format == .githubCopilot {
                    localManagedAccountEditor(binding)
                } else {
                    editorContent(binding)
                }
            } else {
                Text(L10n.tr("Cấu hình này đã bị xoá.", "This profile was deleted."))
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle(draftProfile?.name ?? aiService.profile(id: profileID)?.name ?? L10n.tr("Cấu hình", "Configuration"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let profile = aiService.profile(id: profileID) {
                draftProfile = profile
                // Load ONLY this profile's dedicated Keychain entry (never copy/pin GitHubAccountService live token!).
                hasLoadedKey = false
                let loadedKey = KeychainVault.loadString(forKey: profile.keychainAccount) ?? ""
                loadedAPIKeySnapshot = loadedKey
                apiKeyInput = loadedKey
                hasLoadedKey = true
            }
        }
        .onDisappear {
            flushPendingSaves()
        }
        .onChange(of: apiKeyInput) { newValue in
            guard hasLoadedKey else { return }
            if newValue == loadedAPIKeySnapshot {
                keySaveGeneration &+= 1
                keySaveTask?.cancel()
                keySaveTask = nil
                return
            }
            scheduleKeySave(newValue)
        }
        .onChange(of: aiService.profile(id: profileID)?.lastModelRefresh) { _ in
            syncRefreshedModelMetadata()
        }
        .onChange(of: aiService.profile(id: profileID)?.cachedModels.count) { _ in
            syncRefreshedModelMetadata()
        }
        .onChange(of: aiService.profile(id: profileID)?.fixedModelID) { newFixed in
            guard let newFixed, var current = draftProfile,
                  profileSaveTask == nil,
                  current.fixedModelID != newFixed else { return }
            current.fixedModelID = newFixed
            if let serviceMode = aiService.profile(id: profileID)?.selectionMode {
                current.selectionMode = serviceMode
            }
            draftProfile = current
        }
        .onChange(of: aiService.profile(id: profileID)?.selectionMode) { newMode in
            guard let newMode, var current = draftProfile,
                  profileSaveTask == nil,
                  current.selectionMode != newMode else { return }
            current.selectionMode = newMode
            draftProfile = current
        }
        .onChange(of: activeSheet) { newSheet in
            if newSheet != .curlImport {
                curlImportText = ""
                curlImportError = nil
            }
        }
        .task {
            guard let profile = aiService.profile(id: profileID),
                  shouldAutoRefreshModels(profile) else { return }
            await aiService.refreshModels(for: profileID, announceChanges: false)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .curlImport:
                curlImportModal
            case .customPostInspector:
                if let rawProfile = aiService.profile(id: profileID) {
                    let hydrated = aiService.hydratedProfile(rawProfile)
                    let cfg = hydrated.customPostConfig ?? AICustomPostConfig(endpointURL: hydrated.baseURL)
                    AICustomPostInspectorSheet(
                        config: cfg,
                        apiKey: apiKeyInput,
                        model: hydrated.resolvedModelID,
                        temperature: hydrated.useCustomTemperature ? hydrated.temperature : nil,
                        maxOutputTokens: hydrated.maxOutputTokens,
                        autoRunOnAppear: true
                    )
                }
            }
        }
        .alert(
            activeCodexAlert?.title ?? "",
            isPresented: Binding(
                get: { activeCodexAlert != nil },
                set: { if !$0 { activeCodexAlert = nil } }
            ),
            presenting: activeCodexAlert
        ) { codexAlert in
            CodexAccountAlertHelper.actions(
                for: codexAlert,
                ai: aiService,
                service: aiService.codexAccount,
                onBusyChanged: { busy in
                    isRunningCodexAction = busy
                }
            )
        } message: { codexAlert in
            Text(codexAlert.message(hostLabel: aiService.codexAccount.hostLabel))
        }
    }

    private func shouldAutoRefreshModels(_ profile: AIProviderProfile) -> Bool {
        guard profile.cachedModels.isEmpty,
              profile.format != .customPost,
              profile.format != .appleOnDevice,
              profile.format != .codexAccount else {
            return false
        }
        let cleanBase = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if profile.format != .chatgptLocalOAuth && profile.format != .githubCopilot {
            if cleanBase.isEmpty || cleanBase == "https://" || cleanBase == "http://"
                || cleanBase.contains("api.example.com")
                || cleanBase.contains("192.168.1.10") {
                return false
            }
        }
        return aiService.isProfileReadyForRequest(profile)
    }

    private func syncRefreshedModelMetadata() {
        guard let live = aiService.profile(id: profileID) else { return }
        if var current = draftProfile {
            current.cachedModels = live.cachedModels
            current.lastModelRefresh = live.lastModelRefresh
            current.fixedModelID = live.fixedModelID
            current.selectionMode = live.selectionMode
            draftProfile = current
        } else {
            draftProfile = live
        }
    }

    private func scheduleKeySave(_ value: String) {
        keySaveTask?.cancel()
        keySaveGeneration &+= 1
        let generation = keySaveGeneration
        keySaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard !Task.isCancelled, self.keySaveGeneration == generation else { return }
            aiService.setAPIKey(value, for: profileID)
            self.loadedAPIKeySnapshot = value
            if self.keySaveGeneration == generation {
                self.keySaveTask = nil
            }
        }
    }

    private func scheduleProfileSave(_ updated: AIProviderProfile) {
        draftProfile = updated
        profileSaveTask?.cancel()
        profileSaveGeneration &+= 1
        let generation = profileSaveGeneration
        profileSaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard !Task.isCancelled, self.profileSaveGeneration == generation else { return }
            aiService.updateProfile(updated)
            if self.profileSaveGeneration == generation {
                self.profileSaveTask = nil
            }
        }
    }

    func commitProfileImmediately(_ updated: AIProviderProfile) {
        profileSaveGeneration &+= 1
        profileSaveTask?.cancel()
        profileSaveTask = nil
        draftProfile = updated
        aiService.updateProfile(updated)
    }

    func flushPendingSaves() {
        if keySaveTask != nil {
            keySaveGeneration &+= 1
            keySaveTask?.cancel()
            keySaveTask = nil
            if hasLoadedKey && apiKeyInput != loadedAPIKeySnapshot {
                aiService.setAPIKey(apiKeyInput, for: profileID)
                loadedAPIKeySnapshot = apiKeyInput
            }
        }
        if profileSaveTask != nil {
            profileSaveGeneration &+= 1
            profileSaveTask?.cancel()
            profileSaveTask = nil
            if let draft = draftProfile {
                aiService.updateProfile(draft)
            }
        }
    }

    /// Debounced binding over local draft state so typing in text fields never hammers disk/Keychain,
    /// while background model refreshes merge cleanly via `syncRefreshedModelMetadata()`.
    private var profileBinding: Binding<AIProviderProfile>? {
        guard let fallback = draftProfile ?? aiService.profile(id: profileID) else { return nil }
        return Binding(
            get: { draftProfile ?? aiService.profile(id: profileID) ?? fallback },
            set: { scheduleProfileSave($0) }
        )
    }

    @ViewBuilder
    var accountProfileActionSection: some View {
        Section {
            IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                flushPendingSaves()
                aiService.setActiveProfile(profileID)
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                    Text(L10n.tr("Dùng cấu hình này", "Use this profile"))
                }
            }
            .padding(.vertical, 2)

            IDEActionButton(prominence: .destructive, tint: .red, fullWidth: true, compact: true) {
                keySaveGeneration &+= 1
                profileSaveGeneration &+= 1
                keySaveTask?.cancel()
                keySaveTask = nil
                profileSaveTask?.cancel()
                profileSaveTask = nil
                aiService.deleteProfile(id: profileID)
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                    Text(L10n.tr("Xoá cấu hình", "Delete profile"))
                }
            }
        }
    }
}
