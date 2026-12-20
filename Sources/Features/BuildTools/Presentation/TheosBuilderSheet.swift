import SwiftUI
import UIKit

public struct TheosBuilderSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject var theosService: TheosBuildService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var preferences: EditorPreferences
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTemplate: TheosTemplateKind = .modMenuDylib
    @State private var tweakNameInput: String = "ModMenu3012"
    @State private var packageIDInput: String = "com.dev.modmenu3012"
    @State private var bundleFilterInput: String = "com.apple.springboard"
    @State private var showTemplateCreator: Bool = false
    @State private var showPrivacyAlert: Bool = false
    @State private var showSSHQuickSheet: Bool = false
    @State private var pendingOpenTerminalAfterSSH: Bool = false
    @State private var pendingDismissAction: (() -> Void)? = nil
    @State private var templateCreatedNotice: String? = nil
    @State private var makefileSyncNotice: String? = nil
    @State private var cachedProjectRoot: URL? = nil
    @State private var cachedHasTheosProject: Bool = false

    public init(
        theosService: TheosBuildService,
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        preferences: EditorPreferences
    ) {
        self.theosService = theosService
        self.workspace = workspace
        self.sshService = sshService
        self.runner = runner
        self.preferences = preferences
    }

    private var effectiveProjectRoot: URL {
        cachedProjectRoot ?? workspace.rootURL
    }

    private func refreshTheosProjectDetection() {
        let resolved = theosService.resolveTheosProjectRoot(
            activeFileURL: workspace.activeTab?.fileURL,
            workspaceRoot: workspace.rootURL
        ) ?? workspace.rootURL
        cachedProjectRoot = resolved
        cachedHasTheosProject = theosService.isTheosWorkspace(resolved)
        theosService.refreshLocalPackages(in: resolved)
    }

    public var body: some View {
        let projectRoot = effectiveProjectRoot
        let hasTheosProject = cachedHasTheosProject

        CompatibleNavigationContainer {
            Form {
                // MARK: - 1. Workspace Status & Action
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: hasTheosProject ? "hammer.circle.fill" : "shippingbox")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(hasTheosProject ? .green : .orange)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(hasTheosProject
                                 ? preferences.tr("Đã nhận diện dự án Theos", "Theos Project Detected")
                                 : preferences.tr("Chưa có Makefile / control Theos", "No Theos Makefile / control Yet"))
                                .font(.system(size: 14, weight: .bold))
                            Text(theosService.buildStatusText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(hasTheosBuildError ? .red : .secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    if theosService.isBuilding {
                        Button(role: .destructive) {
                            theosService.cancelBuild()
                        } label: {
                            HStack {
                                ProgressView().padding(.trailing, 4)
                                Text(preferences.tr("Đang biên dịch — Bấm để huỷ", "Compiling — Tap to Cancel"))
                                    .fontWeight(.semibold)
                            }
                        }
                    } else {
                        Button {
                            triggerBuildWithConsentCheck()
                        } label: {
                            Label(
                                theosService.buildMode == .directVPSTerminal
                                    ? preferences.tr("Mở Terminal VPS & Chạy make Ngay", "Open VPS Terminal & Run make")
                                    : preferences.tr("Build .deb / .dylib Ngay", "Build .deb / .dylib Now"),
                                systemImage: theosService.buildMode == .directVPSTerminal ? "terminal" : "play.fill"
                            )
                            .font(.body.weight(.bold))
                        }
                        .disabled(!hasTheosProject && theosService.buildMode != .offlineExport)

                        if hasTheosBuildError {
                            Button {
                                triggerTheosFixWithAI()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "wrench.and.screwdriver.fill")
                                        .font(.system(size: 13, weight: .bold))
                                    Text(preferences.tr("Fix with AI — Sửa lỗi Theos & Makefile", "Fix with AI — Diagnose & Repair Theos Build"))
                                        .font(.system(size: 13.5, weight: .bold))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    LinearGradient(
                                        colors: [Color.red.opacity(0.92), Color.orange.opacity(0.88)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    ),
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text(preferences.tr("Trình Biên Dịch Theos (Không Cần Máy Jailbreak)", "Theos Compiler (No Jailbreak Required)"))
                }

                // MARK: - 2. 1-Tap Theos Tweak & Mod Menu Template Generator
                Section {
                    DisclosureGroup(isExpanded: Binding(
                        get: { showTemplateCreator || !hasTheosProject },
                        set: { showTemplateCreator = $0 }
                    )) {
                        Picker(preferences.tr("Loại mẫu", "Template Type"), selection: $selectedTemplate) {
                            ForEach(TheosTemplateKind.allCases) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }

                        Text(selectedTemplate.summary)
                            .font(.footnote)
                            .foregroundColor(.secondary)

                        TextField(preferences.tr("Tên Tweak (ví dụ: ModMenu3012)", "Tweak Name (e.g. ModMenu3012)"), text: $tweakNameInput)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)

                        TextField(preferences.tr("Bundle ID gói .deb", ".deb Package Bundle ID"), text: $packageIDInput)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)

                        TextField(L10n.tr("Lọc theo Bundle ID đích", "Target Filter Bundle ID"), text: $bundleFilterInput)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)

                        Button {
                            let root = workspace.rootURL
                            let template = selectedTemplate
                            let tweakName = tweakNameInput
                            let packageID = packageIDInput
                            let bundleFilter = bundleFilterInput
                            workspace.afterBaseline {
                                guard workspace.rootURL == root, workspace.saveAllTabs() else { return }
                                let opened = theosService.scaffoldTemplate(
                                    kind: template,
                                    tweakName: tweakName,
                                    packageID: packageID,
                                    bundleFilter: bundleFilter,
                                    in: workspace
                                )
                                if opened != nil {
                                    templateCreatedNotice = preferences.tr(
                                        "Đã tạo bộ khung \(tweakName) trong \(workspace.rootURL.lastPathComponent).",
                                        "Created {0} scaffold in {1}.", values: ["\(tweakName)", "\(workspace.rootURL.lastPathComponent)"])
                                    refreshTheosProjectDetection()
                                }
                            }
                        } label: {
                            Label(preferences.tr("Khởi Tạo Dự Án Theos 1 Chạm", "1-Tap Scaffold Theos Project"), systemImage: "doc.badge.plus")
                                .font(.body.weight(.semibold))
                        }

                        if let notice = templateCreatedNotice {
                            Text(notice)
                                .font(.footnote)
                                .foregroundColor(.green)
                        }
                    } label: {
                        Label(preferences.tr("Tạo Mẫu Tweak / Mod Menu Mới", "New Tweak / Mod Menu Template"), systemImage: "plus.square.on.square")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                }

                // MARK: - 3. Package Scheme & Build Environment
                Section(preferences.tr("Kiến Trúc & Môi Trường Biên Dịch", "Package Scheme & Build Environment")) {
                    Picker(preferences.tr("Chuẩn gói (.deb)", "Package Scheme (.deb)"), selection: $theosService.packageScheme) {
                        ForEach(TheosPackageScheme.allCases) { scheme in
                            Text(scheme.title).tag(scheme)
                        }
                    }

                    Picker(preferences.tr("Phương thức build", "Build Method"), selection: $theosService.buildMode) {
                        ForEach(TheosBuildMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Text(theosService.buildMode.subtitle)
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    if theosService.buildMode == .communityServer {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(preferences.tr("Địa chỉ Build Server", "Build Server URL"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextField("https://build.kaydus.xyz", text: $theosService.serverURL)
                                .font(.system(size: 13, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)

                            HStack(spacing: 8) {
                                Button("build.kaydus.xyz") {
                                    theosService.serverURL = TheosBuildService.defaultServerURL
                                }
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                                .buttonStyle(.plain)

                                Spacer()

                                Button(preferences.tr("Kiểm tra", "Check")) {
                                    Task { await theosService.checkServerHealth() }
                                }
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
                                .buttonStyle(.plain)
                            }
                        }

                        if let health = theosService.serverHealthSummary {
                            Text(health)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(health.hasPrefix("Online") ? .green : .orange)
                        }

                        Text(preferences.tr(
                            "Hỗ trợ dự án tới 300 MB: chia khối SHA-256 thông minh, lần build sau chỉ gửi file vừa sửa và giữ cache .theos (thường xong trong 1–3 giây).",
                            "Supports projects up to 300 MB via smart SHA-256 delta chunks & persistent .theos cache (repeat builds typically finish in 1–3s)."
                        ))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)

                        Toggle(preferences.tr("Build sạch lại từ đầu (Xoá cache .theos lần tới)", "Clean Rebuild Next Time (Clear .theos Cache)"), isOn: $theosService.cleanBuildOnServer)
                            .font(.system(size: 12))

                        Toggle(preferences.tr("Tôi đồng ý gửi tạm mã nguồn tới sandbox để biên dịch", "I consent to send temporary source code to sandbox for compilation"), isOn: $theosService.hasAcceptedPrivacyConsent)
                            .font(.system(size: 12.5))
                    } else if theosService.buildMode == .directVPSTerminal || theosService.buildMode == .privateSSHVPS {
                        let mountedPath = sshService.remoteDirectoryBound(to: projectRoot)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: sshService.isConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundColor(sshService.isConnected ? .green : .orange)
                                Text(sshService.isConnected
                                     ? (mountedPath != nil
                                        ? preferences.tr("Đang mở trực tiếp từ VPS: \(mountedPath ?? "") (0 KB upload)", "Mounted live on VPS: {0} (0 KB upload)", values: ["\(mountedPath ?? "")"])
                                        : preferences.tr("Đã nối SSH: \(sshService.connectedProfile?.host ?? "VPS") (Đồng bộ delta & cache .theos)", "SSH Connected: {0} (Delta sync + .theos cache)", values: ["\(sshService.connectedProfile?.host ?? "VPS")"]))
                                     : preferences.tr("Chưa kết nối SSH tới Linux VPS", "Linux VPS SSH Not Connected"))
                                    .font(.system(size: 12))
                            }

                            IDEActionButton(prominence: .secondary, tint: .accentColor, compact: true) {
                                showSSHQuickSheet = true
                            } label: {
                                Image(systemName: "server.rack")
                                Text(preferences.tr("Gắn / Chọn VPS Linux & Mở Dự Án Từ VPS", "Attach Linux VPS & Mount VPS Folder"))
                            }
                        }
                    }
                }

                // MARK: - 3.5 Makefile Path Guide & Auto Sync
                Section(preferences.tr("Đường Dẫn Makefile & Đồng Bộ File Nguồn", "Makefile Paths & Source Auto-Sync")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(preferences.tr(
                            "• Giữ nguyên biến $(THEOS) & $(THEOS_MAKE_PATH) (hệ thống tự trỏ đúng Theos SDK khi build, KHÔNG sửa thành /var/theos).",
                            "• Keep $(THEOS) & $(THEOS_MAKE_PATH) unchanged (cloud/VPS sets them automatically — never hardcode local paths)."
                        ))
                        Text(preferences.tr(
                            "• Bạn chỉ cần sửa dòng <TenTweak>_FILES = Tweak.xm ... (đường dẫn tương đối tính từ thư mục chứa Makefile) và thêm -I./ThuMucHeader vào _CFLAGS nếu có folder header.",
                            "• Only edit <Tweak>_FILES = Tweak.xm ... (relative to Makefile folder) and add -I./Headers to _CFLAGS for subfolder headers."
                        ))
                    }
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                    Button {
                        makefileSyncNotice = theosService.syncMakefileSourceFiles(
                            in: workspace,
                            projectRoot: projectRoot,
                            isEnglish: preferences.appLanguage != .vietnamese
                        )
                        refreshTheosProjectDetection()
                    } label: {
                        Label(
                            preferences.tr("Tự động quét & điền _FILES vào Makefile", "Auto-Scan & Sync _FILES into Makefile"),
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.body.weight(.semibold))
                    }
                    .disabled(!hasTheosProject)

                    Button {
                        let fm = FileManager.default
                        let targetURL = ["GNUmakefile", "Makefile"]
                            .map { projectRoot.appendingPathComponent($0) }
                            .first(where: { fm.fileExists(atPath: $0.path) })
                        if let targetURL {
                            workspace.openFile(at: targetURL)
                            dismiss()
                        }
                    } label: {
                        Label(
                            preferences.tr("Mở file Makefile để sửa", "Open Makefile in Editor"),
                            systemImage: "doc.text"
                        )
                    }
                    .disabled(!hasTheosProject)

                    if let notice = makefileSyncNotice {
                        Text(notice)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.green)
                    }
                }

                // MARK: - 4. Compiled Artifacts (.deb / .dylib)
                Section(preferences.tr("Sản Phẩm Đã Biên Dịch (packages/)", "Compiled Artifacts (packages/)")) {
                    if sshService.isConnected {
                        IDEActionButton(prominence: .secondary, tint: .blue, compact: true) {
                            Task {
                                await theosService.pullCompiledArtifactsFromVPS(
                                    localWorkspaceRoot: projectRoot,
                                    sshService: sshService,
                                    runner: runner
                                ) {
                                    workspace.reloadTree()
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                            Text(preferences.tr("Lấy .deb / .dylib Từ VPS Về packages/", "Pull .deb / .dylib From VPS to packages/"))
                        }
                    }

                    if theosService.downloadedArtifacts.isEmpty {
                        Text(preferences.tr("Chưa có file .deb hoặc .dylib nào trong thư mục packages/.", "No .deb or .dylib artifacts in packages/ yet."))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(theosService.downloadedArtifacts) { item in
                            HStack {
                                Image(systemName: item.name.hasSuffix(".deb") ? "shippingbox.fill" : "cpu")
                                    .foregroundColor(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    Text(item.formattedSize)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                CompatibleFileShareButton(item: item.localURL) {
                                    Label(preferences.tr("Xuất", "Export"), systemImage: "square.and.arrow.up")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.blue)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(Color.blue.opacity(0.14)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // MARK: - 5. Live Build Log
                if !theosService.buildLog.isEmpty {
                    Section {
                        if hasTheosBuildError {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.red)
                                Text(preferences.tr("Phát hiện lỗi biên dịch Theos", "Theos compiler error detected"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.red)
                                Spacer()
                                Button {
                                    triggerTheosFixWithAI()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "wrench.and.screwdriver.fill")
                                            .font(.system(size: 10.5, weight: .bold))
                                        Text(preferences.tr("Fix with AI", "Fix with AI"))
                                            .font(.system(size: 11, weight: .bold))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor, in: Capsule())
                                    .foregroundColor(.white)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        ScrollView {
                            Text(theosService.buildLog)
                                .font(.system(size: 10.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 140, maxHeight: 240)
                    } header: {
                        Text(preferences.tr("Nhật Ký Biên Dịch", "Build Log"))
                    }
                }
            }
            .navigationTitle(L10n.tr("Tinh chỉnh Theos và menu mod", "Theos Tweak & Mod Menu"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) { dismiss() }
                }
            }
            .onAppear {
                refreshTheosProjectDetection()
            }
            .onChange(of: workspace.rootURL) { _ in
                refreshTheosProjectDetection()
            }
            .onChange(of: workspace.activeTabID) { _ in
                refreshTheosProjectDetection()
            }
            .sheet(isPresented: $showSSHQuickSheet, onDismiss: {
                guard pendingOpenTerminalAfterSSH else { return }
                pendingOpenTerminalAfterSSH = false
                let openTerminal = theosService.onOpenTerminalForLiveMake
                pendingDismissAction = { openTerminal?() }
                dismiss()
            }) {
                SSHQuickTerminalSheet(
                    sshService: sshService,
                    workspace: workspace,
                    theosService: theosService,
                    runner: runner,
                    preferences: preferences
                ) {
                    pendingOpenTerminalAfterSSH = true
                    showSSHQuickSheet = false
                }
            }
            .onDisappear {
                guard let action = pendingDismissAction else { return }
                pendingDismissAction = nil
                guard !appInteractions.isLocked() else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    guard !appInteractions.isLocked() else { return }
                    action()
                }
            }
            .alert(preferences.tr("Quyền Riêng Tư Khi Build Từ Xa", "Remote Build Privacy Notice"), isPresented: $showPrivacyAlert) {
                Button(preferences.tr("Đồng ý & Build", "Agree & Build")) {
                    theosService.hasAcceptedPrivacyConsent = true
                    executeBuild()
                }
                Button(preferences.tr("Chuyển sang Offline .zip", "Switch to Offline .zip"), role: .cancel) {
                    theosService.buildMode = .offlineExport
                }
            } message: {
                Text(preferences.tr(
                    "Mã nguồn dự án Theos của bạn sẽ được nén tạm thời và gửi qua HTTPS tới container Docker cách ly (--network none, không có Internet, tự xoá hoàn toàn sau khi biên dịch và giữ kết quả tối đa 15 phút). Bạn có thể chuyển sang VPS SSH cá nhân hoặc Offline GitHub Actions bất kỳ lúc nào.",
                    "Your Theos project source will be temporarily archived and sent over HTTPS to an isolated Docker container (--network none, no Internet access, source deleted immediately after build, artifacts auto-expire in 15 minutes). You can switch to Private SSH VPS or Offline GitHub Actions anytime."
                ))
            }
        }
    }

    private func triggerBuildWithConsentCheck() {
        if (theosService.buildMode == .directVPSTerminal || theosService.buildMode == .privateSSHVPS) && !sshService.isConnected {
            showSSHQuickSheet = true
            return
        }
        if theosService.buildMode == .communityServer && !theosService.hasAcceptedPrivacyConsent {
            showPrivacyAlert = true
        } else {
            executeBuild()
        }
    }

    private func executeBuild() {
        if workspace.baselineLoad != nil && workspace.openTabs.contains(where: { $0.isDirty }) {
            let root = workspace.rootURL
            workspace.afterBaseline {
                guard workspace.rootURL == root else { return }
                executeBuild()
            }
            return
        }
        guard workspace.saveAllTabs() else { return }
        let shouldDismissToTerminal = (theosService.buildMode == .directVPSTerminal && sshService.isConnected)
        theosService.startBuild(
            workspaceRoot: effectiveProjectRoot,
            sshService: sshService,
            runner: runner,
            workspace: workspace,
            onWorkspaceChanged: { [weak workspace] in
                workspace?.reloadTree()
            }
        )
        if shouldDismissToTerminal {
            dismiss()
        }
    }

    private var hasTheosBuildError: Bool {
        guard !theosService.isBuilding else { return false }
        let status = theosService.buildStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
        if status.hasPrefix("Thành công (VPS):")
            || status.hasPrefix("Thành công")
            || status.hasPrefix("Đã xuất ")
            || status.localizedCaseInsensitiveContains("succeeded") {
            return false
        }
        let statusFailureMarkers = ["thất bại", "báo lỗi", "lỗi", "failed", "error", "exit "]
        if statusFailureMarkers.contains(where: { status.localizedCaseInsensitiveContains($0) }) {
            return true
        }
        let logTail = String(theosService.buildLog.suffix(6_000))
        guard !logTail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let logFailureMarkers = [
            "error:", "fatal error:", "clang: error", "undefined symbol",
            "*** [", "No such file or directory", "failed", "mã lỗi", "Build thất bại"
        ]
        return logFailureMarkers.contains(where: { logTail.localizedCaseInsensitiveContains($0) })
    }

    private func triggerTheosFixWithAI() {
        let projectName = effectiveProjectRoot.lastPathComponent
        let rawLog = theosService.buildLog.trimmingCharacters(in: .whitespacesAndNewlines)
        let logSnippet = rawLog.isEmpty
            ? theosService.buildStatusText
            : String(rawLog.suffix(4_500))
        let prompt = """
        /fix Theos build failed for project `\(projectName)` (scheme: \(theosService.packageScheme.rawValue), status: \(theosService.buildStatusText)).
        Theos compiler error logs (last 4,500 chars):
        ```
        \(logSnippet)
        ```
        Diagnose the compiler, Logos, linker, or Makefile error, fix the Tweak/source/Makefile files in the workspace, and re-verify the Theos build.
        """
        let workspaceRootPath = workspace.rootURL.path
        pendingDismissAction = {
            NotificationCenter.default.post(
                name: Notification.Name("3012.fixWithAI"),
                object: prompt,
                userInfo: [
                    "prompt": prompt,
                    "workspaceRoot": workspaceRootPath
                ]
            )
        }
        dismiss()
    }
}
