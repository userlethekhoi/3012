import Foundation
import SwiftUI
import UIKit

extension AIProviderProfileEditor {
    @ViewBuilder
    func editorContent(_ p: Binding<AIProviderProfile>) -> some View {
        let profile = p.wrappedValue
        let isApple = profile.format == .appleOnDevice
        let isCustomPost = profile.format == .customPost

        Section(L10n.tr("Kết nối", "Connection")) {
            TextField(L10n.tr("Tên hiển thị", "Display name"), text: p.name)
            Picker(L10n.tr("Logo hiển thị / Provider logo", "Provider logo"), selection: p.brandID) {
                Text(L10n.tr("Tự động / Automatic", "Automatic")).tag(nil as String?)
                ForEach(AIProviderBrand.allCases, id: \.rawValue) { brand in
                    HStack { AIProviderLogo(brand: brand); Text(brand.displayName) }.tag(Optional(brand.rawValue))
                }
            }
            Text(L10n.tr("Logo chỉ nhận diện kết nối bạn cấu hình. Giao thức, quyền tài khoản và nơi xử lý vẫn theo cấu hình bên dưới.", "The logo identifies the connection. Protocol, permissions and processing location depend on the settings below.")).font(.caption).foregroundColor(.secondary)

            if isApple {
                let status = AIProviderClient.appleOnDeviceStatus()
                Label(status.detail, systemImage: status.available ? "checkmark.seal" : "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundColor(status.available ? .green : .orange)
            } else {
                if !isCustomPost {
                    TextField(L10n.tr("URL gốc", "Base URL"), text: p.baseURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(size: 13, design: .monospaced))
                }

                Picker(L10n.tr("Định dạng API", "API format"), selection: formatBinding(p)) {
                    ForEach(editableManualFormats) { format in
                        Text(format.displayName).tag(format)
                    }
                }

                HStack {
                    Group {
                        if revealKey {
                            TextField(
                                isCustomPost ? L10n.tr("API Key (biến {{api_key}}, tùy chọn)", "API key (optional variable {{api_key}})") : (profile.requiresAPIKey ? L10n.tr("Khóa API", "API Key") : L10n.tr("API Key (không bắt buộc)", "API key (optional)")),
                                text: $apiKeyInput
                            )
                        } else {
                            SecureField(
                                isCustomPost ? L10n.tr("API Key (biến {{api_key}}, tùy chọn)", "API key (optional variable {{api_key}})") : (profile.requiresAPIKey ? L10n.tr("Khóa API", "API Key") : L10n.tr("API Key (không bắt buộc)", "API key (optional)")),
                                text: $apiKeyInput
                            )
                        }
                    }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 13, design: .monospaced))

                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                }

                if profile.presetID == "github_models" && apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.tr(
                        "Đang tự dùng GitHub Token từ tài khoản GitHub đang đăng nhập trong 3012 (chỉ nhập ở trên nếu muốn ghi đè PAT riêng).",
                        "Automatically reusing your active 3012 GitHub account token (enter a PAT above only to override)."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                } else if (profile.presetID == "builtin_free_ai" || profile.presetID == "ai_horde_free" || profile.allowKeylessAccess)
                            && apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.tr(
                        "Không cần API Key — cấu hình này sẵn dùng ngay lập tức (chỉ nhập key nếu bạn muốn dùng key riêng).",
                        "No API key required — ready to use immediately (enter a key only if you want to override)."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            }
        }

        if isCustomPost {
            customPostSections(p)
        }

        if !isApple && !isCustomPost {
            modelManagementSections(p, profile: profile)
        }

        if !isApple {
            if isCustomPost {
                Section {
                    DisclosureGroup(L10n.tr("Tuỳ chọn lấy danh sách model (/models)", "Model list options (/models)")) {
                        modelControlsOnly(p, profile: profile)
                    }
                }
            }

            Section(L10n.tr("Nâng cao", "Advanced")) {
                if profile.format == .anthropic {
                    Toggle(isOn: p.enablePromptCaching) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Anthropic Prompt Caching", "Anthropic Prompt Caching"))
                            Text(L10n.tr("Tự gắn cache_control cho ngữ cảnh project, giảm đến 90% phí input token.", "Caches system/project context with ephemeral cache_control, cutting repeat input token cost up to 90%."))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Toggle(L10n.tr("Tuỳ chỉnh temperature", "Custom temperature"), isOn: p.useCustomTemperature)
                if profile.useCustomTemperature {
                    HStack {
                        Slider(value: p.temperature, in: 0...2, step: 0.1)
                        Text(String(format: "%.1f", profile.temperature))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 32)
                    }
                }
                Stepper("Max output tokens: \(profile.maxOutputTokens)", value: p.maxOutputTokens, in: 1024...128_000, step: 1024)
            }
        }

        accountProfileActionSection
    }
}
