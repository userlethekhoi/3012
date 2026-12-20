import CryptoKit
import SwiftUI
import UIKit

public struct PendingSyncPairingProposal: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let rawPairingURL: String
    public let relayURL: String?
    public let lanURL: String?
    public let wanURL: String?
    public let roomIDPreview: String?
    public let tokenFingerprint: String?
    public let pinPreview: String?

    public static func parse(from url: URL) -> PendingSyncPairingProposal? {
        guard url.scheme?.lowercased() == "3012sync" else { return nil }
        return parse(rawString: url.absoluteString)
    }

    public static func parse(rawString: String) -> PendingSyncPairingProposal? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 4096,
              trimmed.lowercased().hasPrefix("3012sync://"),
              let comps = URLComponents(string: trimmed),
              let items = comps.queryItems,
              items.count <= 32 else {
            return nil
        }

        var parsedRelay: String?
        var parsedKey: String?
        var parsedPin: String?
        var parsedLAN: String?
        var parsedWAN: String?
        var parsedToken: String?
        var updated = false

        for item in items {
            guard let val = item.value, !val.isEmpty else { continue }
            switch item.name.lowercased() {
            case "relay":
                guard isValidPairingURL(val) else { return nil }
                parsedRelay = val
                updated = true
            case "key":
                guard isValidPairingToken(val) else { return nil }
                parsedKey = val
                updated = true
            case "pin":
                guard isValidPairingPIN(val) else { return nil }
                parsedPin = val
                updated = true
            case "lan", "ws":
                guard isValidPairingURL(val) else { return nil }
                parsedLAN = val
                updated = true
            case "wan", "wss", "tunnel", "internet":
                guard isValidPairingURL(val) else { return nil }
                parsedWAN = val
                updated = true
            case "token", "secret":
                guard isValidPairingToken(val) else { return nil }
                parsedToken = val
                updated = true
            default:
                break
            }
        }
        guard updated else { return nil }

        let effectiveSecret = parsedKey ?? parsedToken ?? parsedPin
        let roomIDPreview: String? = effectiveSecret.map { secret in
            let fullRoom = PCSyncService.deriveRoomID(secret: secret)
            return "\(fullRoom.prefix(12))…\(fullRoom.suffix(6))"
        }
        let tokenSecret = parsedKey ?? parsedToken
        let tokenFingerprint: String? = tokenSecret.map { secret in
            let digest = SHA256.hash(data: Data(secret.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            return "sha256:\(hex.prefix(12))"
        }
        let pinPreview: String? = parsedPin.map { pin in
            pin.count <= 2
                ? String(repeating: "•", count: pin.count)
                : "\(pin.prefix(2))••\(pin.suffix(2))"
        }

        return PendingSyncPairingProposal(
            id: UUID(),
            rawPairingURL: trimmed,
            relayURL: parsedRelay,
            lanURL: parsedLAN,
            wanURL: parsedWAN,
            roomIDPreview: roomIDPreview,
            tokenFingerprint: tokenFingerprint,
            pinPreview: pinPreview
        )
    }

    private static func isValidPairingURL(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 1024 else { return false }
        let forbiddenMeta: Set<UnicodeScalar> = ["'", "\"", ";", "&", "|", "$", "`", "\\"]
        for scalar in raw.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
                || forbiddenMeta.contains(scalar) {
                return false
            }
        }
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    private static func isValidPairingToken(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 128 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2E
                || v == 0x5F
                || v == 0x3A
                || v == 0x2D
        }
    }

    private static func isValidPairingPIN(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 16 else { return false }
        return raw.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    }
}

