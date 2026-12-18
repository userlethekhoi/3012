import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

extension DeveloperPowerToolsSheet {
    // MARK: - 2c. Live WebSocket Tester (iOS 15+ URLSessionWebSocketTask)

    var liveWebSocketView: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    Circle()
                        .fill(wsController.isConnected ? Color.green : (wsController.isConnecting ? Color.blue : Color.secondary.opacity(0.5)))
                        .frame(width: 9, height: 9)
                    Text(
                        wsController.isConnected
                            ? preferences.tr("Đã kết nối (Connected)", "Connected")
                            : (wsController.isConnecting
                                ? preferences.tr("Đang kết nối...", "Connecting...")
                                : preferences.tr("Chưa kết nối (Disconnected)", "Disconnected"))
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(wsController.isConnected ? .green : (wsController.isConnecting ? .blue : .secondary))

                    Spacer()

                    if wsController.isConnected || wsController.isConnecting {
                        IDEPillButton(prominence: .destructive, tint: .red) {
                            wsController.disconnect(silent: false)
                        } label: {
                            Image(systemName: "xmark.circle")
                            Text(preferences.tr("Ngắt", "Disconnect"))
                        }
                    } else {
                        IDEPillButton(prominence: .prominent, tint: .teal) {
                            let resolved = resolveExplicitSecretTemplates(in: wsEndpointURL)
                            if !resolved.missingKeys.isEmpty {
                                wsController.statusDetail = preferences.tr(
                                    "Thiếu secret: \(resolved.missingKeys.joined(separator: ", "))",
                                    "Missing secrets: \(resolved.missingKeys.joined(separator: ", "))"
                                )
                                return
                            }
                            wsController.connect(
                                rawURL: resolved.resolved,
                                displayURL: resolved.redacted,
                                secretValues: resolved.secretValues
                            )
                        } label: {
                            Image(systemName: "arrow.left.arrow.right.circle")
                            Text(preferences.tr("Kết nối", "Connect"))
                        }
                    }
                }

                TextField("wss://echo.websocket.events", text: $wsEndpointURL)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .disabled(wsController.isConnected || wsController.isConnecting)

                if !wsController.statusDetail.isEmpty {
                    Text(wsController.statusDetail)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text(preferences.tr("Kết nối WebSocket (ws:// / wss://)", "WebSocket Connection (ws:// / wss://)"))
            }

