import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

extension DeveloperPowerToolsSheet {
    // MARK: - 2. Mini Postman REST API Tester + .http Collections + Live WebSocket
    var miniPostmanView: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("Chế độ API", "API Mode"), selection: $apiSubMode) {
                Text(L10n.tr("Yêu cầu", "Request")).tag(APISubMode.request)
                Text(L10n.tr("Bộ sưu tập .http", ".http Collection")).tag(APISubMode.collection)
                Text("WebSocket").tag(APISubMode.webSocket)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)

            Divider()

            switch apiSubMode {
            case .request:
                restSingleRequestView
            case .collection:
                httpCollectionView
            case .webSocket:
                liveWebSocketView
            }
        }
    }

    private var restSingleRequestView: some View {
        Form {
            Section(preferences.tr("Yêu cầu HTTP", "HTTP Request")) {
                Picker(L10n.tr("Phương thức", "Method"), selection: $httpMethod) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"], id: \.self) { m in
                        Text(m).tag(m)
                    }
                }
                .pickerStyle(.menu)

                TextField("https://api.example.com/v1/...", text: $requestURL)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Tiêu đề (mỗi dòng một cặp khóa và giá trị):", "Headers (Key: Value per line):"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextEditor(text: $requestHeadersText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 54)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }

                if methodAllowsBody {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Nội dung (JSON / thô):", "Body (JSON / Raw):"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextEditor(text: $requestBodyText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 75)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    }
                }

                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true, compact: true) {
                    startHTTPRequest()
                } label: {
                    HStack(spacing: 6) {
                        if isSendingHTTP { ProgressView().scaleEffect(0.75) }
                        Text(preferences.tr("Gửi Request", "Send Request"))
                    }
                }
                .disabled(isSendingHTTP)
            }

            if !responseStatusBadge.isEmpty || !responseBody.isEmpty {
                Section(preferences.tr("Phản hồi (Response)", "HTTP Response")) {
                    HStack {
                        Text(responseStatusBadge)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(responseStatusBadge.hasPrefix("HTTP 2") ? Color.green.opacity(0.2) : Color.orange.opacity(0.2))
                            .foregroundColor(responseStatusBadge.hasPrefix("HTTP 2") ? .green : .orange)
                            .clipShape(Capsule())
                        Spacer()
                        Text("\(responseLatencyMs) ms")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = responseBody
                        } label: {
                            Text(preferences.tr("Copy JSON", "Copy"))
                        }
                    }

                    ScrollView {
                        Text(responseBody)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(minHeight: 140, maxHeight: 260)
                }
            }

            Section(preferences.tr("Xuất Code 1-Chạm", "1-Tap Client Codegen")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = generateCurlCode()
                            postmanNotice = "Copied cURL command."
                        } label: {
                            Text(L10n.tr("Sao chép cURL", "Copy cURL"))
                        }
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = generateJSFetchCode()
                            postmanNotice = "Copied JavaScript fetch()."
                        } label: {
                            Text(L10n.tr("Sao chép JS fetch", "Copy JS fetch"))
                        }
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = generatePythonRequestsCode()
                            postmanNotice = "Copied Python requests code."
                        } label: {
                            Text(L10n.tr("Sao chép Python", "Copy Python"))
                        }
                    }
                }
                if let postmanNotice {
                    Text(postmanNotice)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }
    }
}
