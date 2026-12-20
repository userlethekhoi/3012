import SwiftUI
import WebKit
import UIKit

@MainActor
public final class LivePreviewSnapshotBridge {
    public static let shared = LivePreviewSnapshotBridge()

    private weak var activeWebView: WKWebView?
    private var pendingSnapshots: [UUID: CheckedContinuation<Data?, Never>] = [:]
    private var pendingSnapshotTimeouts: [UUID: Task<Void, Never>] = [:]

    private init() {}

    public func register(webView: WKWebView?) {
        if activeWebView !== webView {
            cancelAllPendingSnapshots()
        }
        activeWebView = webView
    }

    public func unregisterIfCurrent(_ webView: WKWebView) {
        if activeWebView === webView {
            activeWebView = nil
            cancelAllPendingSnapshots()
        }
    }

    public var isAvailable: Bool {
        activeWebView?.window != nil
    }

    private func finishSnapshot(id: UUID, data: Data?) {
        pendingSnapshotTimeouts.removeValue(forKey: id)?.cancel()
        guard let continuation = pendingSnapshots.removeValue(forKey: id) else { return }
        continuation.resume(returning: data)
    }

    private func cancelAllPendingSnapshots() {
        let ids = Array(pendingSnapshots.keys)
        for id in ids {
            finishSnapshot(id: id, data: nil)
        }
    }

    public func captureJPEGData(compressionQuality: CGFloat = 0.82) async -> Data? {
        guard !Task.isCancelled,
              let webView = activeWebView,
              webView.window != nil,
              webView.bounds.width > 1,
              webView.bounds.height > 1 else {
            return nil
        }
        let quality = min(max(compressionQuality, 0.1), 1.0)
        let id = UUID()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                self.pendingSnapshots[id] = continuation
                self.pendingSnapshotTimeouts[id] = Task { @MainActor in
                    do {
                        try await Task.sleep(nanoseconds: 5_000_000_000)
                    } catch {
                        return
                    }
                    LivePreviewSnapshotBridge.shared.finishSnapshot(id: id, data: nil)
                }

                webView.takeSnapshot(with: nil) { image, _ in
                    let jpegData = image?.jpegData(compressionQuality: quality)
                    Task { @MainActor in
                        LivePreviewSnapshotBridge.shared.finishSnapshot(id: id, data: jpegData)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                LivePreviewSnapshotBridge.shared.finishSnapshot(id: id, data: nil)
            }
        }
    }
}

@MainActor
public final class LivePreviewTelemetryStore {
    public static let shared = LivePreviewTelemetryStore()

    private weak var liveServerRef: LiveServerService?
    private var activeURLString: String?
    private var isTunnelPreview: Bool = false
    private var consoleErrors: [String] = []
    private var networkErrors: [String] = []
    private var providerInstalled: Bool = false

    private init() {}

    public func bindLiveServer(_ liveServer: LiveServerService) {
        liveServerRef = liveServer
        Self.installProvider()
    }

    public func update(
        activeURL: URL?,
        isTunnel: Bool,
        liveServer: LiveServerService,
        consoleLogs: [WebDevToolsLogEntry],
        networkLogs: [WebDevToolsNetworkEntry]
    ) {
        liveServerRef = liveServer
        activeURLString = activeURL?.absoluteString
        isTunnelPreview = isTunnel
        consoleErrors = consoleLogs
            .filter { $0.level == "error" }
            .suffix(25)
            .map(\.message)
        networkErrors = networkLogs
            .filter { $0.status >= 400 || $0.status == 0 }
            .prefix(25)
            .map { net in
                let statusLabel = net.status > 0 ? "HTTP \(net.status)" : "NETWORK_ERR"
                let previewPart = net.preview.isEmpty ? "" : " | \(net.preview.prefix(120))"
                return "[\(statusLabel)] \(net.method) \(net.url) (\(net.durationMs)ms)\(previewPart)"
            }
        Self.installProvider()
    }

    public static func installProvider() {
        let store = LivePreviewTelemetryStore.shared
        guard !store.providerInstalled else { return }
        store.providerInstalled = true
        OnDeviceAgentService.livePreviewTelemetryProvider = {
            let current = LivePreviewTelemetryStore.shared
            let server = current.liveServerRef
            let isRunning = server?.isRunning ?? false
            let port: Int? = isRunning ? server.map { Int($0.port) } : nil
            let url: String?
            if isRunning {
                url = current.activeURLString ?? server?.serverBaseURLString
            } else {
                url = current.isTunnelPreview ? current.activeURLString : nil
            }
            return (
                url: url,
                isRunning: isRunning,
                port: port,
                consoleErrors: current.consoleErrors,
                networkErrors: current.networkErrors
            )
        }
    }
}

public enum BottomPanelTab: String, CaseIterable, Identifiable {
    case terminal = "Terminal"
    case problems = "Problems"
    case output = "Output"
    case livePreview = "Live :5500"

    public var id: String { rawValue }
}

public enum BottomPanelDetent: CaseIterable {
    case compact
    case half
    case expanded

    public func height(in totalHeight: CGFloat) -> CGFloat {
        switch self {
        case .compact: return min(max(totalHeight * 0.28, 175), 230)
        case .half: return min(max(totalHeight * 0.46, 260), 390)
        case .expanded: return max(totalHeight * 0.76, 410)
        }
    }

    public var next: BottomPanelDetent {
        switch self {
        case .compact: return .half
        case .half: return .expanded
        case .expanded: return .compact
        }
    }
}

public enum WebViewportPreset: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case mobile = "390px"
    case tablet = "768px"
    case desktop = "1280px"

    public var id: String { rawValue }

    public var targetWidth: CGFloat? {
        switch self {
        case .auto: return nil
        case .mobile: return 390
        case .tablet: return 768
        case .desktop: return 1280
        }
    }
}

public struct WebDevToolsLogEntry: Identifiable, Equatable {
    public let id = UUID()
    public let level: String // "log", "warn", "error", "result"
    public let message: String
    public let timestamp: Date = Date()
}

public struct WebDevToolsNetworkEntry: Identifiable, Equatable {
    public let id = UUID()
    public let method: String
    public let url: String
    public let status: Int
    public let durationMs: Int
    public let preview: String
    public let timestamp: Date = Date()
}

private enum WebDevToolsTab: String, CaseIterable, Identifiable {
    case console = "Console"
    case network = "Network"
    case domStorage = "DOM & Storage"

    var id: String { rawValue }
}

public struct BottomConsolePreviewPanel: View {
    @Environment(\.appInteractions) var appInteractions
    @Binding var selectedTab: BottomPanelTab
    @Binding var detent: BottomPanelDetent
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var daemonService: LocalDaemonService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var intelligence: CodeIntelligenceService
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var gitService: GitService
    var xtoolService: XtoolBuildService? = nil
    var theosService: TheosBuildService? = nil
    var onJumpToLine: (Int) -> Void
    var onFixDiagnosticWithAgent: (EditorDiagnostic) -> Void
    var onOpenDaemonManager: () -> Void
    var onOpenShareSheet: () -> Void = {}
    var onFixRawErrorWithAgent: (String) -> Void = { _ in }
    var onOpenSSHQuickSheet: () -> Void = {}
    var onClose: () -> Void