public struct PCSyncCompanionSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject private var pcSync: PCSyncService
    @ObservedObject private var workspace: WorkspaceManager
    @ObservedObject private var preferences: EditorPreferences
    @ObservedObject private var vaultService = BiometricVaultService.shared
    @Binding private var pendingPairingProposal: PendingSyncPairingProposal?
    @Environment(\.dismiss) private var dismiss

    @State private var pinInput: String = ""
    @State private var pairingInput: String = ""
    @State private var remoteCommand: String = "git status -s"
    @State private var remoteCommandOutput: String = ""
    @State private var remoteExitCode: Int? = nil
    @State private var isRunningRemoteCommand: Bool = false
    @State private var copiedMessage: String? = nil
    @State private var showManualOverrides: Bool = false
    @State private var showRemoteTerminal: Bool = false
    @State private var showActivityLogs: Bool = false
    private enum PCSyncReviewSheetRoute: String, Identifiable {
        case outgoing
        case incoming

        var id: String { rawValue }
    }

    @State private var cliPlatform: Int = 0 // 0 = Windows PowerShell, 1 = macOS / Linux / Git Bash
    @State private var activeSheet: PCSyncReviewSheetRoute? = nil

    public init(
        pcSync: PCSyncService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        pendingPairingProposal: Binding<PendingSyncPairingProposal?> = .constant(nil)
    ) {
        self.pcSync = pcSync
        self.workspace = workspace
        self.preferences = preferences
        self._pendingPairingProposal = pendingPairingProposal
    }

    private static func containsShellOrControlCharacters(_ value: String) -> Bool {
        let forbidden: Set<Unicode.Scalar> = [
            "'", "\"", "`", "$", "\\", ";", "|", "&", "<", ">",
            "(", ")", "{", "}", "[", "]", "!", "*", "?", "~", "#", "^", "%", "@"
        ]
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if v <= 0x20 || v >= 0x7F || scalar.properties.isWhitespace || forbidden.contains(scalar) {
                return true
            }
        }
        return false
    }

    private static func normalizedRelayOrigin(_ raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, !containsShellOrControlCharacters(candidate) else {
            return PCSyncService.defaultRelayBaseURL
        }

        let lower = candidate.lowercased()
        if lower.hasPrefix("wss://") {
            candidate = "https://" + candidate.dropFirst("wss://".count)
        } else if lower.hasPrefix("ws://") {
            candidate = "http://" + candidate.dropFirst("ws://".count)
        } else if lower.hasPrefix("https://") {
            candidate = "https://" + candidate.dropFirst("https://".count)
        } else if lower.hasPrefix("http://") {
            candidate = "http://" + candidate.dropFirst("http://".count)
        } else if !candidate.contains("://") {
            let firstSegment = candidate.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? candidate
            if let colonIdx = firstSegment.firstIndex(of: ":") {
                let portPart = firstSegment[firstSegment.index(after: colonIdx)...]
                guard !portPart.isEmpty, portPart.allSatisfy(\.isNumber) else {
                    return PCSyncService.defaultRelayBaseURL
                }
            }
            candidate = "https://" + candidate
        } else {
            return PCSyncService.defaultRelayBaseURL
        }

        while candidate.hasSuffix("/") {
            candidate.removeLast()
        }
        if candidate.lowercased().hasSuffix("/v1/sync") {
            candidate.removeLast("/v1/sync".count)
        }
        while candidate.hasSuffix("/") {
            candidate.removeLast()
        }

        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              (components.path.isEmpty || components.path == "/") else {
            return PCSyncService.defaultRelayBaseURL
        }

        let validHost = host.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D
                || v == 0x2E
        }
        guard validHost else {
            return PCSyncService.defaultRelayBaseURL
        }
        if let port = components.port {
            guard (1...65535).contains(port) else {
                return PCSyncService.defaultRelayBaseURL
            }
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private static func validatedSyncKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "YOUR_SYNC_KEY" }
        let isValid = trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x3A // :
                || v == 0x2D // -
        }
        return isValid ? trimmed : "YOUR_SYNC_KEY"
    }

    private static func powerShellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private static func bashSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private var effectiveSyncBaseAndKey: (base: String, key: String) {
        let effectiveBase = Self.normalizedRelayOrigin(pcSync.relayServerURL)
        let safeKey = Self.validatedSyncKey(pcSync.permanentSyncKey)
        return (effectiveBase, safeKey)
    }

    private var windowsPowerShellCLICommand: String {
        let info = effectiveSyncBaseAndKey
        let quotedScriptURL = Self.powerShellSingleQuote("\(info.base)/sync.mjs")
        let quotedKey = Self.powerShellSingleQuote(info.key)
        return "curl.exe -fsSL \(quotedScriptURL) -o \"$env:TEMP\\3012-sync.mjs\"; node \"$env:TEMP\\3012-sync.mjs\" --key \(quotedKey)"
    }

    private var unixBashCLICommand: String {
        let info = effectiveSyncBaseAndKey
        let quotedScriptURL = Self.bashSingleQuote("\(info.base)/sync.mjs")
        let quotedKey = Self.bashSingleQuote(info.key)
        return "curl -fsSL \(quotedScriptURL) -o /tmp/3012-sync.mjs && node /tmp/3012-sync.mjs --key \(quotedKey)"
    }

    private var activeCLICommand: String {
        cliPlatform == 0 ? windowsPowerShellCLICommand : unixBashCLICommand
    }

    public var body: some View {
        CompatibleNavigationContainer {
            Form {
                if let proposal = pendingPairingProposal {
                    pendingPairingProposalSection(proposal)
                }
                statusSection
                quickPairSection
                pcSetupSection
                manualAndOutboxSection
            }
            .navigationTitle(preferences.tr("Đồng Bộ PC <-> Mobile", "PC <-> Mobile Sync"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(preferences.tr("Xong", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                pcSync.attachWorkspace(workspace)
            }
            .sheet(item: $activeSheet) { route in
                switch route {
                case .outgoing:
                    OutgoingSyncReviewSheet(service: pcSync)
                case .incoming:
                    SyncReviewSheet(workspace: workspace)
                }
            }
        }
        .onDisappear {
            pendingPairingProposal = nil
        }
        .onChange(of: vaultService.isLocked) { locked in
            if locked {
                pendingPairingProposal = nil
            }
        }
    }

    // MARK: - Pending Deep-Link Pairing Confirmation

    private func pendingPairingProposalSection(_ proposal: PendingSyncPairingProposal) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.title3)
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Xác nhận liên kết ghép nối PC Sync", "Confirm PC Sync Pairing Link"))
                            .font(.subheadline.bold())
                        Text(preferences.tr(
                            "Liên kết 3012sync:// muốn ghi đè cấu hình đồng bộ. Chỉ xác nhận nếu bạn tự tạo liên kết này từ máy tính tin cậy.",
                            "A 3012sync:// link wants to update your PC Sync configuration. Confirm only if you generated it from a trusted computer."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    if let relay = proposal.relayURL {
                        proposalDetailRow(label: "Relay URL", value: relay)
                    } else if proposal.lanURL == nil && proposal.wanURL == nil {
                        proposalDetailRow(label: "Relay URL", value: pcSync.relayServerURL.isEmpty ? PCSyncService.defaultRelayBaseURL : pcSync.relayServerURL)
                    }
                    if let lan = proposal.lanURL {
                        proposalDetailRow(label: "LAN URL", value: lan)
                    }
                    if let wan = proposal.wanURL {
                        proposalDetailRow(label: "WAN / Tunnel", value: wan)
                    }
                    if let room = proposal.roomIDPreview {
                        proposalDetailRow(label: "Room ID", value: room)
                    }
                    if let fingerprint = proposal.tokenFingerprint {
                        proposalDetailRow(label: preferences.tr("Dấu vân tay Token", "Token Fingerprint"), value: fingerprint)
                    }
                    if let pinPreview = proposal.pinPreview {
                        proposalDetailRow(label: "PIN", value: pinPreview)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
                .cornerRadius(8)

                HStack(spacing: 10) {
                    IDEActionButton(prominence: .prominent, tint: .orange, fullWidth: true, compact: true) {
                        guard !appInteractions.isLocked() else { return }
                        let rawURL = proposal.rawPairingURL
                        pendingPairingProposal = nil
                        if pcSync.applyPairingString(rawURL) {
                            copiedMessage = preferences.tr("Đã xác nhận & áp dụng ghép nối PC Sync!", "Confirmed & applied PC Sync pairing!")
                            Task { () -> Void in
                                await pcSync.connectAuto()
                            }
                        } else {
                            copiedMessage = preferences.tr("Liên kết ghép nối không hợp lệ.", "Invalid pairing link.")
                        }
                    } label: {
                        Text(preferences.tr("Xác nhận ghép nối", "Confirm Pairing"))
                    }

                    IDEPillButton(prominence: .destructive, tint: .red) {
                        pendingPairingProposal = nil
                        copiedMessage = preferences.tr("Đã huỷ yêu cầu ghép nối.", "Pairing request cancelled.")
                    } label: {
                        Text(preferences.tr("Huỷ", "Cancel"))
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text(preferences.tr("Yêu cầu ghép nối bên ngoài", "External Pairing Request"))
        }
    }

    private func proposalDetailRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.bold())
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    // MARK: - Status Banner

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: pcSync.isConnected ? "checkmark.circle.fill" : (pcSync.isConnecting ? "arrow.triangle.2.circlepath" : "antenna.radiowaves.left.and.right"))
                        .font(.title2)
                        .foregroundColor(pcSync.isConnected ? .green : (pcSync.isConnecting ? .orange : .accentColor))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(connectionHeadline)
                            .font(.headline)
                        Text(pcSync.statusMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()
                }

                // Badges: E2EE + Peer Online + Transport
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        badgeView(
                            icon: "lock.shield.fill",
                            text: pcSync.isEndToEndEncrypted ? "AES-256-GCM E2EE" : "E2EE Ready",
                            color: pcSync.isEndToEndEncrypted ? .green : .blue
                        )

                        badgeView(
                            icon: pcSync.isPeerOnlineInRelay ? "laptopcomputer" : "wifi",
                            text: pcSync.isPeerOnlineInRelay
                                ? preferences.tr("PC Đang Online", "PC Online")
                                : (pcSync.isRelayRoomActive
                                    ? preferences.tr("Đang chờ PC...", "Waiting for PC...")
                                    : preferences.tr("Relay Chờ", "Relay Standby")),
                            color: pcSync.isPeerOnlineInRelay ? .green : .orange
                        )

                        badgeView(
                            icon: pcSync.isOnWiFi ? "wifi" : "antenna.radiowaves.left.and.right",
                            text: pcSync.networkInterfaceSummary,
                            color: .secondary
                        )
                    }
                }

                if !pcSync.remoteProjectName.isEmpty || pcSync.syncedFilesCount > 0 || pcSync.pendingOutboxCount > 0 {
                    HStack(spacing: 12) {
                        if !pcSync.remoteProjectName.isEmpty {
                            Label(pcSync.remoteProjectName, systemImage: "folder.fill")
                                .font(.caption.bold())
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("\(pcSync.syncedFilesCount) " + preferences.tr("file", "files"))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                        if pcSync.pendingOutboxCount > 0 {
                            Text(L10n.tr("Hộp thư đi: \(pcSync.pendingOutboxCount)", "Outbox: {0}", values: ["\(pcSync.pendingOutboxCount)"]))
                                .font(.caption.bold())
                                .foregroundColor(.orange)
                        }
                    }
                    .padding(.top, 2)
                }

                if let copied = copiedMessage {
                    Text(copied)
                        .font(.caption.bold())
                        .foregroundColor(.green)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var connectionHeadline: String {
        if pcSync.isConnected {
            if !pcSync.remoteProjectName.isEmpty {
                return preferences.tr("Đang đồng bộ: ", "Syncing: ") + pcSync.remoteProjectName
            }
            return preferences.tr("Đã kết nối PC", "Connected to PC")
        }
        if pcSync.isConnecting {
            return preferences.tr("Đang kết nối tới PC...", "Connecting to PC...")
        }
        if pcSync.isRelayRoomActive {
            return preferences.tr("Phòng Relay đang chờ PC", "Relay Room Ready")
        }
        return preferences.tr("Chưa kết nối PC", "Not Connected")
    }

    private func badgeView(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption2.bold())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14))
        .foregroundColor(color == .secondary ? .primary : color)
        .cornerRadius(6)
    }

    // MARK: - Card 1: 6-digit PIN + Permanent Sync Key + Auto-Connect

    private var quickPairSection: some View {
        Section {
            // Option A: 6-digit Quick PIN
            VStack(alignment: .leading, spacing: 8) {
                Label(preferences.tr("Ghép đôi siêu tốc qua Relay (4G / Wi-Fi)", "Instant Relay Pairing (4G / Wi-Fi)"), systemImage: "link")
                    .font(.subheadline.bold())

                Text(preferences.tr(
                    "Nhập mã PIN 6 số hiện trên VS Code PC — hệ thống tự nhận Permanent Sync Key được mã hóa E2EE để các lần sau tự kết nối 0-chạm.",
                    "Enter the 6-digit PIN shown in PC VS Code — your Permanent Sync Key upgrades automatically with E2EE for zero-touch reconnect."
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                HStack(spacing: 8) {
                    TextField("123456", text: $pinInput)
                        .keyboardType(.numberPad)
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .textFieldStyle(.roundedBorder)

                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let pin = pinInput
                        Task { () -> Void in
                            await pcSync.connectWithQuickPIN(pin)
                        }
                    } label: {
                        Text(preferences.tr("Ghép PIN", "Pair PIN"))
                    }
                    .disabled(pinInput.filter(\.isNumber).count < 4 || pcSync.isConnecting)
                }
            }
            .padding(.vertical, 4)

            // Option B: Permanent Sync Key
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(preferences.tr("Permanent Sync Key (Tự nối 4G/Wi-Fi)", "Permanent Sync Key (Auto 4G/Wi-Fi)"), systemImage: "key.fill")
                        .font(.subheadline.bold())
                    Spacer()
                    Button(preferences.tr("Tạo Key Mới", "New Key")) {
                        let generated = pcSync.generateNewPermanentKey()
                        copyToClipboard(generated, notice: preferences.tr("Đã tạo & copy Key mới", "Generated & copied new Key"))
                    }
                    .font(.caption.bold())
                    .buttonStyle(.borderless)
                }

                HStack(spacing: 8) {
                    TextField("3012-XXXX-...", text: $pcSync.permanentSyncKey)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .textFieldStyle(.roundedBorder)

                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        copyToClipboard(pcSync.permanentSyncKey, notice: preferences.tr("Đã copy Permanent Key", "Copied Permanent Key"))
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .disabled(pcSync.permanentSyncKey.isEmpty)
                }

                HStack(spacing: 10) {
                    IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true) {
                        Task { () -> Void in
                            await pcSync.connectAuto()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(pcSync.isConnected
                                 ? preferences.tr("Kết nối lại", "Reconnect")
                                 : preferences.tr("Kết nối ngay", "Connect Now"))
                        }
                    }
                    .disabled(pcSync.isConnecting)

                    if pcSync.isConnected || pcSync.isConnecting || pcSync.isRelayRoomActive {
                        IDEPillButton(prominence: .destructive, tint: .red) {
                            pcSync.disconnect()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "xmark.circle.fill")
                                Text(preferences.tr("Ngắt", "Disconnect"))
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)

            Toggle(preferences.tr("Tự động kết nối khi mở app (Zero-Touch)", "Auto-connect on launch (Zero-Touch)"), isOn: $pcSync.autoConnectEnabled)
            Toggle(preferences.tr("Xếp hàng thay đổi khi lưu để duyệt", "Queue saved changes for review"), isOn: $pcSync.autoSyncEdits)
            Toggle(preferences.tr("Tạm dừng xếp hàng cho dự án này", "Pause queueing for this project"), isOn: $pcSync.pauseWorkspaceSync)
            Toggle(preferences.tr("Hiện thanh chờ đồng bộ", "Show pending sync banner"), isOn: $pcSync.showQueueBanner)
        } header: {
            Text(preferences.tr("Kết nối nhanh qua build.kaydus.xyz", "Quick Connect via build.kaydus.xyz"))
        }
    }

    // MARK: - Card 2: PC Setup (Extension .vsix & Platform-aware Node 1-Liner)

    private var pcSetupSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label(preferences.tr("Cách 1: Extension VS Code (.vsix)", "Option 1: VS Code Extension (.vsix)"), systemImage: "laptopcomputer")
                    .font(.subheadline.bold())
                Text(preferences.tr(
                    "Cài file 3012-vscode-sync.vsix (có sẵn trong GitHub Releases) vào VS Code trên PC, dán Permanent Sync Key hoặc bấm \"Show PIN 6 số\" ở thanh trạng thái.",
                    "Install 3012-vscode-sync.vsix (included in GitHub Releases) in PC VS Code, paste your Permanent Sync Key or click \"Show 6-digit PIN\" in the status bar."
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 8) {
                Label(preferences.tr("Cách 2: Lệnh 1 dòng (Không cần Extension)", "Option 2: 1-Line CLI (No Extension Needed)"), systemImage: "terminal.fill")
                    .font(.subheadline.bold())

                Picker("", selection: $cliPlatform) {
                    Text("Windows PowerShell").tag(0)
                    Text("macOS / Linux / Bash").tag(1)
                }
                .pickerStyle(.segmented)

                Text(activeCLICommand)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.primary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1))
                    .cornerRadius(8)
                    .textSelection(.enabled)

                if cliPlatform == 0 {
                    Text(preferences.tr(
                        "PowerShell 5.1 không hỗ trợ '&&' và 'curl' bị map sang Invoke-WebRequest — lệnh trên dùng curl.exe + ';' và chạy đúng tại thư mục dự án bạn đang mở.",
                        "Windows PowerShell 5.1 rejects '&&' and aliases 'curl' — the command above uses curl.exe + ';' in your opened project folder."
                    ))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                }

                HStack(spacing: 8) {
                    IDEActionButton(prominence: .secondary, tint: .accentColor, fullWidth: true, compact: true) {
                        copyToClipboard(
                            activeCLICommand,
                            notice: cliPlatform == 0
                                ? preferences.tr("Đã copy lệnh Windows PowerShell", "Copied Windows PowerShell command")
                                : preferences.tr("Đã copy lệnh macOS/Linux", "Copied macOS/Linux command")
                        )
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.clipboard")
                            Text(cliPlatform == 0 ? preferences.tr("Copy PowerShell", "Copy PowerShell") : preferences.tr("Copy Bash/Zsh", "Copy Bash/Zsh"))
                        }
                    }

                    IDEActionButton(prominence: .secondary, tint: .accentColor, fullWidth: true, compact: true) {
                        let script = PCSyncService.generateCompanionScript(
                            suggestedToken: pcSync.permanentSyncKey,
                            relayBaseURL: pcSync.relayServerURL
                        )
                        copyToClipboard(script, notice: preferences.tr("Đã copy hướng dẫn & Script", "Copied setup script"))
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc")
                            Text(preferences.tr("Script đầy đủ", "Full Script"))
                        }
                    }
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(preferences.tr("Dán link ghép đôi (3012sync://pair?...)", "Paste Pairing URL (3012sync://pair?...)"))
                    .font(.caption.bold())
                    .foregroundColor(.secondary)

                HStack(spacing: 8) {
                    TextField("3012sync://pair?...", text: $pairingInput)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .textFieldStyle(.roundedBorder)

                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        if pcSync.applyPairingString(pairingInput) {
                            copiedMessage = preferences.tr("Đã áp dụng cấu hình ghép đôi!", "Pairing configuration applied!")
                            Task { () -> Void in
                                await pcSync.connectAuto()
                            }
                        } else {
                            copiedMessage = preferences.tr("Link ghép đôi không hợp lệ.", "Invalid pairing URL.")
                        }
                    } label: {
                        Text(preferences.tr("Áp dụng", "Apply"))
                    }
                    .disabled(pairingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text(preferences.tr("Cài đặt 1 lần trên PC", "1-Time PC Setup"))
        }
    }

    // MARK: - Card 3: Manual Actions, LAN/Tunnel Overrides & Remote Terminal

    private var manualAndOutboxSection: some View {
        Section {
            Button(L10n.tr("Xem trước Outbox (\(pcSync.pendingOutboxCount))", "Preview outbox ({0})", values: ["\(pcSync.pendingOutboxCount)"])) { activeSheet = .outgoing }
            Button(L10n.tr("Duyệt thay đổi nhận về (\(workspace.syncReviews.count))", "Review incoming changes ({0})", values: ["\(workspace.syncReviews.count)"])) { activeSheet = .incoming }
            Text(L10n.tr("Thay đổi khi lưu được xếp hàng; cần duyệt trước khi gửi/nhận. Cập nhật extension hoặc dùng script mới được tạo trong app.", "Saved changes are queued for review before sending or receiving. Update the extension or use the new script generated by the app."))
                .font(.footnote).foregroundColor(.secondary)
            pullPushButtonsRow
            clearOutboxButtonRow
            manualOverridesDisclosure
            remoteTerminalDisclosure
            syncActivityLogsDisclosure
        } header: {
            Text(preferences.tr("Công cụ & Nâng cao", "Tools & Advanced"))
        }
    }

    private var pullPushButtonsRow: some View {
        HStack(spacing: 10) {
            IDEActionButton(prominence: .secondary, tint: .accentColor, fullWidth: true, compact: true) {
                Task { () -> Void in
                    await pcSync.pullSnapshotFromPC()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.doc")
                    Text(preferences.tr("Kéo từ PC", "Pull from PC"))
                }
            }
            .disabled(!pcSync.isConnected)

            IDEActionButton(prominence: .secondary, tint: .accentColor, fullWidth: true, compact: true) {
                Task { () -> Void in
                    await pcSync.pushFullWorkspaceToPC()
                    activeSheet = .outgoing
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.doc")
                    Text(preferences.tr("Xếp hàng để duyệt", "Queue for review"))
                }
            }
            .disabled(!pcSync.isConnected)
        }
    }

    @ViewBuilder
    private var clearOutboxButtonRow: some View {
        if pcSync.pendingOutboxCount > 0 {
            Button(role: .destructive) {
                pcSync.clearOutbox()
            } label: {
                Label(
                    preferences.tr("Xóa hàng đợi Outbox (\(pcSync.pendingOutboxCount))", "Clear Pending Outbox ({0})", values: ["\(pcSync.pendingOutboxCount)"]),
                    systemImage: "trash"
                )
            }
            .buttonStyle(.borderless)
        }
    }

    private var manualOverridesDisclosure: some View {
        DisclosureGroup(
            preferences.tr("Cấu hình Relay / LAN Wi-Fi / Tunnel thủ công", "Manual Relay / LAN Wi-Fi / Tunnel Overrides"),
            isExpanded: $showManualOverrides
        ) {
            VStack(alignment: .leading, spacing: 8) {
                labeledField(preferences.tr("Relay Server (Mặc định build.kaydus.xyz)", "Relay Server"), text: $pcSync.relayServerURL, placeholder: PCSyncService.defaultRelayBaseURL)
                labeledField(preferences.tr("LAN WebSocket (Cùng Wi-Fi)", "LAN WebSocket (Same Wi-Fi)"), text: $pcSync.lanWebSocketURL, placeholder: "ws://192.168.1.10:30120")
                labeledField(preferences.tr("Tunnel / WSS dự phòng", "Backup WSS Tunnel"), text: $pcSync.internetWebSocketURL, placeholder: "wss://...")
                labeledField(preferences.tr("Auth Token dự phòng", "Backup Auth Token"), text: $pcSync.authToken, placeholder: "token")
                Toggle(preferences.tr("Tự kết nối lại khi rớt mạng", "Auto-reconnect on drop"), isOn: $pcSync.autoReconnect)
            }
            .padding(.vertical, 4)
        }
    }

    private var remoteTerminalDisclosure: some View {
        DisclosureGroup(
            preferences.tr("Chạy lệnh từ xa trên PC (Remote Terminal)", "Remote PC Command Runner"),
            isExpanded: $showRemoteTerminal
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("npm run build", text: $remoteCommand)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .textFieldStyle(.roundedBorder)

                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let cmd = remoteCommand
                        isRunningRemoteCommand = true
                        Task { () -> Void in
                            let result = await pcSync.executeCommandOnPC(cmd)
                            await MainActor.run {
                                remoteExitCode = result.exitCode
                                remoteCommandOutput = result.output
                                isRunningRemoteCommand = false
                            }
                        }
                    } label: {
                        if isRunningRemoteCommand {
                            ProgressView().scaleEffect(0.75)
                        } else {
                            Image(systemName: "play.fill")
                        }
                    }
                    .disabled(!pcSync.isConnected || isRunningRemoteCommand || remoteCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let code = remoteExitCode {
                    Text(L10n.tr("Mã thoát: \(code)", "Exit code: {0}", values: ["\(code)"]))
                        .font(.caption2.bold())
                        .foregroundColor(code == 0 ? .green : .red)
                }

                if !remoteCommandOutput.isEmpty {
                    ScrollView {
                        Text(remoteCommandOutput)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 150)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var syncActivityLogsDisclosure: some View {
        let recentLogs: [PCSyncLogEntry] = Array(pcSync.activityLogs.prefix(25))
        return DisclosureGroup(
            preferences.tr("Nhật ký đồng bộ (\(pcSync.activityLogs.count))", "Sync Activity Log ({0})", values: ["\(pcSync.activityLogs.count)"]),
            isExpanded: $showActivityLogs
        ) {
            if recentLogs.isEmpty {
                Text(preferences.tr("Chưa có nhật ký.", "No logs yet."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(recentLogs) { entry in
                    HStack(alignment: .top, spacing: 6) {
                        Text(entry.direction)
                            .font(.caption2.bold().monospaced())
                            .foregroundColor(logDirectionColor(entry.direction))
                        Text(entry.detail)
                            .font(.caption2)
                            .foregroundColor(.primary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func logDirectionColor(_ direction: String) -> Color {
        switch direction {
        case "ERR": return .red
        case "SYS": return .orange
        case "OUT": return .blue
        default: return .green
        }
    }

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.bold())
                .foregroundColor(.secondary)
            TextField(placeholder, text: text)
                .font(.system(.caption, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func copyToClipboard(_ value: String, notice: String) {
        UIPasteboard.general.string = value
        copiedMessage = notice
    }
}
