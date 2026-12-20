import Foundation
import SwiftUI
import UIKit

extension AIProviderProfileEditor {
    @ViewBuilder
    func customPostSections(_ p: Binding<AIProviderProfile>) -> some View {
        let cfg = customPostConfigBinding(p)

        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("URL điểm cuối (POST)", "Endpoint URL (POST)"))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                TextField("https://api.example.com/v1/chat/completions", text: cfg.endpointURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 12.5, design: .monospaced))
            }
            .padding(.vertical, 2)

            HStack(spacing: 8) {
                IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                    curlImportError = nil
                    activeSheet = .curlImport
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.doc")
                        Text(L10n.tr("Nhập cURL / HTTP", "Import cURL / HTTP"))
                    }
                }

                IDEActionButton(prominence: .prominent, tint: .green, fullWidth: true, compact: true) {
                    flushPendingSaves()
                    activeSheet = .customPostInspector
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                        Text(L10n.tr("Thử và kiểm tra", "Test & Inspect"))
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text(L10n.tr("Điểm cuối POST tùy chỉnh", "Custom POST Endpoint"))
        } footer: {
            Text(L10n.tr("Tự cấu hình trực tiếp request POST của bạn (URL, Header, Body JSON). 3012 chỉ gửi đúng thông tin bạn cấu hình và dùng User-Agent trung thực, không giả mạo ứng dụng khác.", "Configure the POST request URL, headers and JSON body. 3012 sends only the configured data and identifies itself honestly in the User-Agent header."))
        }

        Section {
            ForEach(cfg.wrappedValue.headers) { header in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Toggle("", isOn: headerBoolBinding(cfg, id: header.id, keyPath: \.isEnabled))
                            .labelsHidden()
                        TextField(L10n.tr("Header Name (vd: Authorization)", "Header name (e.g. Authorization)"), text: headerStringBinding(cfg, id: header.id, keyPath: \.key))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button {
                            var copy = cfg.wrappedValue
                            if let idx = copy.headers.firstIndex(where: { $0.id == header.id }) {
                                copy.headers[idx].isSecret.toggle()
                                cfg.wrappedValue = copy
                            }
                        } label: {
                            Image(systemName: header.isSecret ? "lock.fill" : "lock.open")
                                .font(.system(size: 13))
                                .foregroundColor(header.isSecret ? .green : .secondary)
                        }
                        .buttonStyle(.borderless)
                        Button(role: .destructive) {
                            var copy = cfg.wrappedValue
                            copy.headers.removeAll { $0.id == header.id }
                            cfg.wrappedValue = copy
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13))
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.borderless)
                    }

                    if header.isSecret {
                        SecureField(L10n.tr("Secret Value (lưu trong Keychain)", "Secret value (stored in Keychain)"), text: headerStringBinding(cfg, id: header.id, keyPath: \.value))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } else {
                        TextField(L10n.tr("Value (hỗ trợ {{api_key}})", "Value (supports {{api_key}})"), text: headerStringBinding(cfg, id: header.id, keyPath: \.value))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .padding(.vertical, 3)
            }

            HStack(spacing: 8) {
                IDEPillButton(prominence: .secondary, tint: .blue) {
                    var copy = cfg.wrappedValue
                    copy.headers.append(AICustomHeaderItem(key: "X-Custom-Header", value: "", isSecret: false, isEnabled: true))
                    cfg.wrappedValue = copy
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                        Text(L10n.tr("Thêm Header", "Add header"))
                    }
                }

                Spacer()

                if cfg.wrappedValue.headers.contains(where: { $0.isSecret }) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield")
                        Text(L10n.tr("Secret lưu Keychain", "Store secret in Keychain"))
                    }
                    .font(.caption2)
                    .foregroundColor(.green)
                }
            }
        } header: {
            Text(L10n.tr("Headers HTTP", "HTTP headers"))
        }

        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    IDEPillButton(prominence: .prominent, tint: .blue) {
                        var copy = cfg.wrappedValue
                        var detected = ""
                        copy.bodyTemplate = AICurlAndRawRequestParser.injectTemplatePlaceholders(
                            in: copy.bodyTemplate,
                            detectedModel: &detected
                        )
                        if !detected.isEmpty && copy.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            copy.defaultModel = detected
                        }
                        cfg.wrappedValue = copy
                        if !detected.isEmpty && p.wrappedValue.fixedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            var updated = p.wrappedValue
                            updated.fixedModelID = detected
                            updated.selectionMode = .fixed
                            p.wrappedValue = updated
                        }
                        templateNotice = L10n.tr("Đã tự gắn biến {{...}} vào JSON Body.", "Variables {{...}} were added to the JSON body.")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "curlybraces")
                            Text(L10n.tr("Tự gắn biến {{...}}", "Insert variables {{...}}"))
                        }
                    }

                    ForEach(templateTokens, id: \.self) { token in
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = token
                            templateNotice = L10n.tr("Đã copy \(token) — chạm vào Body để dán.", "Copied {0}. Tap the body to paste.", values: ["\(token)"])
                        } label: {
                            Text(token)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if let notice = templateNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundColor(.green)
            }

            TextEditor(text: cfg.bodyTemplate)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 160)
                .padding(4)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                )

            HStack {
                IDEPillButton(prominence: .secondary, tint: .secondary) {
                    var copy = cfg.wrappedValue
                    copy.bodyTemplate = AICustomPostConfig.defaultBodyTemplate
                    cfg.wrappedValue = copy
                    templateNotice = L10n.tr("Đã khôi phục Body JSON mặc định.", "Restored the default JSON body.")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                        Text(L10n.tr("Mẫu mặc định", "Default template"))
                    }
                }
                Spacer()
            }
        } header: {
            Text(L10n.tr("Body JSON Template", "JSON body template"))
        } footer: {
            Text(L10n.tr("Chạm 'Tự gắn biến' để tự đổi model/messages/input/contents/stream thành placeholder động, hoặc chạm từng biến để copy.", "Use automatic variables to replace model/messages/input/contents/stream with placeholders, or tap a variable to copy it."))
        }

        Section {
            TextField(L10n.tr("Model ID mặc định (khi trống)", "Default model ID when empty"), text: manualModelBinding(p))
                .font(.system(size: 13, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            TextField(L10n.tr("Default Model fallback", "Fallback model"), text: cfg.defaultModel)
                .font(.system(size: 12.5, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            Toggle(L10n.tr("Server-Sent Events (SSE Streaming)", "Server-sent events (SSE)"), isOn: cfg.useSSEResponse)
            Toggle(L10n.tr("Cho phép gửi dù chưa điền Model ID", "Allow sending without a model ID"), isOn: cfg.allowEmptyModel)

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("Đường dẫn phần dữ liệu mới khi truyền liên tục", "Stream Delta Path"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("choices.0.delta.content", text: cfg.streamDeltaPath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("Đường dẫn dự phòng", "Fallback Delta Path"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("delta", text: cfg.streamEventTextFallback)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("Đường dẫn phản hồi thông thường", "Non-stream Response Path"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("choices.0.message.content", text: cfg.responsePath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        } header: {
            Text(L10n.tr("Phân tích Response & Streaming", "Response and streaming"))
        } footer: {
            Text(L10n.tr("Đường dẫn dot-path ngăn cách bằng dấu chấm, ví dụ: choices.0.delta.content, output_text, candidates.0.content.parts.0.text, hoặc content.0.text.", "Separate path components with dots. Examples: choices.0.delta.content, output_text, candidates.0.content.parts.0.text, content.0.text."))
        }
    }
}