    @State private var selectedPreviewPort: UInt16? = nil
    @Environment(\.accessibilityReduceMotion) private var reducePanelMotion
    @State private var editingStandardInput = false
    @State private var viewportPreset: WebViewportPreset = .auto
    @State private var showPythonPackages = false
    @State private var packagePrompt = false
    @State private var packageRunning = false
    @State private var packageMessage = ""
    @State private var packageEpoch: UInt64 = 0
    @State private var packageRoot: URL?
    @State private var packageHost = ""
    @State private var showWebConsoleDrawer: Bool = false
    @State private var webDevToolsTab: WebDevToolsTab = .console
    @State private var webConsoleLogs: [WebDevToolsLogEntry] = []
    @State private var webNetworkLogs: [WebDevToolsNetworkEntry] = []
    @State private var webDOMSnapshot: String = ""
    @State private var domSnapshotToken: Int = 0
    @State private var jsEvalInput: String = ""
    @State private var jsEvalTrigger: (token: Int, script: String)? = nil

    public init(
        selectedTab: Binding<BottomPanelTab>,
        detent: Binding<BottomPanelDetent>,
        runner: CodeRunnerService,
        liveServer: LiveServerService,
        sshService: SSHWorkspaceService,
        daemonService: LocalDaemonService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        intelligence: CodeIntelligenceService,
        aiService: AIAgentService,
        gitService: GitService,
        xtoolService: XtoolBuildService? = nil,
        theosService: TheosBuildService? = nil,
        onJumpToLine: @escaping (Int) -> Void,
        onFixDiagnosticWithAgent: @escaping (EditorDiagnostic) -> Void,
        onOpenDaemonManager: @escaping () -> Void = {},
        onOpenShareSheet: @escaping () -> Void = {},
        onFixRawErrorWithAgent: @escaping (String) -> Void = { _ in },
        onOpenSSHQuickSheet: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self._selectedTab = selectedTab
        self._detent = detent
        self.runner = runner
        self.liveServer = liveServer
        self.sshService = sshService
        self.daemonService = daemonService
        self.workspace = workspace
        self.preferences = preferences
        self.intelligence = intelligence
        self.aiService = aiService
        self.gitService = gitService
        self.xtoolService = xtoolService
        self.theosService = theosService
        self.onJumpToLine = onJumpToLine
        self.onFixDiagnosticWithAgent = onFixDiagnosticWithAgent
        self.onOpenDaemonManager = onOpenDaemonManager
        self.onOpenShareSheet = onOpenShareSheet
        self.onFixRawErrorWithAgent = onFixRawErrorWithAgent
        self.onOpenSSHQuickSheet = onOpenSSHQuickSheet
        self.onClose = onClose
    }

    private var hasActiveTabActions: Bool {
        switch selectedTab {
        case .livePreview, .terminal:
            return true
        case .output:
            return true
        case .problems:
            return false
        }
    }

    public var body: some View {
        let palette = preferences.activePalette
        let borderColor = palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)

        VStack(spacing: 0) {
            // Row 1: Full-width scrollable tab strip + fixed right resize & close buttons
            HStack(spacing: 6) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(BottomPanelTab.allCases) { tab in
                                Button {
                                    selectedTab = tab
                                } label: {
                                    HStack(spacing: 4) {
                                        if tab == .livePreview && liveServer.isRunning {
                                            Circle().fill(Color.green).frame(width: 6, height: 6)
                                        } else if tab == .terminal && sshService.isConnected {
                                            Circle().fill(palette.isDark ? Color.cyan : Color.blue).frame(width: 6, height: 6)
                                        } else if tab == .problems && !intelligence.diagnostics.isEmpty {
                                            Circle()
                                                .fill(intelligence.errorCount > 0 ? Color.red : Color.orange)
                                                .frame(width: 6, height: 6)
                                        }
                                        Text(tabLabel(tab))
                                            .font(.system(size: 14, weight: selectedTab == tab ? .semibold : .regular))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 44).contentShape(Rectangle())
                                    .foregroundColor(Color(hex: palette.foreground).opacity(selectedTab == tab ? 1 : 0.68))
                                    .overlay(alignment: .bottom) {
                                        if selectedTab == tab {
                                            Capsule().fill(Color(hex: palette.accent)).frame(height: 2)
                                        }
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                                .buttonStyle(.plain)
                                .id(tab)
                                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                            }
                        }
                    }
                    .onAppear { proxy.scrollTo(selectedTab, anchor: .center) }
                    .onChange(of: selectedTab) { value in proxy.scrollTo(value, anchor: .center) }
                }

