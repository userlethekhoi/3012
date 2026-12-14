import Foundation
import SwiftUI

private enum MCPServerSheetMode: Identifiable {
    case add
    case edit(MCPServerConfig)

    var id: String {
        switch self {
        case .add:
            return "add-mcp-server"
        case .edit(let config):
            return "edit-\(config.id.uuidString)"
        }
    }
}

/// Embedded `List`/`Form` section for managing remote HTTPS MCP (Model Context Protocol) servers.
public struct MCPServersSettingsSection: View {
    @ObservedObject private var mcpService = MCPClientService.shared
    @State private var activeSheet: MCPServerSheetMode? = nil
    @State private var refreshingServerIDs: Set<UUID> = []

    public init() {}

    public var body: some View {
        Section {
            // Top Action Row (+ Add & Refresh All)
            HStack(spacing: 8) {
                IDEPillButton(prominence: .prominent, tint: .accentColor) {
                    activeSheet = .add
                } label: {
                    Image(systemName: "plus")
                    Text(L10n.tr("Thêm", "Add"))
                }

                IDEPillButton(prominence: .secondary, tint: .blue) {
                    Task { await mcpService.refreshAllEnabledServers() }
                } label: {
                    if mcpService.isRefreshing {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(L10n.tr("Làm mới", "Refresh"))
                }
                .disabled(mcpService.isRefreshing || mcpService.servers.filter(\.isEnabled).isEmpty)

                Spacer(minLength: 4)

                let totalTools = mcpService.allEnabledTools.count
                Text("\(totalTools) tools")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.14)))
                    .foregroundColor(.accentColor)
            }
            .padding(.vertical, 2)

            if mcpService.servers.isEmpty {
                Text(
                    L10n.tr(
                        "Chưa có máy chủ MCP nào. Thêm endpoint HTTPS công khai để AI Agent tự khám phá & gọi công cụ từ xa an toàn.",
                        "No MCP servers configured. Add a public HTTPS endpoint so the AI Agent can discover and call remote tools safely."
                    )
                )
                .font(.footnote)
                .foregroundColor(.secondary)
            } else {
                ForEach(mcpService.servers) { server in
                    serverRow(server)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: "puzzlepiece.extension")
                Text("MCP Servers (Model Context Protocol)")
            }
            .textCase(nil)
        } footer: {
            Text(
                L10n.tr(
                    "Chỉ cho phép HTTPS công khai (chặn localhost/IP nội bộ bởi SSRF Guard). Token xác thực lưu mã hoá trong iOS Keychain; công cụ không phải Read-Only luôn yêu cầu phê duyệt.",
                    "Public HTTPS endpoints only (localhost/private IPs blocked by SSRF Guard). Auth tokens are stored encrypted in iOS Keychain; non-read-only tools require approval."
                )
            )
        }
        .sheet(item: $activeSheet) { mode in
            switch mode {
            case .add:
                AddEditMCPServerSheet(existingServer: nil)
            case .edit(let config):
                AddEditMCPServerSheet(existingServer: config)
            }
        }
    }

    // MARK: - Server Row

    @ViewBuilder
    private func serverRow(_ server: MCPServerConfig) -> some View {
        let tools = mcpService.toolsByServer[server.id] ?? []
        let serverError = mcpService.serverErrors[server.id]
        let hasToken = mcpService.hasAuthToken(for: server.id)
        let isServerBusy = refreshingServerIDs.contains(server.id) || (mcpService.isRefreshing && server.isEnabled)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(server.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        if hasToken {
                            HStack(spacing: 3) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("Keychain")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule(style: .continuous).fill(Color.green.opacity(0.16)))
                            .foregroundColor(.green)
                        }
                    }

                    Text(sanitizedDisplayEndpoint(server.endpointURL))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 6)

                Toggle(
                    "",
                    isOn: Binding(
                        get: { server.isEnabled },
                        set: { newEnabled in
                            var updated = server
                            updated.isEnabled = newEnabled
                            mcpService.updateServer(updated)
                            if newEnabled && (mcpService.toolsByServer[server.id]?.isEmpty ?? true) {
                                triggerRefresh(for: server.id)
                            }
                        }
                    )
                )
                .labelsHidden()
            }

            // Status pills + per-server action controls
            HStack(spacing: 8) {
                Text(
                    L10n.tr("\(tools.count) công cụ", "\(tools.count) tools")
                )
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill((tools.isEmpty ? Color.secondary : Color.blue).opacity(0.14))
                )
                .foregroundColor(tools.isEmpty ? .secondary : .blue)

                Spacer(minLength: 4)

                Button {
                    triggerRefresh(for: server.id)
                } label: {
                    if isServerBusy {
                        ProgressView()
                            .scaleEffect(0.7)
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.blue)
                            .frame(width: 28, height: 26)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isServerBusy)

                Button {
                    activeSheet = .edit(server)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(.borderless)

                Button(role: .destructive) {
                    mcpService.deleteServer(id: server.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.red)
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(.borderless)
            }

            // Inline error message when discovery fails
            if let serverError, !serverError.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                    Text(serverError)
                        .font(.caption2)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.10))
                )
            }

            // Expandable tool inventory
            if !tools.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(tools) { tool in
                            toolDescriptorRow(tool)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        Text(
                            L10n.tr(
                                "Danh sách công cụ đã khám phá (\(tools.count))",
                                "Discovered Tools (\(tools.count))"
                            )
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func toolDescriptorRow(_ tool: MCPToolDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(tool.name)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if tool.readOnlyHint {
                    Text("Read-Only")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Color.green.opacity(0.16)))
                        .foregroundColor(.green)
                } else {
                    Text("Approval")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Color.orange.opacity(0.16)))
                        .foregroundColor(.orange)
                }
            }

            if !tool.description.isEmpty {
                Text(tool.description)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
        )
    }

    private func triggerRefresh(for serverID: UUID) {
        guard !refreshingServerIDs.contains(serverID) else { return }
        refreshingServerIDs.insert(serverID)
        Task {
            await mcpService.refreshTools(for: serverID)
            refreshingServerIDs.remove(serverID)
        }
    }

    private func sanitizedDisplayEndpoint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? trimmed
    }
}

