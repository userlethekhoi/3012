import SwiftUI
import UIKit
import Darwin

/// Old-iPhone Home Server Kiosk Dashboard + Live Webhook Inspector + Honest Local Linux Bridge Guide.
/// Turns a spare iPhone on Wi-Fi + power into a LAN Static Web Server, Webhook Inspector, and JS Bot Host.
public struct ServerKioskModeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var daemonService: LocalDaemonService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    var onOpenSSH: () -> Void
    var onOpenDaemonManager: () -> Void

    @State private var selectedTab: Int = 0 // 0 = Kiosk Server, 1 = Webhook Inspector, 2 = Local Linux / VM Bridge
    @State private var keepScreenAwake: Bool = false
    @State private var isOLEDDimShieldActive: Bool = false
    @State private var batteryPercent: Int = 100
    @State private var batteryStateLabel: String = ""
    @State private var thermalState: ProcessInfo.ThermalState = .nominal
    @State private var memoryMB: Double = 0
    @State private var nowDate: Date = Date()
    @State private var copiedNotice: String? = nil
    @State private var expandedWebhookID: String? = nil

    public init(
        liveServer: LiveServerService,
        daemonService: LocalDaemonService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        onOpenSSH: @escaping () -> Void,
        onOpenDaemonManager: @escaping () -> Void
    ) {
        self.liveServer = liveServer
        self.daemonService = daemonService
        self.workspace = workspace
        self.preferences = preferences
        self.onOpenSSH = onOpenSSH
        self.onOpenDaemonManager = onOpenDaemonManager
    }

    private var webhookEndpointURL: String {
        if let lan = liveServer.shareableLANURLString, liveServer.isShareLinkEnabled {
            return "\(lan)/__webhook/test"
        }
        return "\(liveServer.serverBaseURLString)/__webhook/test"
    }

    public var body: some View {
        ZStack {
            CompatibleNavigationContainer {
                VStack(spacing: 0) {
                    IDESectionTabs(selection: $selectedTab, items: [
                        (0, "server.rack", preferences.tr("Kiosk Server", "Kiosk Server")),
                        (1, "link", "Webhooks (\(liveServer.capturedWebhooks.count))"),
                        (2, "terminal", preferences.tr("Linux / VM", "Linux / VM"))
                    ])

                    Divider()

                    if selectedTab == 0 {
                        kioskDashboardTab
                    } else if selectedTab == 1 {
                        webhookInspectorTab
                    } else {
                        localLinuxBridgeTab
                    }
                }
                .navigationTitle(preferences.tr("iPhone Server Kiosk & Webhook", "iPhone Server Kiosk & Webhook"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(preferences.tr("Đóng", "Done")) {
                            disableKioskIdleLock()
                            dismiss()
                        }
                    }
                }
            }

            // OLED Burn-in Safe Dim Kiosk Shield (for spare iPhones running plugged-in on a desk)
            if isOLEDDimShieldActive {
                oledDimShieldOverlay
                    .transition(.opacity)
            }
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshTelemetry()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                nowDate = Date()
                refreshTelemetry()
            }
        }
        .onDisappear {
            disableKioskIdleLock()
        }
    }

    // MARK: - Tab 0: Spare iPhone Server Kiosk Dashboard
    private var kioskDashboardTab: some View {
        Form {
            Section(L10n.tr("Trạng thái thiết bị", "Device Telemetry", zh: "设备状态", ja: "デバイスの状態", ko: "기기 상태", ru: "Состояние устройства", es: "Estado del dispositivo")) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], alignment: .leading, spacing: 16) {
                    telemetryPill(
                        icon: "battery.100",
                        title: preferences.tr("Pin", "Battery"),
                        value: batteryPercent >= 0 ? "\(batteryPercent)% (\(batteryStateLabel))" : "N/A",
                        color: batteryPercent > 25 ? .green : .orange
                    )
                    telemetryPill(
                        icon: "thermometer",
                        title: preferences.tr("Nhiệt độ", "Thermal"),
                        value: thermalLabel(thermalState),
                        color: thermalColor(thermalState)
                    )
                    telemetryPill(
                        icon: "memorychip",
                        title: L10n.tr("RAM ứng dụng", "RAM App"),
                        value: String(format: "%.0f MB", memoryMB),
                        color: .blue
                    )
                }
                .padding(.vertical, 4)

                if thermalState == .serious || thermalState == .critical {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(preferences.tr(
                            "Cảnh báo nhiệt độ cao! Nên tháo ốp lưng hoặc giảm tác vụ nặng để bảo vệ pin máy phụ.",
                            "High thermal state detected! Remove phone case or pause heavy loops to protect battery."
                        ))
                        .font(.caption)
                        .foregroundColor(.red)
                    }
                }
            }

            Section(L10n.tr("Dịch vụ cục bộ", "Local services", zh: "本地服务", ja: "ローカルサービス", ko: "로컬 서비스", ru: "Локальные службы", es: "Servicios locales")) {
                // 1. LAN Static Web & API Server
                HStack(spacing: 10) {
                    Circle()
                        .fill(liveServer.isRunning ? Color.green : Color.gray)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("LAN Web Server (:\(liveServer.port))", "LAN Web Server (:{0})", values: ["\(liveServer.port)"]))
                            .font(.system(size: 13.5, weight: .bold))
                        Text(liveServer.isRunning
                             ? (liveServer.isShareLinkEnabled ? (liveServer.shareableLANURLString ?? liveServer.serverBaseURLString) : "Localhost only (\(liveServer.serverBaseURLString))")
                             : preferences.tr("Đang tắt", "Stopped"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(liveServer.isRunning ? preferences.tr("Dừng", "Stop") : preferences.tr("Bật LAN", "Start LAN")) {
                        if liveServer.isRunning {
                            liveServer.stop()
                        } else {
                            liveServer.start(serving: workspace.rootURL, keepAliveInBackground: true)
                            liveServer.isShareLinkEnabled = true
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(liveServer.isRunning ? .red : .green)
                }

                Toggle(isOn: $liveServer.isShareLinkEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Mở truy cập trong mạng Wi-Fi LAN", "Expose Server on Wi-Fi LAN"))
                            .font(.system(size: 13))
                        Text(preferences.tr("Cho phép máy tính / điện thoại khác cùng Wi-Fi truy cập Web & Webhook trên iPhone này.", "Allows other devices on the same Wi-Fi to reach this iPhone's Web & Webhook endpoints."))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(!liveServer.isRunning)
                .onChange(of: liveServer.isShareLinkEnabled) { enabled in
                    if enabled {
                        liveServer.updateBackgroundKeepAlive(enabled: true)
                    }
                }

                Toggle(isOn: $liveServer.isWebhookInspectorEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Bật Webhook Inspector (/__webhook/*)", "Enable Webhook Inspector (/__webhook/*)"))
                            .font(.system(size: 13))
                        Text(preferences.tr("Tự ghi nhận mọi HTTP GET/POST/PUT/DELETE gửi tới /__webhook/*.", "Captures all incoming HTTP requests sent to /__webhook/*."))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                // 2. Local JS Bot & Workers
                HStack(spacing: 10) {
                    let runningCount = daemonService.jobs.filter(\.isRunning).count
                    Circle()
                        .fill(runningCount > 0 ? Color.blue : Color.gray)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Bot Telegram & Tác vụ JS QuickJS", "Telegram Bots & QuickJS Workers"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(preferences.tr("\(runningCount)/\(daemonService.jobs.count) tác vụ đang chạy cục bộ", "{0}/{1} jobs active on-device", values: ["\(runningCount)", "\(daemonService.jobs.count)"]))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(preferences.tr("Quản lý", "Manage")) {
                        disableKioskIdleLock()
                        onOpenDaemonManager()
                    }
                    .buttonStyle(.bordered)
                }
            }

            Section(preferences.tr("Chế độ Kiosk Cắm sạc (Máy phụ)", "Plugged-in Kiosk Controls")) {
                Toggle(isOn: $keepScreenAwake) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Giữ màn hình luôn sáng (Idle Lock OFF)", "Prevent Auto-Lock (Keep Awake)"))
                            .font(.system(size: 13, weight: .semibold))
                        Text(preferences.tr("Giúp iOS không đóng băng socket mạng khi biến iPhone phụ thành máy chủ tại bàn.", "Keeps iOS network sockets alive while running a spare iPhone on desk power."))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .onChange(of: keepScreenAwake) { enabled in
                    UIApplication.shared.isIdleTimerDisabled = enabled || daemonService.preventScreenSleep
                }

                Button {
                    keepScreenAwake = true
                    UIApplication.shared.isIdleTimerDisabled = true
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isOLEDDimShieldActive = true
                    }
                } label: {
                    HStack {
                        Image(systemName: "moon.stars.fill")
                        Text(preferences.tr("Bật màn hình tối Kiosk chống lưu ảnh OLED", "Enter Dark OLED Kiosk Shield"))
                    }
                    .font(.system(size: 13, weight: .bold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
            }
        }
    }

    // MARK: - Tab 1: Built-in Webhook & HTTP Request Inspector
    private var webhookInspectorTab: some View {
        List {
            Section(preferences.tr("Điểm nhận Webhook trực tiếp", "Live Webhook Endpoint")) {
                Toggle(preferences.tr("Bật bắt request /__webhook/*", "Capture /__webhook/* Requests"), isOn: $liveServer.isWebhookInspectorEnabled)

                if !liveServer.isRunning {
                    Button {
                        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: true)
                        liveServer.isWebhookInspectorEnabled = true
                    } label: {
                        HStack {
                            Image(systemName: "play.circle.fill")
                            Text(preferences.tr("Khởi động Live Server + Bật Webhook", "Start Live Server + Webhook Capture"))
                        }
                        .font(.system(size: 13, weight: .bold))
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(webhookEndpointURL)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.accentColor)
                            .textSelection(.enabled)

                        HStack(spacing: 8) {
                            Button {
                                UIPasteboard.general.string = webhookEndpointURL
                                copiedNotice = preferences.tr("Đã sao chép URL Webhook!", "Copied Webhook URL!")
                            } label: {
                                Text(preferences.tr("Chép URL", "Copy URL"))
                                    .font(.caption.bold())
                            }
                            .buttonStyle(.bordered)

                            Button {
                                let curlCmd = "curl -X POST '\(webhookEndpointURL)' -H 'Content-Type: application/json' -d '{\"event\":\"ping\",\"from\":\"3012\"}'"
                                UIPasteboard.general.string = curlCmd
                                copiedNotice = preferences.tr("Đã sao chép lệnh curl test!", "Copied curl test command!")
                            } label: {
                                Text(L10n.tr("Sao chép curl", "Copy curl"))
                                    .font(.caption.bold())
                            }
                            .buttonStyle(.bordered)

                            Spacer()

                            if !liveServer.capturedWebhooks.isEmpty {
                                Button(preferences.tr("Xóa hết", "Clear"), role: .destructive) {
                                    liveServer.clearCapturedWebhooks()
                                }
                                .font(.caption)
                            }
                        }

                        if let copiedNotice {
                            Text(copiedNotice)
                                .font(.caption2)
                                .foregroundColor(.green)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(preferences.tr("Request đã bắt (\(liveServer.capturedWebhooks.count))", "Captured Requests ({0})", values: ["\(liveServer.capturedWebhooks.count)"])) {
                if liveServer.capturedWebhooks.isEmpty {
                    Text(preferences.tr(
                        "Chưa có webhook nào gửi tới. Bật LAN + Webhook rồi gửi thử bằng curl hoặc Stripe/Telegram/GitHub webhook.",
                        "No captured requests yet. Enable capture and send a POST/GET to /__webhook/test."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                ForEach(liveServer.capturedWebhooks) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(item.method)
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(methodColor(item.method).opacity(0.20))
                                .foregroundColor(methodColor(item.method))
                                .cornerRadius(4)
                            Text(item.path + (item.query.isEmpty ? "" : "?\(item.query)"))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Text(item.timestamp, style: .time)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        Text(L10n.tr("Từ \(item.remoteHost) • \(item.bodyByteCount) B • \(item.headers.count) tiêu đề", "From {0} • {1} B • {2} headers", values: ["\(item.remoteHost)", "\(item.bodyByteCount)", "\(item.headers.count)"]))
                            .font(.caption2)
                            .foregroundColor(.secondary)

                        Button(expandedWebhookID == item.id ? preferences.tr("Ẩn chi tiết", "Hide Details") : preferences.tr("Xem Headers & Body", "Inspect Headers & Body")) {
                            expandedWebhookID = (expandedWebhookID == item.id) ? nil : item.id
                        }
                        .font(.caption.bold())

                        if expandedWebhookID == item.id {
                            if !item.headers.isEmpty {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(item.headers.keys.sorted(), id: \.self) { k in
                                        Text("\(k): \(item.headers[k] ?? "")")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(6)
                            }
                            if !item.bodyPreview.isEmpty {
                                Text(item.bodyPreview)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .cornerRadius(6)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    // MARK: - Tab 2: Honest Local Linux / VM Bridge Guide (iOS Non-JB Sandbox Reality)
    private var localLinuxBridgeTab: some View {
        List {
            Section(preferences.tr("Kiến trúc Runtime thực tế trên iOS Non-Jailbreak", "Honest iOS Non-Jailbreak Runtime Architecture")) {
                Text(preferences.tr(
                    "iOS non-jailbreak chặn tạo tiến trình con (fork/exec) và JIT kernel nên app không giả lập nhân Linux giả tạo. Thay vào đó 3012 chạy thật 100% các runtime không cần JIT ngay trên iPhone, và kết nối liền mạch tới môi trường Linux thật qua SSH.",
                    "Non-jailbroken iOS blocks fork/exec and unsigned JIT. 3012 runs genuine non-JIT runtimes natively offline on iPhone and seamlessly bridges to real Linux via SSH."
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                runtimeCapabilityRow(icon: "curlybraces", color: .orange, title: "QuickJS (JavaScript ES2023)", detail: preferences.tr("Chạy offline 100% ngay trên iPhone • Hỗ trợ Stop/Timeout thật", "100% offline on iPhone • Real atomic Stop & timeout"))
                runtimeCapabilityRow(icon: "cylinder.split.1x2.fill", color: .green, title: "SQLite3 Native (.sql)", detail: preferences.tr("Chạy truy vấn SQL cục bộ 100% offline • Xuất bảng ASCII", "100% offline SQL execution • Formatted ASCII tables"))
                runtimeCapabilityRow(icon: "globe", color: .blue, title: "HTML / CSS / JS Live Server + Web F12", detail: preferences.tr("Máy chủ HTTP cục bộ + LAN + Webhook Inspector", "Built-in HTTP server + LAN share + Webhook Inspector"))
            }

            Section(preferences.tr("Gắn Linux cục bộ (UTM SE / iSH / Raspberry Pi / VPS)", "Attach Real Linux (UTM SE / iSH / Home PC / VPS)")) {
                Text(preferences.tr(
                    "Nếu bạn cài UTM SE (QEMU không cần JIT) hoặc có máy tính cũ / Raspberry Pi trong nhà, bật OpenSSH trên đó rồi dùng nút SSH Quick Presets để gắn vào Terminal & Runner của 3012 (0 đồng thuê VPS).",
                    "Running UTM SE (no-JIT QEMU Linux), a Raspberry Pi, or an old PC on LAN? Enable OpenSSH and connect with 1-tap presets inside 3012 SSH Terminal for $0 hosting."
                ))
                .font(.caption)
                .foregroundColor(.secondary)

                Button {
                    disableKioskIdleLock()
                    onOpenSSH()
                } label: {
                    HStack {
                        Image(systemName: "terminal.fill")
                        Text(preferences.tr("Mở SSH Terminal & Local Linux Presets", "Open SSH Terminal & Local Linux Presets"))
                    }
                    .font(.system(size: 13, weight: .bold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - OLED Dark Kiosk Shield
    private var oledDimShieldOverlay: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                Text(nowDate, style: .time)
                    .font(.system(size: 56, weight: .ultraLight, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.65))

                Text(L10n.tr("MÁY CHỦ TẠI NHÀ 3012", "3012 HOME SERVER KIOSK"))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.green.opacity(0.75))

                VStack(spacing: 6) {
                    Text(liveServer.isRunning
                         ? "HTTP: \(liveServer.shareableLANURLString ?? liveServer.serverBaseURLString)"
                         : "HTTP: Stopped")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.55))

                    let jobs = daemonService.jobs.filter(\.isRunning).count
                    Text(L10n.tr("Bot đang chạy: \(jobs) • Webhook: \(liveServer.capturedWebhooks.count) • Pin: \(batteryPercent)% • \(thermalLabel(thermalState))", "Bots: {0} active • Webhooks: {1} • Battery: {2}% • {3}", values: ["\(jobs)", "\(liveServer.capturedWebhooks.count)", "\(batteryPercent)", "\(thermalLabel(thermalState))"]))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.45))
                }
                .padding(.top, 8)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isOLEDDimShieldActive = false
                    }
                } label: {
                    Text(preferences.tr("Chạm để mở bảng điều khiển", "Tap to Return to Dashboard"))
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.10))
                        .foregroundColor(Color.white.opacity(0.7))
                        .clipShape(Capsule())
                }
                .padding(.top, 26)
            }
            .padding()
        }
    }

    // MARK: - Helpers
    private func telemetryPill(icon: String, title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(title).font(.subheadline).foregroundColor(.secondary)
            } icon: {
                Image(systemName: icon).foregroundColor(color)
            }
            Text(value).font(.body.weight(.medium)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func runtimeCapabilityRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func methodColor(_ method: String) -> Color {
        switch method {
        case "POST": return .green
        case "PUT", "PATCH": return .orange
        case "DELETE": return .red
        default: return .blue
        }
    }

    private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return preferences.tr("Mát", "Cool")
        case .fair: return preferences.tr("Ấm", "Warm")
        case .serious: return preferences.tr("Nóng", "Hot")
        case .critical: return preferences.tr("Rất nóng!", "Critical!")
        @unknown default: return "OK"
        }
    }

    private func thermalColor(_ state: ProcessInfo.ThermalState) -> Color {
        switch state {
        case .nominal: return .green
        case .fair: return Color(red: 0.78, green: 0.54, blue: 0.0)
        case .serious: return .orange
        case .critical: return .red
        @unknown default: return .secondary
        }
    }

    private func refreshTelemetry() {
        let lvl = UIDevice.current.batteryLevel
        batteryPercent = lvl >= 0 ? Int(round(lvl * 100)) : -1
        switch UIDevice.current.batteryState {
        case .charging: batteryStateLabel = preferences.tr("Sạc", "Chg")
        case .full: batteryStateLabel = "Full"
        case .unplugged: batteryStateLabel = "Bat"
        default: batteryStateLabel = ""
        }
        thermalState = ProcessInfo.processInfo.thermalState
        memoryMB = Self.currentResidentMemoryMB()
    }

    private func disableKioskIdleLock() {
        isOLEDDimShieldActive = false
        keepScreenAwake = false
        UIApplication.shared.isIdleTimerDisabled = daemonService.preventScreenSleep
    }

    private static func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
