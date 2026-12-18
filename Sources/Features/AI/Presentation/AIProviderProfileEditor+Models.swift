import Foundation
import SwiftUI
import UIKit

extension AIProviderProfileEditor {
    @ViewBuilder
    func modelManagementSections(_ p: Binding<AIProviderProfile>, profile: AIProviderProfile) -> some View {
        Section {
            modelControlsOnly(p, profile: profile)
        } header: {
            Text("Model")
        } footer: {
            Text("Mới nhất: 3012 tự tải danh sách model trực tiếp từ nhà cung cấp (mỗi 6 giờ hoặc khi bạn bấm kiểm tra) và luôn dùng model mới nhất — khi nhà cung cấp ra model mới, app tự chuyển sang mà không cần cập nhật app. Cố định: luôn dùng đúng model bạn chọn.")
        }

        Section {
            TextField("Tìm model...", text: $modelList.modelSearch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            TextField("Hoặc nhập tay model ID", text: manualModelBinding(p))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(size: 13, design: .monospaced))

            Toggle("Hiện cả model không phải chat", isOn: $modelList.showAllModels)

            let models = modelList.visibleModels(profile)
            if models.isEmpty {
                Text(profile.cachedModels.isEmpty ? "Chưa có danh sách — nhập API Key rồi bấm kiểm tra model." : "Không có model nào khớp bộ lọc.")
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
                            Text("Auto")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                        }
                    }
                }
            }
        } header: {
            Text("Danh sách model từ nhà cung cấp")
        } footer: {
            Text("Sắp xếp từ mới nhất đến cũ nhất. Chạm một model để cố định dùng model đó.")
        }
    }

    @ViewBuilder
    func modelControlsOnly(_ p: Binding<AIProviderProfile>, profile: AIProviderProfile) -> some View {
        Picker("Chế độ", selection: p.selectionMode) {
            ForEach(AIModelSelectionMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)

        HStack {
            Text("Đang dùng")
            Spacer()
            Text(profile.resolvedModelID.isEmpty ? "chưa chọn" : profile.resolvedModelID)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(profile.resolvedModelID.isEmpty ? .orange : .green)
                .lineLimit(1)
                .truncationMode(.middle)
        }

        TextField("Lọc model (vd: claude, gpt, openai/)", text: p.modelFilter)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.system(size: 13, design: .monospaced))

        Button {
            flushPendingSaves()
            Task { await aiService.refreshModels(for: profileID) }
        } label: {
            HStack {
                Label("Kiểm tra & tải model mới nhất", systemImage: "arrow.clockwise")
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
            Text("Cập nhật lần cuối: \(date.formatted(date: .abbreviated, time: .shortened))")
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
                    Text("Dán lệnh cURL hoặc Raw HTTP POST")
                } footer: {
                    Text("Hỗ trợ lệnh curl (-X POST, -H, -d, --data-raw) hoặc Raw HTTP captured request (POST /v1/... HTTP/1.1 + Headers + JSON Body).")
                }

                Section {
                    Toggle("Tự gắn {{model}}, {{messages}}, {{stream}}...", isOn: $curlImportAutoPlaceholders)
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
                            Text("Phân tích & Áp dụng Request")
                        }
                    }
                    .disabled(curlImportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Import cURL / Raw HTTP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") {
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
            curlImportError = "Không đọc được lệnh curl hoặc raw HTTP POST. Kiểm tra lại cú pháp và thử dán lại."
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
        templateNotice = "Đã import request từ \(parsed.config.endpointURL)"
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