// MARK: - Add / Edit MCP Server Sheet

public struct AddEditMCPServerSheet: View {
    public let existingServer: MCPServerConfig?

    @ObservedObject private var mcpService = MCPClientService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var endpointURL: String
    @State private var isEnabled: Bool
    @State private var authHeaderName: String
    @State private var authHeaderPrefix: String
    @State private var authTokenInput: String = ""
    @State private var removedExistingToken: Bool = false

    public init(existingServer: MCPServerConfig?) {
        self.existingServer = existingServer
        _name = State(initialValue: existingServer?.name ?? "")
        _endpointURL = State(initialValue: existingServer?.endpointURL ?? "https://")
        _isEnabled = State(initialValue: existingServer?.isEnabled ?? true)
        _authHeaderName = State(initialValue: existingServer?.authHeaderName ?? "Authorization")
        _authHeaderPrefix = State(initialValue: existingServer?.authHeaderPrefix ?? "Bearer ")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedURL: String {
        endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isEndpointSafe: Bool {
        MCPClientCore.isSafePublicHTTPSURL(trimmedURL)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && isEndpointSafe
    }

    private var hasStoredToken: Bool {
        guard let existingServer, !removedExistingToken else { return false }
        return mcpService.hasAuthToken(for: existingServer.id)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section(L10n.tr("Thông tin máy chủ MCP", "MCP Server Details")) {
                    TextField(
                        L10n.tr("Tên hiển thị (vd: GitHub Docs MCP)", "Display Name (e.g., GitHub Docs MCP)"),
                        text: $name
                    )

                    TextField("https://mcp.example.com/mcp", text: $endpointURL)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)

                    if !trimmedURL.isEmpty && trimmedURL != "https://" {
                        if isEndpointSafe {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                                Text(L10n.tr("URL HTTPS công khai hợp lệ (qua SSRF Guard).", "Valid public HTTPS URL (passed SSRF Guard)."))
                                    .font(.caption)
                                    .foregroundColor(.green)
                            }
                        } else {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text(
                                    L10n.tr(
                                        "URL không an toàn hoặc chưa đúng chuẩn. Chỉ chấp nhận HTTPS công khai (chặn http://, localhost, IP nội bộ/private, IPv6 literal, thông tin đăng nhập trong URL).",
                                        "Unsafe or invalid endpoint. Only public HTTPS URLs are allowed (http://, localhost, private/reserved IPs, IPv6 literals, and URL credentials are blocked)."
                                    )
                                )
                                .font(.caption)
                                .foregroundColor(.orange)
                            }
                        }
                    }

                    Toggle(
                        L10n.tr("Bật máy chủ này cho AI Agent", "Enable Server for AI Agent"),
                        isOn: $isEnabled
                    )
                }