            Section(preferences.tr("Gửi tin nhắn (Text Frame)", "Send Text Message")) {
                TextEditor(text: $wsMessageDraft)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 62, maxHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true, compact: true) {
                    let resolved = resolveExplicitSecretTemplates(in: wsMessageDraft)
                    if !resolved.missingKeys.isEmpty {
                        wsController.statusDetail = preferences.tr(
                            "Thiếu secret: \(resolved.missingKeys.joined(separator: ", "))",
                            "Missing secrets: \(resolved.missingKeys.joined(separator: ", "))"
                        )
                        return
                    }
                    Task {
                        await wsController.send(
                            text: resolved.resolved,
                            displayText: resolved.redacted,
                            secretValues: resolved.secretValues
                        )
                    }
                } label: {
                    Image(systemName: "paperplane")
                    Text(preferences.tr("Gửi tin nhắn", "Send Message"))
                }
                .disabled(!wsController.isConnected || wsMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section {
                HStack {
                    Text(
                        preferences.tr(
                            "\(wsController.messages.count) sự kiện",
                            "\(wsController.messages.count) entries"
                        )
                    )
                    .font(.caption.monospaced())
                    .foregroundColor(.secondary)
                    Spacer()
                    if !wsController.messages.isEmpty {
                        IDEPillButton(prominence: .secondary, tint: .secondary) {
                            wsController.clearLog()
                        } label: {
                            Image(systemName: "trash")
                            Text(preferences.tr("Xoá log", "Clear"))
                        }
                    }
                }

                if wsController.messages.isEmpty {
                    Text(
                        preferences.tr(
                            "Chưa có tin nhắn. Nhập địa chỉ ws:// hoặc wss:// rồi bấm Kết nối.",
                            "No messages yet. Enter a ws:// or wss:// URL and tap Connect."
                        )
                    )
                    .font(.footnote)
                    .foregroundColor(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(wsController.messages) { entry in
                                webSocketLogRow(entry)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(minHeight: 150, maxHeight: 280)
                }
            } header: {
                Text(preferences.tr("Nhật ký WebSocket Trực tiếp", "Live Message Log"))
            }
        }
    }

    @ViewBuilder
    private func webSocketLogRow(_ entry: WebSocketLogEntry) -> some View {
        let badge = entry.direction.badgeMeta
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(badge.label)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(badge.color.opacity(0.18))
                    .foregroundColor(badge.color)
                    .cornerRadius(4)
                Text(entry.formattedTime)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
            }
            Text(entry.payload)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(7)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(badge.color.opacity(0.22), lineWidth: 0.75)
        )
        .cornerRadius(7)
    }

    func startHTTPRequest() {
        httpRequestTask?.cancel()
        httpRequestRunID &+= 1
        let runID = httpRequestRunID
        httpRequestTask = Task { @MainActor in
            await sendHTTPRequest(runID: runID)
        }
    }

    private func sendHTTPRequest(runID: UInt64) async {
        guard let url = URL(string: requestURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            if httpRequestRunID == runID {
                httpRequestTask = nil
            }
            responseStatusBadge = "INVALID URL"
            responseBody = preferences.tr(
                "Chỉ hỗ trợ URL http:// hoặc https:// (chặn file:// và giao thức khác).",
                "Only http:// and https:// URLs are allowed (file:// and other schemes are blocked)."
            )
            return
        }
        isSendingHTTP = true
        let start = Date()
        defer {
            if httpRequestRunID == runID {
                isSendingHTTP = false
                httpRequestTask = nil
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = httpMethod
        req.timeoutInterval = 20
        var userSecretHeaderNames: Set<String> = []
        for header in parsedHeaders() {
            req.setValue(header.value, forHTTPHeaderField: header.key)
            if !PowerToolsNetworkSecurity.isSafeCrossOriginHeaderName(header.key) {
                userSecretHeaderNames.insert(header.key)
            }
        }
        if methodAllowsBody && !requestBodyText.isEmpty {
            req.httpBody = Data(requestBodyText.utf8)
        }

        do {
            let (status, data) = try await PowerToolsBoundedHTTPClient.perform(
                req,
                secretHeaderNames: userSecretHeaderNames
            )
            guard !Task.isCancelled, httpRequestRunID == runID else { return }
            responseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            responseStatusBadge = "HTTP \(status)"
            responseBody = PowerToolsBoundedHTTPClient.formatResponseBodyPreview(from: data)
        } catch {
            guard !Task.isCancelled, httpRequestRunID == runID else { return }
            responseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            responseStatusBadge = "ERROR"
            responseBody = PowerToolsBoundedHTTPClient.truncateUTF8Preview(error.localizedDescription)
        }
    }

    private func parsedHeaders() -> [(key: String, value: String)] {
        requestHeadersText.components(separatedBy: .newlines).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let k = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let v = String(parts[1]).trimmingCharacters(in: .whitespaces)
            return k.isEmpty ? nil : (key: k, value: v)
        }
    }

    private func shellSingleQuoteEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "'", with: "'\\''")
    }

    private func jsonStringLiteral(_ raw: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [raw], options: []),
           let encoded = String(data: data, encoding: .utf8),
           encoded.count >= 2 {
            return String(encoded.dropFirst().dropLast())
        }
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    func generateCurlCode() -> String {
        let cleanURL = requestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var cmd = "curl -X \(httpMethod) '\(shellSingleQuoteEscape(cleanURL))'"
        for h in parsedHeaders() {
            cmd += " -H '\(shellSingleQuoteEscape("\(h.key): \(h.value)"))'"
        }
        if methodAllowsBody && !requestBodyText.isEmpty {
            cmd += " --data-raw '\(shellSingleQuoteEscape(requestBodyText))'"
        }
        return cmd
    }

    func generateJSFetchCode() -> String {
        let cleanURL = requestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let headersList = parsedHeaders()
        let headersObjectLines: String
        if headersList.isEmpty {
            headersObjectLines = "    \"Content-Type\": \"application/json\""
        } else {
            headersObjectLines = headersList.map {
                "    \(jsonStringLiteral($0.key)): \(jsonStringLiteral($0.value))"
            }.joined(separator: ",\n")
        }
        let bodyLine = (methodAllowsBody && !requestBodyText.isEmpty)
            ? ",\n  body: \(jsonStringLiteral(requestBodyText))"
            : ""
        return """
        const res = await fetch(\(jsonStringLiteral(cleanURL)), {
          method: \(jsonStringLiteral(httpMethod)),
          headers: {
        \(headersObjectLines)
          }\(bodyLine)
        });
        console.log(res.status, await res.text());
        """
    }

    func generatePythonRequestsCode() -> String {
        let cleanURL = requestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let headersList = parsedHeaders()
        let headersArg: String
        if headersList.isEmpty {
            headersArg = ""
        } else {
            let entries = headersList.map {
                "\(jsonStringLiteral($0.key)): \(jsonStringLiteral($0.value))"
            }.joined(separator: ", ")
            headersArg = ", headers={\(entries)}"
        }
        let dataArg = (methodAllowsBody && !requestBodyText.isEmpty)
            ? ", data=\(jsonStringLiteral(requestBodyText))"
            : ""
        return """
        import requests
        r = requests.request(\(jsonStringLiteral(httpMethod)), \(jsonStringLiteral(cleanURL))\(headersArg)\(dataArg))
        print(r.status_code, r.text)
        """
    }
}
