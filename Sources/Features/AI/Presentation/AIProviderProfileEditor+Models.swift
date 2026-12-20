import Foundation
import SwiftUI
import UIKit

extension AIProviderProfileEditor {
    @ViewBuilder
    func modelManagementSections(_ p: Binding<AIProviderProfile>, profile: AIProviderProfile) -> some View {
        Section {
            modelControlsOnly(p, profile: profile)
        } header: {
            Text(L10n.tr("Model", "Model"))
        } footer: {
            Text(L10n.tr("Mới nhất: 3012 tự tải danh sách model trực tiếp từ nhà cung cấp (mỗi 6 giờ hoặc khi bạn bấm kiểm tra) và luôn dùng model mới nhất — khi nhà cung cấp ra model mới, app tự chuyển sang mà không cần cập nhật app. Cố định: luôn dùng đúng model bạn chọn.", "Latest checks the provider every six hours or on request and automatically switches to the newest model. Fixed keeps your selected model."))
        }

        Section {
            TextField(L10n.tr("Tìm model...", "Search models…"), text: $modelList.modelSearch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            TextField(L10n.tr("Hoặc nhập tay model ID", "Or enter a model ID"), text: manualModelBinding(p))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(size: 13, design: .monospaced))

            Toggle(L10n.tr("Hiện cả model không phải chat", "Include non-chat models"), isOn: $modelList.showAllModels)

            let models = modelList.visibleModels(profile)
            if models.isEmpty {
                Text(profile.cachedModels.isEmpty ? L10n.tr("Chưa có danh sách — nhập API Key rồi bấm kiểm tra model.", "Enter an API key and check for models.") : L10n.tr("Không có model nào khớp bộ lọc.", "No models match the filter."))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(models.prefix(200)) { model in
                Button {
                    var updated = p.wrappedValue
                    updated.selectionMode = .fixed
                    updated.fixedModelID = model.id
                    commitProfileImmediately(updated)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.id)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundColor(.primary)
                            if model.displayName != model.id || model.contextWindow != nil {
                                Text(modelSubtitle(model))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if profile.selectionMode == .fixed && profile.fixedModelID == model.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(.green)
                        } else if profile.selectionMode != .fixed && profile.resolvedModelID == model.id {
                            Text(L10n.tr("Tự động", "Auto"))
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                        }
                    }
                }
            }
        } header: {
            Text(L10n.tr("Danh sách model từ nhà cung cấp", "Provider models"))
        } footer: {
            Text(L10n.tr("Sắp xếp từ mới nhất đến cũ nhất. Chạm một model để cố định dùng model đó.", "Newest first. Tap a model to keep using it."))
        }
    }

    @ViewBuilder
    func modelControlsOnly(_ p: Binding<AIProviderProfile>, profile: AIProviderProfile) -> some View {
        Picker(L10n.tr("Chế độ", "Mode"), selection: p.selectionMode) {
            ForEach(AIModelSelectionMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.menu)

        HStack {
            Text(L10n.tr("Đang dùng", "In use"))
            Spacer()
            Text(profile.resolvedModelID.isEmpty ? L10n.tr("chưa chọn", "Not selected") : profile.resolvedModelID)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(profile.resolvedModelID.isEmpty ? .orange : .green)
                .lineLimit(1)
                .truncationMode(.middle)
        }

        TextField(L10n.tr("Lọc model (vd: claude, gpt, openai/)", "Filter models (e.g. claude, gpt, openai/)"), text: p.modelFilter)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.system(size: 13, design: .monospaced))

        Button {
            flushPendingSaves()
            Task { await aiService.refreshModels(for: profileID) }
        } label: {
            HStack {
                Label(L10n.tr("Kiểm tra & tải model mới nhất", "Check for new models"), systemImage: "arrow.clockwise")
                Spacer()
                if aiService.isRefreshing(profileID) {
                    ProgressView()
                }
            }
        }
        .disabled(aiService.isRefreshing(profileID))

        if let message = aiService.lastRefreshMessage[profileID] {
            Text(message)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        if let date = profile.lastModelRefresh {
            Text(L10n.tr("Cập nhật lần cuối: \(date.formatted(date: .abbreviated, time: .shortened))", "Last updated: {0}", values: ["\(date.formatted(date: .abbreviated, time: .shortened))"]))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    var curlImportModal: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    TextEditor(text: $curlImportText)
                        .font(.system(size: 12, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 220)
                } header: {
                    Text(L10n.tr("Dán lệnh cURL hoặc Raw HTTP POST", "Paste cURL or raw HTTP POST"))
                } footer: {
                    Text(L10n.tr("Hỗ trợ lệnh curl (-X POST, -H, -d, --data-raw) hoặc Raw HTTP captured request (POST /v1/... HTTP/1.1 + Headers + JSON Body).", "Supports curl (-X POST, -H, -d, --data-raw) and raw HTTP requests (POST /v1/... HTTP/1.1, headers and JSON body)."))
                }

                Section {
                    Toggle(L10n.tr("Tự gắn {{model}}, {{messages}}, {{stream}}...", "Insert {{model}}, {{messages}}, {{stream}}…"), isOn: $curlImportAutoPlaceholders)
                }

                if let err = curlImportError {
                    Section {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        applyCurlImport()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "curlybraces")
                            Text(L10n.tr("Phân tích & Áp dụng Request", "Analyze and apply request"))
                        }
                    }
                    .disabled(curlImportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(L10n.tr("Import cURL / Raw HTTP", "Import cURL or raw HTTP"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Huỷ", "Cancel")) {
                        curlImportText = ""
                        curlImportError = nil
                        activeSheet = nil
                    }
                }
            }
        }
    }

    private func applyCurlImport() {
        guard let parsed = AICurlAndRawRequestParser.parse(curlImportText, injectPlaceholders: curlImportAutoPlaceholders) else {
            curlImportError = L10n.tr("Không đọc được lệnh curl hoặc raw HTTP POST. Kiểm tra lại cú pháp và thử dán lại.", "Invalid curl command or raw HTTP POST. Check the syntax and try again.")
            return
        }
        guard var current = draftProfile ?? aiService.profile(id: profileID) else {
            curlImportText = ""
            activeSheet = nil
            return
        }
        current.format = .customPost
        current.customPostConfig = parsed.config
        current.baseURL = parsed.config.endpointURL
        if !parsed.detectedModel.isEmpty {
            current.fixedModelID = parsed.detectedModel
            current.selectionMode = .fixed
        }
        commitProfileImmediately(current)
        curlImportText = ""
        curlImportError = nil
        templateNotice = L10n.tr("Đã import request từ \(parsed.config.endpointURL)", "Imported request from {0}", values: ["\(parsed.config.endpointURL)"])
        activeSheet = nil
    }

    func manualModelBinding(_ p: Binding<AIProviderProfile>) -> Binding<String> {
        Binding(
            get: { p.wrappedValue.fixedModelID },
            set: { newValue in
                var updated = p.wrappedValue
                updated.fixedModelID = newValue
                if !newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                    updated.selectionMode = .fixed
                }
                p.wrappedValue = updated
            }
        )
    }

    private func modelSubtitle(_ model: AIModelInfo) -> String {
        var parts: [String] = []
        if model.displayName != model.id { parts.append(model.displayName) }
        if let ctx = model.contextWindow { parts.append("\(ctx / 1000)K context") }
        if let date = model.createdAt { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " • ")
    }
}