                Section {
                    TextField("Authorization", text: $authHeaderName)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    TextField("Bearer ", text: $authHeaderPrefix)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if hasStoredToken {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.shield")
                                .foregroundColor(.green)
                            Text(L10n.tr("Đã lưu token trong iOS Keychain (ẩn vì bảo mật).", "Token securely stored in iOS Keychain (hidden for security)."))
                                .font(.caption)
                                .foregroundColor(.green)
                        }
                    }

                    SecureField(
                        hasStoredToken
                            ? L10n.tr("Nhập token mới để thay thế (để trống nếu giữ nguyên)", "Enter new token to replace (leave empty to keep)")
                            : L10n.tr("Auth Token (Tuỳ chọn — lưu trong Keychain)", "Auth Token (Optional — stored in Keychain)"),
                        text: $authTokenInput
                    )
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                    if hasStoredToken {
                        Button(role: .destructive) {
                            if let existingServer {
                                mcpService.setAuthToken("", for: existingServer.id)
                            }
                            removedExistingToken = true
                            authTokenInput = ""
                        } label: {
                            Label(
                                L10n.tr("Xoá Token đã lưu khỏi Keychain", "Remove Saved Token from Keychain"),
                                systemImage: "trash"
                            )
                        }
                    }
                } header: {
                    Text(L10n.tr("Xác thực Header & Keychain", "Authentication Header & Keychain"))
                } footer: {
                    Text(
                        L10n.tr(
                            "Token không bao giờ lưu dạng văn bản thuần trong UserDefaults hay hiển thị lại sau khi lưu.",
                            "Tokens are never stored in plaintext UserDefaults and are never shown in plaintext after saving."
                        )
                    )
                }
            }
            .navigationTitle(
                existingServer == nil
                    ? L10n.tr("Thêm MCP Server", "Add MCP Server")
                    : L10n.tr("Chỉnh sửa MCP Server", "Edit MCP Server")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Huỷ", "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Lưu", "Save")) {
                        saveServer()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func saveServer() {
        guard canSave else { return }
        let cleanHeader = authHeaderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveHeader = cleanHeader.isEmpty ? "Authorization" : cleanHeader
        let cleanToken = authTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)

        if var existing = existingServer {
            existing.name = trimmedName
            existing.endpointURL = trimmedURL
            existing.isEnabled = isEnabled
            existing.authHeaderName = effectiveHeader
            existing.authHeaderPrefix = authHeaderPrefix
            mcpService.updateServer(existing)
            if !cleanToken.isEmpty {
                mcpService.setAuthToken(cleanToken, for: existing.id)
            }
            if existing.isEnabled {
                let targetID = existing.id
                Task { await mcpService.refreshTools(for: targetID) }
            }
        } else {
            let created = mcpService.addServer(
                name: trimmedName,
                endpointURL: trimmedURL,
                isEnabled: isEnabled,
                authHeaderName: effectiveHeader,
                authHeaderPrefix: authHeaderPrefix,
                authToken: cleanToken.isEmpty ? nil : cleanToken
            )
            if created.isEnabled {
                let targetID = created.id
                Task { await mcpService.refreshTools(for: targetID) }
            }
        }

        dismiss()
    }
}