                // Cycle 3 Detent Sizes (Compact -> Half -> Full)
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        detent = detent.next
                    }
                } label: {
                    Image(systemName: detent == .expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("Đổi chiều cao bảng", "Resize panel", zh: "调整面板高度", ja: "パネルの高さを変更", ko: "패널 높이 변경", ru: "Изменить высоту панели", es: "Cambiar altura del panel"))

                Button {
                    onClose()
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("Đóng", "Close"))
            }
            .padding(.horizontal, 6)
            .background(Color(hex: palette.headerBackground))

            // Row 2: Compact horizontally scrollable contextual toolbar for the active tab
            if hasActiveTabActions {
                Divider().overlay(borderColor)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if selectedTab == .livePreview {
                            // Web F12 Console Toggle
                            Button {
                                withAnimation(reducePanelMotion ? nil : .easeInOut(duration: 0.18)) {
                                    if !showWebConsoleDrawer && detent == .compact { detent = .half }
                                    showWebConsoleDrawer.toggle()
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "ant")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("F12")
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    if hasWebDevToolsErrors {
                                        Circle().fill(Color.red).frame(width: 5, height: 5)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 40).contentShape(Rectangle())
                                .background(showWebConsoleDrawer ? Color(hex: palette.foreground) : Color.clear)
                                .foregroundColor(Color(hex: showWebConsoleDrawer ? palette.editorBackground : palette.foreground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)

                            if !sshService.activeTunnels.isEmpty {
                                Menu {
                                    Button(L10n.tr("Live Server trên máy (:\(liveServer.port))", "Local Live Server (:{0})", values: ["\(liveServer.port)"])) {
                                        selectedPreviewPort = nil
                                    }
                                    ForEach(sshService.activeTunnels) { t in
                                        Button(L10n.tr("Đường hầm SSH localhost:\(t.localPort)", "SSH Tunnel localhost:{0}", values: ["\(t.localPort)"])) {
                                            selectedPreviewPort = t.localPort
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "network")
                                            .font(.system(size: 13, weight: .bold))
                                        Text(selectedPreviewPort.map { ":\($0)" } ?? "Tunnels")
                                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    }
                                    .padding(.horizontal, 7)
                                    .frame(minHeight: 40).contentShape(Rectangle())
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(10)
                                }
                            }

                            Button {
                                if !liveServer.isRunning {
                                    liveServer.start(
                                        serving: workspace.rootURL,
                                        keepAliveInBackground: preferences.keepServerInBackground
                                    )
                                } else if preferences.keepServerInBackground {
                                    liveServer.updateBackgroundKeepAlive(enabled: true)
                                }
                                liveServer.refreshLANAddress()
                                onOpenShareSheet()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: liveServer.isShareLinkEnabled ? "dot.radiowaves.left.and.right" : "link.badge.plus")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(liveServer.isShareLinkEnabled
                                         ? (L10n.tr("Chia sẻ", "Share", zh: "共享", ja: "共有", ko: "공유", ru: "Поделиться", es: "Compartir") + " (\(liveServer.sharedViewerCount))")
                                         : L10n.tr("Chia sẻ", "Share", zh: "共享", ja: "共有", ko: "공유", ru: "Поделиться", es: "Compartir"))
                                        .font(.system(size: 13, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 40).contentShape(Rectangle())
                                .background(liveServer.isShareLinkEnabled ? Color(hex: palette.currentLineBackground) : Color.clear)
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)

                            Button {
                                openCurrentPreviewInSafari()
                            } label: {
                                Label("Safari", systemImage: "safari.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 40).contentShape(Rectangle())
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        } else if selectedTab == .terminal {
                            Button {
                                onOpenSSHQuickSheet()
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(sshService.isConnected ? Color.green : Color.orange)
                                        .frame(width: 6, height: 6)
                                    Text(sshService.isConnected
                                         ? "VPS: \(sshService.connectedProfile?.host ?? "SSH")"
                                         : preferences.tr("Gắn VPS SSH", "Attach VPS SSH"))
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 190)
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 36).contentShape(Rectangle())
                                .foregroundColor(Color(hex: palette.foreground))
                            }
                            .buttonStyle(.plain)

                            if sshService.isConnected {
                                Menu {
                                    Button {
                                        if let theos = theosService,
                                           theos.isTheosWorkspace(theos.resolveTheosProjectRoot(activeFileURL: workspace.activeTab?.fileURL, workspaceRoot: workspace.rootURL) ?? workspace.rootURL) {
                                            theos.buildMode = .directVPSTerminal
                                            let root = theos.resolveTheosProjectRoot(activeFileURL: workspace.activeTab?.fileURL, workspaceRoot: workspace.rootURL) ?? workspace.rootURL
                                            theos.startBuild(workspaceRoot: root, sshService: sshService, runner: runner, workspace: workspace) {
                                                workspace.reloadTree()
                                            }
                                        } else {
                                            let dir = sshService.remoteDirectoryBound(to: workspace.rootURL) ?? sshService.currentRemoteDirectory
                                            let cmd = "cd \(SSHWorkspaceService.shellQuote(dir)) && { [ -n \"$THEOS\" ] || for _t in \"$HOME/theos\" /opt/theos /var/theos /usr/local/theos; do [ -d \"$_t/makefiles\" ] && export THEOS=\"$_t\" && break; done; } && make -j2 package FINALPACKAGE=1"
                                            sshService.sendPTYCommand(cmd)
                                        }
                                    } label: {
                                        Label(preferences.tr("Chạy make package (Rootless)", "Run make package (Rootless)"), systemImage: "hammer.fill")
                                    }

                                    Button {
                                        sshService.sendPTYCommand("make -j2")
                                    } label: {
                                        Label(preferences.tr("Chạy make tại thư mục hiện tại", "Run make in current directory"), systemImage: "play.fill")
                                    }

                                    Button {
                                        sshService.sendPTYCommand("make clean")
                                    } label: {
                                        Label(preferences.tr("Dọn cache (make clean)", "Clean build (make clean)"), systemImage: "trash")
                                    }

                                    if let theos = theosService {
                                        Divider()
                                        Button {
                                            let root = theos.resolveTheosProjectRoot(activeFileURL: workspace.activeTab?.fileURL, workspaceRoot: workspace.rootURL) ?? workspace.rootURL
                                            Task {
                                                await theos.pullCompiledArtifactsFromVPS(
                                                    localWorkspaceRoot: root,
                                                    sshService: sshService,
                                                    runner: runner
                                                ) {
                                                    workspace.reloadTree()
                                                }
                                            }
                                        } label: {
                                            Label(preferences.tr("Lấy .deb / .dylib từ VPS về máy", "Pull .deb / .dylib from VPS"), systemImage: "arrow.down.circle.fill")
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "hammer.fill")
                                            .font(.system(size: 13, weight: .semibold))
                                        Text("make")
                                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 36).contentShape(Rectangle())
                                .foregroundColor(Color(hex: palette.foreground))
                                }
                            }

                            Button {
                                daemonService.keepTerminalAliveInBackground.toggle()
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(daemonService.isKeepAliveActive ? Color.green : Color.gray)
                                        .frame(width: 6, height: 6)
                                    Text(daemonService.keepTerminalAliveInBackground
                                         ? preferences.tr("Keep-Alive: ON", "Keep-Alive: ON")
                                         : preferences.tr("Keep-Alive: OFF", "Keep-Alive: OFF"))
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 36).contentShape(Rectangle())
                                .foregroundColor(Color(hex: palette.foreground))
                            }
                            .buttonStyle(.plain)

                            Button {
                                onOpenDaemonManager()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "paperplane.circle.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(preferences.tr("Treo Bot", "Daemons") + " (\(daemonService.runningJobsCount))")
                                        .font(.system(size: 13, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 36).contentShape(Rectangle())
                                .foregroundColor(Color(hex: palette.foreground))
                            }
                            .buttonStyle(.plain)
                        } else if selectedTab == .output {
                            if !runner.isRunning && workspace.activeTab?.language == .python {
                                Button {
                                    if sshService.isConnected { showPythonPackages = true }
                                    else { onOpenSSHQuickSheet() }
                                } label: {
                                    Label("pip", systemImage: "shippingbox").font(.subheadline.weight(.medium)).frame(minHeight: 44)
                                }
                            }
                            if runner.isRunning {
                                ProgressView().scaleEffect(0.8)
                            }
                            Button { editingStandardInput = true } label: {
                                Label("stdin", systemImage: runner.stdinInput.isEmpty ? "keyboard" : "keyboard.badge.ellipsis")
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel(L10n.tr("Dữ liệu đầu vào", "Standard input", zh: "标准输入", ja: "標準入力", ko: "표준 입력", ru: "Стандартный ввод", es: "Entrada estándar"))
                            if runner.canStopExecution {
                                Button { runner.stopExecution() } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "stop.fill")
                                            .font(.system(size: 13, weight: .bold))
                                        Text(runner.isStopping ? L10n.tr("Đang dừng…", "Stopping…", zh: "正在停止…", ja: "停止中…", ko: "중지 중…", ru: "Остановка…", es: "Deteniendo…") : runner.stopActionTitle)
                                            .font(.system(size: 13, weight: .bold))
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 36)
                                    .background(Color.red.opacity(0.18))
                                    .foregroundColor(.red)
                                    .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                            if !runner.consoleOutput.isEmpty {
                                Button {
                                    runner.consoleOutput = ""
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(preferences.tr("Xóa log", "Clear"))
                                            .font(.system(size: 13, weight: .semibold))
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 36)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 0)
                }
                .background(Color(hex: palette.sidebarBackground))
            }

            Divider().overlay(borderColor)

            Group {
                switch selectedTab {
                case .terminal:
                    SwiftTermTerminalContainer(
                        sshService: sshService,
                        runner: runner,
                        daemonService: daemonService,
                        workspace: workspace,
                        preferences: preferences,
                        aiService: aiService,
                        gitService: gitService,
                        xtoolService: xtoolService,
                        theosService: theosService,
                        onOpenSSHQuickSheet: onOpenSSHQuickSheet
                    )
                case .problems:
                    problemsListView(palette: palette)
                case .output:
                    outputView(palette: palette)
                case .livePreview:
                    liveWebPreviewBody(palette: palette)
                }
            }
        }
        .background(Color(hex: palette.sidebarBackground))
        .sheet(isPresented: $showPythonPackages) {
            PythonEnvironmentSheet(ssh: sshService, root: workspace.rootURL, epoch: sshService.connectionEpoch)
                .id(workspace.rootURL)
        }
        .sheet(isPresented: $editingStandardInput) {
            StandardInputEditor(input: $runner.stdinInput)
        }
        .onAppear {
            LivePreviewTelemetryStore.installProvider()
            syncLivePreviewTelemetry()
        }
        .onChange(of: sshService.activeTunnels) { tunnels in
            if let port = selectedPreviewPort, !tunnels.contains(where: { $0.localPort == port }) {
                selectedPreviewPort = nil
            }
            if tunnels.isEmpty {
                appInteractions.keepTunnelAlive(false)
            }
            syncLivePreviewTelemetry()
        }
        .onChange(of: liveServer.isRunning) { _ in
            syncLivePreviewTelemetry()
        }
        .onChange(of: liveServer.port) { _ in
            syncLivePreviewTelemetry()
        }
        .onChange(of: selectedPreviewPort) { _ in
            syncLivePreviewTelemetry()
        }
        .onChange(of: webConsoleLogs) { _ in
            syncLivePreviewTelemetry()
        }
        .onChange(of: webNetworkLogs) { _ in
            syncLivePreviewTelemetry()
        }
        .onChange(of: workspace.activeTabID) { _ in
            syncLivePreviewTelemetry()
        }
        .onChange(of: workspace.rootURL) { _ in
            syncLivePreviewTelemetry()
        }
    }

    private func syncLivePreviewTelemetry() {
        LivePreviewTelemetryStore.shared.update(
            activeURL: resolvedPreviewURL(),
            isTunnel: selectedPreviewPort != nil,
            liveServer: liveServer,
            consoleLogs: webConsoleLogs,
            networkLogs: webNetworkLogs
        )
    }

    private func tabLabel(_ tab: BottomPanelTab) -> String {
        switch tab {
        case .terminal:
            return sshService.isConnected ? "SSH PTY" : "Terminal"
        case .problems:
            let count = intelligence.diagnostics.count
            let title = preferences.tr("Vấn đề", "Problems", zh: "问题", ja: "問題", ko: "문제", ru: "Проблемы", es: "Problemas")
            return count > 0 ? "\(title) (\(count))" : title
        case .output:
            return preferences.tr("Kết quả", "Output", zh: "输出", ja: "出力", ko: "출력", ru: "Вывод", es: "Salida")
        case .livePreview:
            if let customPort = selectedPreviewPort {
                return "Tunnel :\(customPort)"
            }
            return "Live :\(liveServer.port)"
        }
    }

    private func openCurrentPreviewInSafari() {
        guard !appInteractions.isLocked() else { return }
        if let tunnelPort = selectedPreviewPort {
            let tunnelActive = sshService.isConnected && sshService.activeTunnels.contains(where: { $0.localPort == tunnelPort })
            guard tunnelActive else {
                appInteractions.keepTunnelAlive(false)
                selectedPreviewPort = nil
                return
            }
            guard let url = URL(string: "http://127.0.0.1:\(tunnelPort)") else { return }
            appInteractions.keepTunnelAlive(preferences.keepServerInBackground)
            UIApplication.shared.open(url)
            return
        }
        if !liveServer.isRunning {
            liveServer.start(
                serving: workspace.rootURL,
                keepAliveInBackground: preferences.keepServerInBackground
            )
        } else if preferences.keepServerInBackground {
            liveServer.updateBackgroundKeepAlive(enabled: true)
        }
        liveServer.openInSafari(relativePath: activeHTMLRelativePath())
    }

    // MARK: - Problems Tab (Live Diagnostics List + 1-Tap Jump + Fix with Agent)
    @ViewBuilder
    private func problemsListView(palette: IDEColorPalette) -> some View {
        if !preferences.enableLiveDiagnostics {
            VStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 24))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Text(preferences.tr("Tính năng báo lỗi trực tiếp đang tắt.", "Inline error diagnostics is currently disabled."))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                Button(preferences.tr("Bật lại Báo lỗi trực tiếp", "Enable Inline Diagnostics")) {
                    preferences.enableLiveDiagnostics = true
                }
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(hex: palette.accent))
                .foregroundColor(.white)
                .cornerRadius(7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if intelligence.diagnostics.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 26))
                    .foregroundColor(.green)
                Text(preferences.tr("Không phát hiện lỗi cú pháp trong file đang mở.", "No syntax issues found in the active file."))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(intelligence.diagnostics) { diag in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: diag.severity.systemIcon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(diag.severity == .error ? .red : .orange)
                                .padding(.top, 2)

                            Button {
                                onJumpToLine(diag.line)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(diag.message)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(Color(hex: palette.foreground))
                                        .multilineTextAlignment(.leading)
                                    Text(L10n.tr("Dòng \(diag.line), Cột \(diag.column) — Chạm để nhảy tới dòng lỗi", "Line {0}, column {1} — Tap to go to the error", values: ["\(diag.line)", "\(diag.column)"]))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            Button {
                                onFixDiagnosticWithAgent(diag)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "wrench.and.screwdriver.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(preferences.tr("Sửa", "Fix"))
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(hex: palette.accent).opacity(0.2))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(6)
                            }
                        }
                        .padding(8)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(7)
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Output & Stdin View
    @ViewBuilder
    private func outputView(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                if runner.consoleOutput.isEmpty {
                    Label(runner.isRunning
                          ? L10n.tr("Đang chạy…", "Running…", zh: "运行中…", ja: "実行中…", ko: "실행 중…", ru: "Выполнение…", es: "En ejecución…")
                          : L10n.tr("Chưa có kết quả", "No output yet", zh: "暂无输出", ja: "まだ出力はありません", ko: "출력 없음", ru: "Нет вывода", es: "Sin salida todavía"),
                          systemImage: "terminal").font(.callout).foregroundColor(Color(hex: palette.gutterForeground)).padding()
                }
                Text(verbatim: runner.consoleOutput)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .textSelection(.enabled)
            }

            if !runner.isRunning && runner.consoleOutput.contains("No module named 'telebot'") {
                HStack {
                    if packageRunning { ProgressView() }
                    Button("pyTelegramBotAPI · SSH") {
                        guard sshService.isConnected else { onOpenSSHQuickSheet(); return }
                        packageRoot = workspace.rootURL
                        packageEpoch = sshService.connectionEpoch
                        packageHost = sshService.connectedProfile?.host ?? "SSH"
                        packagePrompt = true
                    }
                    .disabled(packageRunning)
                    .confirmationDialog("pyTelegramBotAPI · " + packageHost, isPresented: $packagePrompt, titleVisibility: .visible) {
                        Button(L10n.tr("Cài qua SSH", "Install via SSH")) {
                            guard let root = packageRoot, root == workspace.rootURL else { return }
                            let epoch = packageEpoch
                            packageRunning = true
                            packageMessage = ""
                            Task { @MainActor in
                                defer { packageRunning = false }
                                do {
                                    try await sshService.installTelebot(root: root, epoch: epoch)
                                    packageMessage = L10n.tr("Đã cài. Chạy lại qua SSH.", "Installed. Run again over SSH.")
                                } catch { packageMessage = error.localizedDescription }
                            }
                        }
                    } message: {
                        Text(L10n.tr("Tải gói và các thư viện phụ thuộc bằng pip vào môi trường riêng của dự án trên máy SSH.", "Use pip to install this package and dependencies in a project environment on the SSH host."))
                    }
                    Text(packageMessage).font(.caption)
                }
                .onChange(of: workspace.rootURL) { _ in packageMessage = ""; packagePrompt = false }
                .onChange(of: sshService.connectionEpoch) { _ in packageMessage = ""; packagePrompt = false }
            }
            if !runner.isRunning && !runner.consoleOutput.isEmpty && consoleOutputHasError {
                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.red)
                    Text(consoleErrorPreviewLine)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        triggerConsoleFixWithAI()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "wrench.and.screwdriver.fill")
                                .font(.system(size: 13, weight: .bold))
                            Text(preferences.tr("Fix with AI", "Fix with AI"))
                                .font(.system(size: 13, weight: .bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color(hex: palette.accent))
                        .foregroundColor(.white)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(hex: palette.currentLineBackground))
            }

            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

        }
    }

    // MARK: - Live Web Preview + Responsive Viewport + F12 Web DevTools
    @ViewBuilder
    private func liveWebPreviewBody(palette: IDEColorPalette) -> some View {
        if let activeURL = resolvedPreviewURL() {
            GeometryReader { bounds in
                let layout = WebPreviewLayout(height: bounds.size.height, toolsOpen: showWebConsoleDrawer)
                VStack(spacing: 0) {
                    if !layout.inspectorOnly {
                        // Sub-toolbar: URL + Viewport Responsive Presets (Auto / 390px / 768px / 1280px)
                        HStack(spacing: 6) {
                            Image(systemName: selectedPreviewPort != nil ? "network" : (liveServer.isBackgroundKeepAliveActive ? "antenna.radiowaves.left.and.right" : "globe"))
                                .font(.system(size: 10))
                                .foregroundColor(selectedPreviewPort != nil ? (palette.isDark ? .cyan : .blue) : .green)

                            Text(activeURL.absoluteString)
                                .font(.system(.footnote, design: .monospaced))
                                .truncationMode(.middle)
                                .contextMenu {
                                    Button {
                                        UIPasteboard.general.string = activeURL.absoluteString
                                    } label: {
                                        Label(preferences.tr("Copy", "Copy"), systemImage: "doc.on.doc")
                                    }
                                }
                                .foregroundColor(Color(hex: palette.gutterForeground))
                                .lineLimit(1)

                            Spacer()

                            Menu {
                                ForEach(WebViewportPreset.allCases) { preset in
                                    Button { viewportPreset = preset } label: {
                                        if preset == viewportPreset {
                                            Label(preset.rawValue, systemImage: "checkmark")
                                        } else {
                                            Text(preset.rawValue)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "rectangle")
                                    Text(viewportPreset.rawValue).monospacedDigit()
                                    Image(systemName: "chevron.down").font(.caption2)
                                }
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                        }
                        .padding(.horizontal, 12)
                        .background(Color(hex: palette.editorBackground))

                    }
                    GeometryReader { proxy in
                        ScrollView(.horizontal, showsIndicators: viewportPreset != .auto) {
                            LiveServerWebView(
                                url: activeURL,
                                reloadToken: liveServer.reloadVersion,
                                jsEvalTrigger: jsEvalTrigger,
                                domSnapshotToken: domSnapshotToken,
                                onConsoleLog: { entry in
                                    webConsoleLogs.append(entry)
                                    if webConsoleLogs.count > 120 {
                                        webConsoleLogs.removeFirst(webConsoleLogs.count - 120)
                                    }
                                },
                                onNetworkEvent: { netEntry in
                                    webNetworkLogs.insert(netEntry, at: 0)
                                    if webNetworkLogs.count > 80 {
                                        webNetworkLogs.removeLast(webNetworkLogs.count - 80)
                                    }
                                },
                                onDOMSnapshot: { snap in
                                    webDOMSnapshot = snap
                                }
                            )
                            .frame(
                                width: viewportPreset.targetWidth ?? proxy.size.width,
                                height: proxy.size.height
                            )
                        }
                    }

                    .frame(height: layout.inspectorOnly ? 0 : nil)
                    .clipped()
                    .accessibilityHidden(layout.inspectorOnly)

                    // F12 Web DevTools Pro Drawer (Console + Network + DOM & Storage)
                    if showWebConsoleDrawer {
                        Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
                        VStack(spacing: 0) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(WebDevToolsTab.allCases) { tab in
                                        Button {
                                            webDevToolsTab = tab
                                            if tab == .domStorage {
                                                domSnapshotToken += 1
                                            }
                                        } label: {
                                            HStack(spacing: 3) {
                                                Text(tab.rawValue)
                                                    .font(.system(size: 13, weight: webDevToolsTab == tab ? .bold : .medium))
                                                if tab == .console && !webJSErrors.isEmpty {
                                                    Circle().fill(Color.red).frame(width: 5, height: 5)
                                                }
                                                if tab == .network && !webNetworkLogs.isEmpty {
                                                    Text("\(webNetworkLogs.count)")
                                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                                    if !webNetworkErrors.isEmpty {
                                                        Circle().fill(Color.red).frame(width: 5, height: 5)
                                                    }
                                                }
                                            }
                                            .padding(.horizontal, 6)
                                            .frame(minHeight: 40).contentShape(Rectangle())
                                            .background(webDevToolsTab == tab ? Color(hex: palette.currentLineBackground) : Color.clear)
                                            .foregroundColor(webDevToolsTab == tab ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                                            .cornerRadius(4)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(webDevToolsTab == tab ? .isSelected : [])
                                    }
                                    Spacer()
                                    if (webDevToolsTab == .console || webDevToolsTab == .network) && hasWebDevToolsErrors {
                                        Button {
                                            triggerWebF12FixWithAI()
                                        } label: {
                                            HStack(spacing: 3) {
                                                Image(systemName: "wrench.and.screwdriver.fill")
                                                    .font(.system(size: 13, weight: .bold))
                                                Text(preferences.tr("Fix with AI", "Fix with AI"))
                                                    .font(.system(size: 13, weight: .bold))
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.red.opacity(0.22))
                                            .foregroundColor(.red)
                                            .cornerRadius(5)
                                        }
                                        .buttonStyle(.plain)
                                    } else if webDevToolsTab == .domStorage {
                                        Button {
                                            domSnapshotToken += 1
                                        } label: {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.system(size: 13))
                                                .foregroundColor(Color(hex: palette.accent))
                                        }
                                    }
                                    Button {
                                        switch webDevToolsTab {
                                        case .console: webConsoleLogs.removeAll()
                                        case .network: webNetworkLogs.removeAll()
                                        case .domStorage: webDOMSnapshot = ""
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                            .frame(width: 44, height: 44).contentShape(Rectangle())
                                            .accessibilityLabel(preferences.tr("Xóa log", "Clear"))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .frame(minHeight: 40)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .background(Color(hex: palette.headerBackground))

                            if webDevToolsTab == .console {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 3) {
                                        if webConsoleLogs.isEmpty {
                                            Text(L10n.tr("Chưa có log từ console.log / console.error hoặc chạy thử lệnh JS bên dưới...", "No console logs yet."))
                                                .font(.system(size: 13, design: .monospaced))
                                                .foregroundColor(Color(hex: palette.gutterForeground))
                                        } else {
                                            ForEach(webConsoleLogs) { item in
                                                HStack(alignment: .top, spacing: 6) {
                                                    Image(systemName: iconForWebLevel(item.level))
                                                        .font(.system(size: 13))
                                                        .foregroundColor(colorForWebLevel(item.level, palette: palette))
                                                        .padding(.top, 2)
                                                    Text(item.message)
                                                        .font(.system(size: 13, design: .monospaced))
                                                        .foregroundColor(colorForWebLevel(item.level, palette: palette))
                                                        .textSelection(.enabled)
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                }
                                .frame(maxHeight: .infinity)
                                .background(Color(hex: palette.editorBackground))

                                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.accent))
                                    TextField(L10n.tr("Chạy JS trên trang (vd: document.title)...", "Run JavaScript on this page"), text: $jsEvalInput)
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.foreground))
                                        .autocorrectionDisabled()
                                        .textInputAutocapitalization(.never)
                                        .onSubmit {
                                            triggerJSEval()
                                        }
                                    Button(L10n.tr("Eval", "Evaluate")) {
                                        triggerJSEval()
                                    }
                                    .font(.system(size: 13, weight: .bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color(hex: palette.accent))
                                    .foregroundColor(.white)
                                    .cornerRadius(5)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(hex: palette.headerBackground))
                            } else if webDevToolsTab == .network {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 4) {
                                        if webNetworkLogs.isEmpty {
                                            Text(preferences.tr("Chưa có request fetch() / XHR nào từ trang xem trước.", "No fetch() / XHR requests recorded yet."))
                                                .font(.system(size: 13, design: .monospaced))
                                                .foregroundColor(Color(hex: palette.gutterForeground))
                                        } else {
                                            ForEach(webNetworkLogs) { net in
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(net.method)
                                                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                                                            .foregroundColor(palette.isDark ? .cyan : .blue)
                                                        Text(net.status > 0 ? "\(net.status)" : "ERR")
                                                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                                                            .padding(.horizontal, 4)
                                                            .padding(.vertical, 1)
                                                            .background((net.status >= 200 && net.status < 400 ? Color.green : Color.red).opacity(0.20))
                                                            .foregroundColor(net.status >= 200 && net.status < 400 ? .green : .red)
                                                            .cornerRadius(3)
                                                        Text(net.url)
                                                            .font(.system(size: 13, design: .monospaced))
                                                            .foregroundColor(Color(hex: palette.foreground))
                                                            .lineLimit(1)
                                                        Spacer()
                                                        Text("\(net.durationMs)ms")
                                                            .font(.system(size: 13, design: .monospaced))
                                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                                    }
                                                    if !net.preview.isEmpty {
                                                        Text(net.preview)
                                                            .font(.system(size: 13, design: .monospaced))
                                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                                            .lineLimit(2)
                                                    }
                                                }
                                                .padding(4)
                                                .background(Color(hex: palette.currentLineBackground).opacity(0.55))
                                                .cornerRadius(4)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                }
                                .frame(maxHeight: .infinity)
                                .background(Color(hex: palette.editorBackground))
                            } else {
                                ScrollView {
                                    Text(webDOMSnapshot.isEmpty
                                         ? preferences.tr("Bấm nút làm mới (↻) để chụp nhanh DOM, Cookies & Storage...", "Tap refresh (↻) to inspect live DOM, Cookies & Storage...")
                                         : webDOMSnapshot)
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.foreground))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                }
                                .frame(maxHeight: .infinity)
                                .background(Color(hex: palette.editorBackground))
                            }
                        }
                        .frame(height: layout.toolsHeight)
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "globe").font(.title2).foregroundColor(Color(hex: palette.gutterForeground))
                Text(L10n.tr("Live Server chưa bật.", "Live Server is off."))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                Button {
                    liveServer.start(
                        serving: workspace.rootURL,
                        keepAliveInBackground: preferences.keepServerInBackground
                    )
                } label: {
                    Label(L10n.tr("Khởi động Live Server (:5500)", "Start Live Server"), systemImage: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(Color(hex: palette.foreground))
                        .foregroundColor(Color(hex: palette.editorBackground))
                        .cornerRadius(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func resolvedPreviewURL() -> URL? {
        if let tunnelPort = selectedPreviewPort {
            return URL(string: "http://127.0.0.1:\(tunnelPort)")
        }
        guard liveServer.isRunning else { return nil }
        let encoded = LiveServerService.encodeRelativePath(activeHTMLRelativePath())
        if encoded.isEmpty {
            return URL(string: liveServer.serverBaseURLString)
        }
        return URL(string: "\(liveServer.serverBaseURLString)/\(encoded)")
    }

    private func triggerJSEval() {
        let code = jsEvalInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        let nextToken = (jsEvalTrigger?.token ?? 0) + 1
        jsEvalTrigger = (nextToken, code)
        jsEvalInput = ""
    }

    private func iconForWebLevel(_ level: String) -> String {
        switch level {
        case "error": return "xmark.octagon"
        case "warn": return "exclamationmark.triangle"
        case "result": return "arrow.turn.down.right"
        default: return "info.circle"
        }
    }

    private func colorForWebLevel(_ level: String, palette: IDEColorPalette) -> Color {
        switch level {
        case "error": return .red
        case "warn": return .orange
        case "result": return Color(hex: palette.accent)
        default: return Color(hex: palette.foreground)
        }
    }

    private func activeHTMLRelativePath() -> String {
        if let tab = workspace.activeTab, tab.language == .html {
            return workspace.relativePath(for: tab.fileURL)
        }
        if let htmlTab = workspace.openTabs.first(where: { $0.language == .html }) {
            return workspace.relativePath(for: htmlTab.fileURL)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: workspace.rootURL.appendingPathComponent("index.html").path) {
            return "index.html"
        }
        if let firstHTML = (try? fm.contentsOfDirectory(atPath: workspace.rootURL.path))?
            .sorted()
            .first(where: { name in
                let lower = name.lowercased()
                return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            }) {
            return firstHTML
        }
        return "index.html"
    }

    // MARK: - 1-Tap Fix with AI (Console Output & Web F12 DevTools)

    private static let nonZeroExitRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b(?:exit(?:\s+code|\s+status)?|exited\s+with(?:\s+code|\s+status)?|return\s+code|code)\s*[:=]?\s*[1-9]\d*\b"#
    )

    private static let nonZeroFailedRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?<!\b0\s)\bfailed\b"#
    )

    private var consoleOutputHasError: Bool {
        if runner.lastExecutionFailed { return true }
        let output = runner.consoleOutput
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let tail = String(output.suffix(6_000))
        let directMarkers = [
            "error:", "Exception", "Traceback", "SyntaxError",
            "ReferenceError", "TypeError", "fatal"
        ]
        if directMarkers.contains(where: { tail.localizedCaseInsensitiveContains($0) }) {
            return true
        }
        let nsTail = tail as NSString
        let range = NSRange(location: 0, length: nsTail.length)
        if let regex = Self.nonZeroFailedRegex, regex.firstMatch(in: tail, range: range) != nil {
            return true
        }
        if let regex = Self.nonZeroExitRegex, regex.firstMatch(in: tail, range: range) != nil {
            return true
        }
        return false
    }

    private var consoleErrorPreviewLine: String {
        let summary = runner.lastErrorSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { return summary }
        let lines = runner.consoleOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let markers = ["error:", "Exception", "Traceback", "SyntaxError", "ReferenceError", "TypeError", "fatal", "failed"]
        if let matched = lines.last(where: { line in
            markers.contains(where: { line.localizedCaseInsensitiveContains($0) })
        }) {
            return matched
        }
        return lines.last ?? preferences.tr("Phát hiện lỗi trong Console Output", "Error detected in Console Output")
    }

    private var webJSErrors: [WebDevToolsLogEntry] {
        webConsoleLogs.filter { $0.level == "error" }
    }

    private var webNetworkErrors: [WebDevToolsNetworkEntry] {
        webNetworkLogs.filter { $0.status >= 400 || $0.status == 0 }
    }

    private var hasWebDevToolsErrors: Bool {
        !webJSErrors.isEmpty || !webNetworkErrors.isEmpty
    }

    private func postFixWithAINotification(prompt: String) {
        NotificationCenter.default.post(
            name: Notification.Name("3012.fixWithAI"),
            object: prompt,
            userInfo: [
                "prompt": prompt,
                "workspaceRoot": workspace.rootURL.path
            ]
        )
    }

    private func triggerConsoleFixWithAI() {
        let activeFile = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
            ?? preferences.tr("(không có file đang mở)", "(no active file)")
        let tailOutput = String(runner.consoleOutput.suffix(4_000))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = """
        /fix Fix the error in `\(activeFile)`.
        Console output (last 4,000 chars):
        ```
        \(tailOutput)
        ```
        Diagnose the root cause, patch the relevant file(s), and verify the fix.
        """
        postFixWithAINotification(prompt: prompt)
    }

    private func triggerWebF12FixWithAI() {
        let activeFile = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
            ?? activeHTMLRelativePath()
        let previewURL = resolvedPreviewURL()?.absoluteString ?? liveServer.serverBaseURLString
        var sections: [String] = []
        if !webJSErrors.isEmpty {
            let jsLines = webJSErrors.suffix(12).map { "- \($0.message)" }.joined(separator: "\n")
            sections.append("JS Runtime Errors:\n\(jsLines)")
        }
        if !webNetworkErrors.isEmpty {
            let netLines = webNetworkErrors.suffix(12).map { net -> String in
                let statusLabel = net.status > 0 ? "HTTP \(net.status)" : "NETWORK_ERR"
                let previewPart = net.preview.isEmpty ? "" : " | \(net.preview.prefix(160))"
                return "- [\(statusLabel)] \(net.method) \(net.url) (\(net.durationMs)ms)\(previewPart)"
            }.joined(separator: "\n")
            sections.append("Failed Network Requests (HTTP >= 400 / Error):\n\(netLines)")
        }
        let details = String(sections.joined(separator: "\n\n").suffix(4_000))
        let prompt = """
        /fix Fix the Web Preview F12 error(s) for `\(activeFile)` (URL: \(previewURL)).
        \(details)
        Inspect the HTML/CSS/JS/API files in the workspace, fix the root cause, and verify.
        """
        postFixWithAINotification(prompt: prompt)
    }
}

private struct LiveServerWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    let jsEvalTrigger: (token: Int, script: String)?
    let domSnapshotToken: Int
    let onConsoleLog: (WebDevToolsLogEntry) -> Void
    let onNetworkEvent: (WebDevToolsNetworkEntry) -> Void
    let onDOMSnapshot: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onConsoleLog: onConsoleLog, onNetworkEvent: onNetworkEvent)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let contentController = WKUserContentController()
        let consoleBridgeJS = """
        (function() {
          function sendTo3012(level, args) {
            try {
              var msg = Array.prototype.slice.call(args).map(function(x) {
                if (typeof x === 'object') { try { return JSON.stringify(x); } catch(e) { return String(x); } }
                return String(x);
              }).join(' ');
              if (msg.length > 4096) { msg = msg.slice(0, 4096); }
              window.webkit.messageHandlers.ide3012Console.postMessage({
                level: String(level || 'log').slice(0, 16),
                message: msg
              });
            } catch (_) {}
          }
          function sendNet(method, url, status, ms, preview) {
            try {
              window.webkit.messageHandlers.ide3012Network.postMessage({
                method: String(method || 'GET').toUpperCase().slice(0, 16),
                url: String(url || '').slice(0, 2048),
                status: Number(status || 0),
                durationMs: Math.max(0, Math.round(ms || 0)),
                preview: String(preview || '').slice(0, 512)
              });
            } catch (_) {}
          }
          var origLog = console.log, origWarn = console.warn, origErr = console.error, origInfo = console.info;
          console.log = function() { sendTo3012('log', arguments); if (origLog) origLog.apply(console, arguments); };
          console.info = function() { sendTo3012('log', arguments); if (origInfo) origInfo.apply(console, arguments); };
          console.warn = function() { sendTo3012('warn', arguments); if (origWarn) origWarn.apply(console, arguments); };
          console.error = function() { sendTo3012('error', arguments); if (origErr) origErr.apply(console, arguments); };
          window.addEventListener('error', function(ev) {
            sendTo3012('error', [ev.message + ' (' + (ev.filename || 'inline') + ':' + ev.lineno + ')']);
          });
          window.addEventListener('unhandledrejection', function(ev) {
            sendTo3012('error', ['Unhandled Promise Rejection: ' + (ev.reason ? String(ev.reason) : 'unknown')]);
          });
          if (typeof window.fetch === 'function') {
            var origFetch = window.fetch;
            window.fetch = function(input, init) {
              var t0 = performance.now();
              var method = (init && init.method) ? init.method : 'GET';
              var reqUrl = (typeof input === 'string') ? input : ((input && input.url) ? input.url : '');
              return origFetch.apply(this, arguments).then(function(resp) {
                var elapsed = performance.now() - t0;
                try {
                  resp.clone().text().then(function(txt) {
                    sendNet(method, reqUrl, resp.status, elapsed, txt);
                  }).catch(function() { sendNet(method, reqUrl, resp.status, elapsed, ''); });
                } catch (_) {
                  sendNet(method, reqUrl, resp.status, elapsed, '');
                }
                return resp;
              }).catch(function(err) {
                sendNet(method, reqUrl, 0, performance.now() - t0, String(err));
                throw err;
              });
            };
          }
          if (typeof XMLHttpRequest !== 'undefined') {
            var origOpen = XMLHttpRequest.prototype.open;
            var origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.open = function(m, u) {
              this.__3012m = m;
              this.__3012u = u;
              return origOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function() {
              var xhr = this;
              var t0 = performance.now();
              xhr.addEventListener('loadend', function() {
                var prev = '';
                try { prev = typeof xhr.responseText === 'string' ? xhr.responseText : ''; } catch (_) {}
                sendNet(xhr.__3012m || 'GET', xhr.__3012u || '', xhr.status, performance.now() - t0, prev);
              });
              return origSend.apply(this, arguments);
            };
          }
        })();
        """
        let userScript = WKUserScript(source: consoleBridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        contentController.addUserScript(userScript)
        let proxy = WeakScriptMessageProxy(target: context.coordinator)
        contentController.add(proxy, name: "ide3012Console")
        contentController.add(proxy, name: "ide3012Network")
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.loadedURL = url
        context.coordinator.activePreviewPort = Coordinator.effectivePort(for: url)
        context.coordinator.lastReloadToken = reloadToken
        if Coordinator.isAllowedLoopbackPreviewURL(url, expectedPort: context.coordinator.activePreviewPort) {
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
        LivePreviewSnapshotBridge.shared.register(webView: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        LivePreviewSnapshotBridge.shared.register(webView: webView)
        context.coordinator.onConsoleLog = onConsoleLog
        context.coordinator.onNetworkEvent = onNetworkEvent
        context.coordinator.activePreviewPort = Coordinator.effectivePort(for: url)
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            context.coordinator.lastReloadToken = reloadToken
            if Coordinator.isAllowedLoopbackPreviewURL(url, expectedPort: context.coordinator.activePreviewPort) {
                webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        } else if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            webView.reload()
        }

        if let eval = jsEvalTrigger, eval.token != context.coordinator.lastEvalToken {
            context.coordinator.lastEvalToken = eval.token
            webView.evaluateJavaScript(eval.script) { result, error in
                if let error {
                    onConsoleLog(WebDevToolsLogEntry(level: "error", message: error.localizedDescription))
                } else if let result {
                    onConsoleLog(WebDevToolsLogEntry(level: "result", message: "\(result)"))
                } else {
                    onConsoleLog(WebDevToolsLogEntry(level: "result", message: "undefined"))
                }
            }
        }

        if domSnapshotToken != context.coordinator.lastDOMToken {
            context.coordinator.lastDOMToken = domSnapshotToken
            let snapJS = """
            (function() {
              var out = [];
              out.push('Title: ' + (document.title || '(none)'));
              out.push('Viewport: ' + window.innerWidth + 'x' + window.innerHeight + ' (DPR ' + (window.devicePixelRatio || 1) + ')');
              try {
                var ls = [];
                for (var i = 0; i < Math.min(localStorage.length, 15); i++) {
                  var k = localStorage.key(i);
                  ls.push('  ' + k + ' = ' + String(localStorage.getItem(k)).slice(0, 80));
                }
                out.push('localStorage (' + localStorage.length + '):' + (ls.length ? '\\n' + ls.join('\\n') : ' (empty)'));
              } catch (_) { out.push('localStorage: unavailable'); }
              out.push('Cookies: ' + (document.cookie ? document.cookie.slice(0, 200) : '(none)'));
              function walk(node, depth, lines) {
                if (!node || lines.length >= 35 || depth > 4) return;
                if (node.nodeType === 1) {
                  var tag = node.tagName.toLowerCase();
                  var idPart = node.id ? ('#' + node.id) : '';
                  var clsPart = (typeof node.className === 'string' && node.className.trim()) ? ('.' + node.className.trim().split(/\\s+/).slice(0, 2).join('.')) : '';
                  lines.push('  '.repeat(depth) + '<' + tag + idPart + clsPart + '>');
                  for (var c = 0; c < node.children.length; c++) walk(node.children[c], depth + 1, lines);
                }
              }
              var domLines = [];
              if (document.body) walk(document.body, 0, domLines);
              out.push('DOM Tree:\\n' + (domLines.join('\\n') || '(empty body)'));
              return out.join('\\n');
            })();
            """
            webView.evaluateJavaScript(snapJS) { result, error in
                if let str = result as? String {
                    onDOMSnapshot(str)
                } else if let error {
                    onDOMSnapshot("DOM Inspector error: \(error.localizedDescription)")
                }
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.configuration.userContentController.removeAllUserScripts()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "ide3012Console")
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "ide3012Network")
        LivePreviewSnapshotBridge.shared.unregisterIfCurrent(uiView)
        uiView.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        private static let maxConsoleMessageLength = 4_096
        private static let maxNetworkURLLength = 2_048
        private static let maxNetworkMethodLength = 16
        private static let maxNetworkPreviewLength = 512

        var loadedURL: URL?
        var activePreviewPort: Int?
        var lastReloadToken: Int = 0
        var lastEvalToken: Int = 0
        var lastDOMToken: Int = 0
        var onConsoleLog: (WebDevToolsLogEntry) -> Void
        var onNetworkEvent: (WebDevToolsNetworkEntry) -> Void

        init(
            onConsoleLog: @escaping (WebDevToolsLogEntry) -> Void,
            onNetworkEvent: @escaping (WebDevToolsNetworkEntry) -> Void
        ) {
            self.onConsoleLog = onConsoleLog
            self.onNetworkEvent = onNetworkEvent
        }

        static func effectivePort(for url: URL) -> Int? {
            guard url.scheme?.lowercased() == "http" else { return nil }
            let port = url.port ?? 80
            return (1...65535).contains(port) ? port : nil
        }

        static func isAllowedLoopbackPreviewURL(_ url: URL?, expectedPort: Int?) -> Bool {
            guard let url,
                  let expectedPort,
                  (1...65535).contains(expectedPort),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http",
                  let host = url.host?.lowercased(),
                  (host == "127.0.0.1" || host == "localhost"),
                  url.user == nil,
                  url.password == nil else {
                return false
            }
            let port = url.port ?? 80
            return port == expectedPort
        }

        private static func boundedPrefix(_ raw: String, maxChars: Int) -> String {
            guard raw.count > maxChars else { return raw }
            return String(raw.prefix(maxChars))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            // Cancel target="_blank" / window.open requests cleanly
            guard let targetFrame = navigationAction.targetFrame else {
                decisionHandler(.cancel)
                return
            }
            guard let requestURL = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if Self.isAllowedLoopbackPreviewURL(requestURL, expectedPort: activePreviewPort) {
                decisionHandler(.allow)
                return
            }
            let lowerAbs = requestURL.absoluteString.lowercased()
            if lowerAbs == "about:blank" {
                decisionHandler(.allow)
                return
            }
            if !targetFrame.isMainFrame, lowerAbs == "about:srcdoc" {
                decisionHandler(.allow)
                return
            }
            if requestURL.scheme?.lowercased() == "blob" {
                let abs = requestURL.absoluteString
                if abs.count > 5,
                   abs.prefix(5).lowercased() == "blob:",
                   let innerURL = URL(string: String(abs.dropFirst(5))),
                   Self.isAllowedLoopbackPreviewURL(innerURL, expectedPort: activePreviewPort) {
                    decisionHandler(.allow)
                    return
                }
            }
            if !targetFrame.isMainFrame, requestURL.scheme?.lowercased() == "data" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            return nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  Self.isAllowedLoopbackPreviewURL(message.frameInfo.request.url, expectedPort: activePreviewPort),
                  let body = message.body as? [String: Any] else {
                return
            }
            if message.name == "ide3012Console" {
                let rawLevel = ((body["level"] as? String) ?? "log").lowercased()
                let allowedLevels: Set<String> = ["log", "warn", "error", "result"]
                let level = allowedLevels.contains(rawLevel) ? rawLevel : "log"
                let text = Self.boundedPrefix((body["message"] as? String) ?? "", maxChars: Self.maxConsoleMessageLength)
                DispatchQueue.main.async { [weak self] in
                    self?.onConsoleLog(WebDevToolsLogEntry(level: level, message: text))
                }
            } else if message.name == "ide3012Network" {
                let rawMethod = ((body["method"] as? String) ?? "GET")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                let method = rawMethod.isEmpty ? "GET" : Self.boundedPrefix(rawMethod, maxChars: Self.maxNetworkMethodLength)
                let url = Self.boundedPrefix((body["url"] as? String) ?? "", maxChars: Self.maxNetworkURLLength)
                let status: Int
                if let intVal = body["status"] as? Int {
                    status = max(0, min(999, intVal))
                } else if let numVal = body["status"] as? NSNumber {
                    status = max(0, min(999, numVal.intValue))
                } else {
                    status = 0
                }
                let durationMs: Int
                if let intVal = body["durationMs"] as? Int {
                    durationMs = max(0, intVal)
                } else if let numVal = body["durationMs"] as? NSNumber {
                    durationMs = max(0, numVal.intValue)
                } else {
                    durationMs = 0
                }
                let preview = Self.boundedPrefix((body["preview"] as? String) ?? "", maxChars: Self.maxNetworkPreviewLength)
                DispatchQueue.main.async { [weak self] in
                    self?.onNetworkEvent(WebDevToolsNetworkEntry(
                        method: method,
                        url: url,
                        status: status,
                        durationMs: durationMs,
                        preview: preview
                    ))
                }
            }
        }
    }

    private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?

        init(target: WKScriptMessageHandler) {
            self.target = target
            super.init()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }
}

// Keep the live web view mounted even when only the inspector fits.
private struct WebPreviewLayout {
    let inspectorOnly: Bool
    let toolsHeight: CGFloat

    init(height: CGFloat, toolsOpen: Bool) {
        let available = max(0, height)
        inspectorOnly = toolsOpen && available < 270
        toolsHeight = toolsOpen ? (inspectorOnly ? available : min(300, available * 0.53)) : 0
    }
}

private struct StandardInputEditor: View {
    @Binding var input: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        CompatibleNavigationContainer {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $input)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .accessibilityLabel("stdin")
                Divider()
                Text(L10n.tr("Mỗi lần input() có thể đọc một dòng. Nhập đủ dữ liệu rồi Run lại; dùng terminal SSH nếu cần nhập tương tác khi chương trình đang chạy.", "Each input() can read a line. Enter all data and run again. Use an SSH terminal for interactive input."))
                    .font(.footnote).foregroundColor(.secondary)
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
            .navigationTitle("stdin").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Xong", "Done")) { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
    }
}
