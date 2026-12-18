import Foundation
import SwiftUI
import UIKit

extension AIProviderProfileEditor {
    @ViewBuilder
    func customPostSections(_ p: Binding<AIProviderProfile>) -> some View {
        let cfg = customPostConfigBinding(p)

        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Endpoint URL (POST)")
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
                        Text("Import cURL / HTTP")
                    }
                }

                IDEActionButton(prominence: .prominent, tint: .green, fullWidth: true, compact: true) {
                    flushPendingSaves()
                    activeSheet = .customPostInspector
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                        Text("Test & Inspect")
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Custom POST Endpoint")
        } footer: {
            Text("Tự cấu hình trực tiếp request POST của bạn (URL, Header, Body JSON). 3012 chỉ gửi đúng thông tin bạn cấu hình và dùng User-Agent trung thực, không giả mạo ứng dụng khác.")
        }

        Section {
            ForEach(cfg.wrappedValue.headers) { header in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Toggle("", isOn: headerBoolBinding(cfg, id: header.id, keyPath: \.isEnabled))
                            .labelsHidden()
                        TextField("Header Name (vd: Authorization)", text: headerStringBinding(cfg, id: header.id, keyPath: \.key))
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
                        SecureField("Secret Value (lưu trong Keychain)", text: headerStringBinding(cfg, id: header.id, keyPath: \.value))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } else {
                        TextField("Value (hỗ trợ {{api_key}})", text: headerStringBinding(cfg, id: header.id, keyPath: \.value))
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
                        Text("Thêm Header")
                    }
                }

                Spacer()

                if cfg.wrappedValue.headers.contains(where: { $0.isSecret }) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield")
                        Text("Secret lưu Keychain")
                    }
                    .font(.caption2)
                    .foregroundColor(.green)
                }
            }
        } header: {
            Text("Headers HTTP")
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
                        templateNotice = "Đã tự gắn biến {{...}} vào JSON Body."
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "curlybraces")
                            Text("Tự gắn biến {{...}}")
                        }
                    }

                    ForEach(templateTokens, id: \.self) { token in
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = token
                            templateNotice = "Đã copy \(token) — chạm vào Body để dán."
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
                    templateNotice = "Đã khôi phục Body JSON mặc định."
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Mẫu mặc định")
                    }
                }
                Spacer()
            }
        } header: {
            Text("Body JSON Template")
        } footer: {
            Text("Chạm 'Tự gắn biến' để tự đổi model/messages/input/contents/stream thành placeholder động, hoặc chạm từng biến để copy.")
        }

        Section {
            TextField("Model ID mặc định (khi trống)", text: manualModelBinding(p))
                .font(.system(size: 13, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            TextField("Default Model fallback", text: cfg.defaultModel)
                .font(.system(size: 12.5, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            Toggle("Server-Sent Events (SSE Streaming)", isOn: cfg.useSSEResponse)
            Toggle("Cho phép gửi dù chưa điền Model ID", isOn: cfg.allowEmptyModel)

            VStack(alignment: .leading, spacing: 4) {
                Text("Stream Delta Path")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("choices.0.delta.content", text: cfg.streamDeltaPath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Fallback Delta Path")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("delta", text: cfg.streamEventTextFallback)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Non-stream Response Path")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("choices.0.message.content", text: cfg.responsePath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        } header: {
            Text("Phân tích Response & Streaming")
        } footer: {
            Text("Đường dẫn dot-path ngăn cách bằng dấu chấm, ví dụ: choices.0.delta.content, output_text, candidates.0.content.parts.0.text, hoặc content.0.text.")
        }
    }
}
