import SafariServices
import SwiftUI
import UIKit

private struct GitHubSafariURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct InAppSafariBrowserView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.dismissButtonStyle = .done
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

private enum GitHubRepoFilterMode: Int, CaseIterable, Identifiable {
    case all = 0
    case privateOnly = 1
    case publicOnly = 2
    case orgOnly = 3
    case starred = 4

    var id: Int { rawValue }

    var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .privateOnly: return "lock.fill"
        case .publicOnly: return "globe"
        case .orgOnly: return "building.2.fill"
        case .starred: return "star.fill"
        }
    }

    func title(using preferences: EditorPreferences) -> String {
        switch self {
        case .all: return preferences.tr("Tất cả", "All")
        case .privateOnly: return "Private"
        case .publicOnly: return "Public"
        case .orgOnly: return "Org"
        case .starred: return "Starred"
        }
    }
}

public struct GitHubAccountAndReposSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var githubAuth: GitHubAccountService
    @ObservedObject var gitService: GitService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var preferences: EditorPreferences

    @State private var selectedTab: Int
    @State private var patInput: String = ""
    @State private var showCustomOAuthConfig: Bool = false
    @State private var safariTarget: GitHubSafariURLItem? = nil

    // Repositories Tab State
    @State private var repoSearchText: String = ""
    @State private var repoFilter: GitHubRepoFilterMode = .all
    @State private var quickCloneInput: String = ""
    @State private var selectedBranchMap: [String: String] = [:]
    @State private var repoBranchesMap: [String: [String]] = [:]
    @State private var loadingBranchesFor: String? = nil
    @State private var cloningRepoName: String? = nil

    // Publish & PR Tab State
    @State private var publishRepoName: String = ""
    @State private var publishDescription: String = ""
    @State private var publishIsPrivate: Bool = true
    @State private var publishedRepoURLString: String? = nil

    @State private var prTitleInput: String = ""
    @State private var prBodyInput: String = ""
    @State private var prBaseBranch: String = "main"
    @State private var createdPRURLString: String? = nil

    // Actions CI & Releases Tab State
    @State private var ciRepoInput: String = ""
    @State private var ciRuns: [GitHubWorkflowRun] = []
    @State private var ciReleases: [GitHubReleaseItem] = []
    @State private var isLoadingCI: Bool = false
    @State private var ciStatusMessage: String? = nil
    @State private var ciErrorMessage: String? = nil

    // Pull Requests & Issues Pro Tab State
    @State private var prSubMode: Int = 0 // 0 = PRs, 1 = Issues
    @State private var prStateFilter: String = "open"
    @State private var pullRequests: [GitHubPullRequestItem] = []
    @State private var issues: [GitHubIssueItem] = []
    @State private var isLoadingPRs: Bool = false
    @State private var prStatusMessage: String? = nil
    @State private var prErrorMessage: String? = nil
    @State private var selectedPRForReview: GitHubPullRequestItem? = nil
    @State private var selectedPRFiles: [GitHubPRFileChange] = []
    @State private var isLoadingPRFiles: Bool = false
    @State private var prReviewComment: String = ""
    @State private var prMergeMethod: GitHubMergeMethod = .squash
    @State private var newIssueTitle: String = ""
    @State private var newIssueBody: String = ""
    @State private var isSubmittingPROrIssue: Bool = false

    public init(
        githubAuth: GitHubAccountService,
        gitService: GitService,
        workspace: WorkspaceManager,
        liveServer: LiveServerService,
        preferences: EditorPreferences,
        initialTab: Int = 0
    ) {
        self.githubAuth = githubAuth
        self.gitService = gitService
        self.workspace = workspace
        self.liveServer = liveServer
        self.preferences = preferences
        _selectedTab = State(initialValue: min(max(0, initialTab), 4))
    }

    public var body: some View {
        CompatibleNavigationContainer {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                githubTabPill(tag: 0, icon: "person.crop.circle", title: preferences.tr("Tài khoản", "Account"))
                                githubTabPill(tag: 1, icon: "folder", title: "Repos")
                                githubTabPill(tag: 2, icon: "square.and.arrow.up", title: "Publish")
                                githubTabPill(tag: 3, icon: "gearshape.2", title: "Actions CI")
                                githubTabPill(tag: 4, icon: "arrow.triangle.pull", title: "PR / Issues")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                        Divider()
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground))

                    if selectedTab == 0 {
                        accountsTabView
                    } else if selectedTab == 1 {
                        repositoriesTabView
                    } else if selectedTab == 2 {
                        publishAndPRTabView
                    } else if selectedTab == 3 {
                        actionsAndReleasesTabView
                    } else {
                        prAndIssuesTabView
                    }
                }
            }
            .navigationTitle("GitHub Integration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .sheet(item: $safariTarget) { item in
                InAppSafariBrowserView(url: item.url)
                    .ignoresSafeArea()
            }
            .sheet(item: $selectedPRForReview) { pr in
                prReviewDetailSheet(pr: pr)
            }
            .onAppear {
                if publishRepoName.isEmpty {
                    let sanitized = workspace.workspaceDisplayName
                        .replacingOccurrences(of: " ", with: "-")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    publishRepoName = sanitized.isEmpty ? "my-3012-project" : sanitized
                }
                if githubAuth.isSignedIn && githubAuth.repositories.isEmpty && !githubAuth.isLoadingRepos {
                    Task { @MainActor () -> Void in
                        await githubAuth.refreshRepositories(reset: true)
                    }
                }
                Task { @MainActor () -> Void in
                    await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: nil)
                    if ciRepoInput.isEmpty, let parsed = parseOwnerRepo(gitService.remoteOriginURL) {
                        ciRepoInput = "\(parsed.0)/\(parsed.1)"
                    }
                    if selectedTab == 3 && !ciRepoInput.isEmpty && ciRuns.isEmpty {
                        await loadActionsAndReleases()
                    } else if selectedTab == 4 && !ciRepoInput.isEmpty && pullRequests.isEmpty && issues.isEmpty {
                        await loadPRsAndIssues()
                    }
                }
            }
            .onChange(of: selectedTab) { tab in
                if tab == 3 {
                    if ciRepoInput.isEmpty, let parsed = parseOwnerRepo(gitService.remoteOriginURL) {
                        ciRepoInput = "\(parsed.0)/\(parsed.1)"
                    }
                    if !ciRepoInput.isEmpty && ciRuns.isEmpty && !isLoadingCI {
                        Task { await loadActionsAndReleases() }
                    }
                } else if tab == 4 {
                    if ciRepoInput.isEmpty, let parsed = parseOwnerRepo(gitService.remoteOriginURL) {
                        ciRepoInput = "\(parsed.0)/\(parsed.1)"
                    }
                    if !ciRepoInput.isEmpty && pullRequests.isEmpty && issues.isEmpty && !isLoadingPRs {
                        Task { await loadPRsAndIssues() }
                    }
                }
            }
        }
    }

    // MARK: - Tab 0: GitHub Account & OAuth / PAT
    private var accountsTabView: some View {
        Form {
            if let err = githubAuth.errorMessage, !err.isEmpty {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundColor(.orange)
                    }
                }
            }

            if !githubAuth.statusMessage.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(githubAuth.statusMessage)
                            .font(.system(size: 12.5))
                            .foregroundColor(.primary)
                    }
                }
            }

            if !githubAuth.accounts.isEmpty {
                Section(preferences.tr("Tài khoản GitHub Đang Kết Nối", "Connected GitHub Accounts")) {
                    ForEach(githubAuth.accounts) { acct in
                        let isActive = (acct.id == githubAuth.activeAccount?.id)
                        HStack(spacing: 10) {
                            Button {
                                githubAuth.switchActiveAccount(to: acct.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isActive ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                                        .font(.system(size: 22))
                                        .foregroundColor(isActive ? .green : .secondary)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("@\(acct.login)")
                                                .font(.system(size: 14, weight: .bold))
                                                .foregroundColor(.primary)

                                            HStack(spacing: 3.5) {
                                                Image(systemName: acct.hasPrivateRepoAccess ? "lock.fill" : "globe")
                                                    .font(.system(size: 9.5, weight: .bold))
                                                Text(acct.hasPrivateRepoAccess ? "Private + Public" : "Public Only")
                                                    .font(.system(size: 10, weight: .bold))
                                            }
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background((acct.hasPrivateRepoAccess ? Color.green : Color.orange).opacity(0.16))
                                            .foregroundColor(acct.hasPrivateRepoAccess ? .green : .orange)
                                            .cornerRadius(4)
                                        }

                                        if !acct.name.isEmpty && acct.name != acct.login {
                                            Text("\(acct.name) • \(acct.email)")
                                                .font(.system(size: 11.5))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        } else {
                                            Text(acct.email)
                                                .font(.system(size: 11.5))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }

                                        Text("Scopes: \(acct.scopesSummary)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .buttonStyle(.borderless)

                            Spacer()

                            Button {
                                githubAuth.signOutAccount(id: acct.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 3)
                    }

                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        selectedTab = 1
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.branch")
                            Text(preferences.tr("Mở Kho Repo (Private & Public)", "Browse Private & Public Repos"))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                switch githubAuth.deviceFlowState {
                case .idle:
                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        githubAuth.startDeviceFlow()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "safari")
                            Text(preferences.tr("Đăng nhập 1-Chạm qua GitHub Browser", "1-Tap Sign In via GitHub Browser"))
                        }
                    }
                    .padding(.vertical, 2)

                case .requestingCode:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(preferences.tr("Đang lấy mã xác nhận từ GitHub...", "Requesting GitHub device code..."))
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }

                case .awaitingUser(let userCode, let verificationURI, _):
                    VStack(alignment: .leading, spacing: 10) {
                        Text(preferences.tr(
                            "Bước 1: Mã đã tự copy vào Clipboard. Bước 2: Mở GitHub & dán mã để cấp quyền:",
                            "Step 1: Code copied to clipboard. Step 2: Open GitHub and enter this code:"
                        ))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                        HStack {
                            Text(userCode)
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .foregroundColor(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.blue.opacity(0.14))
                                .cornerRadius(8)

                            Spacer()

                            IDEPillButton(prominence: .secondary, tint: .blue) {
                                UIPasteboard.general.string = userCode
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                    Text(preferences.tr("Copy Mã", "Copy"))
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true, compact: true) {
                                if let target = URL(string: verificationURI) {
                                    safariTarget = GitHubSafariURLItem(url: target)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "safari")
                                    Text(preferences.tr("Mở GitHub Xác nhận", "Authorize GitHub"))
                                }
                            }

                            IDEActionButton(prominence: .destructive, tint: .red, fullWidth: true, compact: true) {
                                githubAuth.cancelDeviceFlow()
                            } label: {
                                Text(preferences.tr("Hủy", "Cancel"))
                            }
                        }

                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.85)
                            Text(preferences.tr("Đang chờ bạn xác nhận trên trình duyệt...", "Waiting for GitHub browser authorization..."))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                case .authorized(let login):
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(preferences.tr("Đã kết nối thành công @\(login)!", "Successfully authorized @\(login)!"))
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        IDEPillButton(prominence: .secondary, tint: .blue) {
                            githubAuth.deviceFlowState = .idle
                            githubAuth.startDeviceFlow()
                        } label: {
                            Text(preferences.tr("Đăng nhập thêm", "Add Another"))
                        }
                    }

                case .failed(let reason):
                    VStack(alignment: .leading, spacing: 8) {
                        Text(reason)
                            .font(.system(size: 12.5))
                            .foregroundColor(.orange)
                        IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true, compact: true) {
                            githubAuth.startDeviceFlow()
                        } label: {
                            Text(preferences.tr("Thử lại Device Flow", "Retry Device Flow"))
                        }
                    }
                }

                DisclosureGroup(
                    preferences.tr("OAuth Client ID riêng (Tùy chọn)", "Custom OAuth Client ID (Optional)"),
                    isExpanded: $showCustomOAuthConfig
                ) {
                    TextField("Iv1... hoặc client_id GitHub OAuth App", text: $githubAuth.customOAuthClientID)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                .font(.system(size: 12.5))
            } header: {
                Text(preferences.tr("Đăng nhập Nhanh (OAuth Device Flow)", "Quick Browser Login (OAuth Device Flow)"))
            } footer: {
                Text(preferences.tr(
                    "Hoạt động 100% với mọi chứng chỉ .p12 / TrollStore, không phụ thuộc redirect URI hệ thống.",
                    "Works reliably under any .p12 / TrollStore signing profile without system redirect URI restrictions."
                ))
            }

            Section {
                SecureField("ghp_... hoặc github_pat_...", text: $patInput)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                HStack(spacing: 8) {
                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true, compact: true) {
                        let candidate = patInput
                        Task { @MainActor () -> Void in
                            let ok = await githubAuth.signInWithToken(candidate, authKind: "pat")
                            if ok {
                                patInput = ""
                            }
                        }
                    } label: {
                        if githubAuth.isAuthenticating {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.75)
                                Text(preferences.tr("Đang kiểm tra...", "Verifying..."))
                            }
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                Text(preferences.tr("Đăng nhập Token", "Sign In Token"))
                            }
                        }
                    }
                    .disabled(githubAuth.isAuthenticating || patInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                        if let createTokenURL = URL(string: "https://github.com/settings/tokens/new?description=3012%20Mobile%20IDE&scopes=repo,read:org,user:email,workflow,gist") {
                            safariTarget = GitHubSafariURLItem(url: createTokenURL)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "safari")
                            Text(preferences.tr("Tạo Token 1-Chạm", "Create Token"))
                        }
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Personal Access Token (Classic & Fine-grained)")
            } footer: {
                Text(preferences.tr(
                    "Token được mã hóa an toàn trong iOS Keychain. Chọn đủ quyền 'repo' (Classic) hoặc 'Contents: Read & Write' (Fine-grained) để Clone & Push Private Repo.",
                    "Tokens are stored securely in iOS Keychain. Grant 'repo' (Classic) or 'Contents: Read & Write' (Fine-grained) for full Private Repo Clone & Push."
                ))
            }
        }
    }

    // MARK: - Tab 1: Paginated Private/Public Repo Browser + Branch Clone
    private var filteredRepos: [GitHubRepoItem] {
        let baseList: [GitHubRepoItem] = (repoFilter == .starred) ? githubAuth.starredRepositories : githubAuth.repositories
        let query = repoSearchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return baseList.filter { item in
            switch repoFilter {
            case .all, .starred:
                break
            case .privateOnly:
                if !item.isPrivate { return false }
            case .publicOnly:
                if item.isPrivate { return false }
            case .orgOnly:
                if !item.isOrganizationRepo { return false }
            }

            if query.isEmpty { return true }
            return item.fullName.localizedCaseInsensitiveContains(query)
                || item.description.localizedCaseInsensitiveContains(query)
                || item.language.localizedCaseInsensitiveContains(query)
        }
    }

    private var repositoriesTabView: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField(
                            preferences.tr("Tìm repo theo tên, ngôn ngữ...", "Search repos by name, language..."),
                            text: $repoSearchText
                        )
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                        if !repoSearchText.isEmpty {
                            Button {
                                repoSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(8)

                    if githubAuth.isSignedIn {
                        IDEPillButton(prominence: .secondary, tint: .blue) {
                            Task { @MainActor () -> Void in
                                await githubAuth.refreshRepositories(reset: true)
                            }
                        } label: {
                            if githubAuth.isLoadingRepos {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                        }
                        .disabled(githubAuth.isLoadingRepos)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(GitHubRepoFilterMode.allCases) { mode in
                            Button {
                                repoFilter = mode
                            } label: {
                                HStack(spacing: 4.5) {
                                    Image(systemName: mode.systemImage)
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(mode.title(using: preferences))
                                        .font(.system(size: 11.5, weight: repoFilter == mode ? .bold : .medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(repoFilter == mode ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground))
                                .foregroundColor(repoFilter == mode ? .white : .primary)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !gitService.statusBanner.isEmpty {
                    Text(gitService.statusBanner)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            List {
                if !githubAuth.isSignedIn {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(preferences.tr(
                                "Kết nối Tài khoản GitHub để tự động tải toàn bộ Private & Public Repositories của bạn.",
                                "Connect your GitHub Account to automatically list all of your Private & Public Repositories."
                            ))
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)

                            IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                                selectedTab = 0
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "person.crop.circle.badge.checkmark")
                                    Text(preferences.tr("Kết nối Tài khoản GitHub Ngay", "Connect GitHub Account"))
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section(preferences.tr("Clone Nhanh Theo Link / Tên Repo", "Quick Clone by URL / owner/repo")) {
                    HStack(spacing: 8) {
                        TextField("owner/repo hoặc https://github.com/...", text: $quickCloneInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)

                        IDEPillButton(prominence: .prominent, tint: .blue) {
                            let target = quickCloneInput
                            cloningRepoName = target
                            Task { @MainActor () -> Void in
                                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                                if let cloned = await gitService.cloneGitHubRepository(repoInput: target, into: docs) {
                                    workspace.switchWorkspaceFolder(to: cloned)
                                    liveServer.updateRootDirectory(cloned)
                                    dismiss()
                                }
                                cloningRepoName = nil
                            }
                        } label: {
                            Text(preferences.tr("Clone", "Clone"))
                                .font(.system(size: 12.5, weight: .bold))
                        }
                        .disabled(gitService.isBusy || quickCloneInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if githubAuth.isSignedIn {
                    Section(preferences.tr("Danh sách Kho Repo (\(filteredRepos.count))", "Repositories (\(filteredRepos.count))")) {
                        if githubAuth.isLoadingRepos && filteredRepos.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(preferences.tr("Đang tải toàn bộ repo từ GitHub...", "Loading repositories from GitHub..."))
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                            }
                        } else if filteredRepos.isEmpty {
                            Text(preferences.tr("Không có repository nào khớp bộ lọc.", "No matching repositories found."))
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(filteredRepos) { repo in
                                repoRowView(repo)
                            }

                            if repoFilter != .starred && githubAuth.hasMoreRepoPages {
                                IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                                    Task { @MainActor () -> Void in
                                        await githubAuth.refreshRepositories(reset: false)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        if githubAuth.isLoadingRepos {
                                            ProgressView().scaleEffect(0.75)
                                        }
                                        Text(preferences.tr("Tải thêm Repository...", "Load More Repositories..."))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func repoRowView(_ repo: GitHubRepoItem) -> some View {
        let selectedBranch = selectedBranchMap[repo.fullName] ?? repo.defaultBranch
        let branches = repoBranchesMap[repo.fullName] ?? [repo.defaultBranch]
        let isCloningThis = (cloningRepoName == repo.fullName && gitService.isBusy)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: repo.isPrivate ? "lock.fill" : "globe")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(repo.isPrivate ? .orange : .blue)

                Text(repo.fullName)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Spacer()

                if repo.isPrivate {
                    Text("Private")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16))
                        .foregroundColor(.orange)
                        .cornerRadius(4)
                }
            }

            if !repo.description.isEmpty {
                Text(repo.description)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                if !repo.language.isEmpty {
                    Text(repo.language)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                if repo.stargazersCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Color(red: 0.78, green: 0.54, blue: 0.0))
                        Text("\(repo.stargazersCount)")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Menu {
                    ForEach(branches, id: \.self) { branch in
                        Button {
                            selectedBranchMap[repo.fullName] = branch
                        } label: {
                            if branch == selectedBranch {
                                Label(branch, systemImage: "checkmark")
                            } else {
                                Text(branch)
                            }
                        }
                    }
                    Divider()
                    Button {
                        loadingBranchesFor = repo.fullName
                        Task { @MainActor () -> Void in
                            let fetched = await githubAuth.fetchBranches(owner: repo.ownerLogin, repo: repo.name)
                            if !fetched.isEmpty {
                                repoBranchesMap[repo.fullName] = fetched
                            }
                            loadingBranchesFor = nil
                        }
                    } label: {
                        Label(preferences.tr("Tải tất cả nhánh", "Load All Branches"), systemImage: "arrow.clockwise")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5))
                        if loadingBranchesFor == repo.fullName {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Text(selectedBranch)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.secondary.opacity(0.22), lineWidth: 0.6)
                    )
                    .cornerRadius(6)
                }
                .buttonStyle(.borderless)

                IDEPillButton(prominence: .prominent, tint: .blue) {
                    cloningRepoName = repo.fullName
                    Task { @MainActor () -> Void in
                        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        if let cloned = await gitService.cloneGitHubRepository(
                            repoInput: repo.fullName,
                            into: docs,
                            branchOverride: selectedBranch
                        ) {
                            workspace.switchWorkspaceFolder(to: cloned)
                            liveServer.updateRootDirectory(cloned)
                            dismiss()
                        }
                        cloningRepoName = nil
                    }
                } label: {
                    if isCloningThis {
                        HStack(spacing: 4) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.7)
                            Text("Clone...")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                    } else {
                        HStack(spacing: 5) {
                            Image(systemName: "icloud.and.arrow.down")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(preferences.tr("Clone & Mở", "Clone & Open"))
                                .font(.system(size: 11.5, weight: .bold))
                        }
                    }
                }
                .layoutPriority(2)
                .disabled(gitService.isBusy)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Tab 2: Publish Workspace & Quick Pull Request
    private var publishAndPRTabView: some View {
        Form {
            Section {
                if !githubAuth.isSignedIn {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(preferences.tr(
                            "Vui lòng kết nối Tài khoản GitHub trước khi tạo Repository hoặc Pull Request.",
                            "Connect your GitHub Account before publishing a workspace or creating a Pull Request."
                        ))
                        .font(.system(size: 12.5))
                        .foregroundColor(.orange)

                        IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                            selectedTab = 0
                        } label: {
                            Text(preferences.tr("Đi tới Đăng nhập GitHub", "Go to GitHub Sign In"))
                        }
                    }
                } else {
                    HStack {
                        Text(preferences.tr("Workspace hiện tại", "Active Workspace"))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(workspace.workspaceDisplayName)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                    }

                    TextField(
                        preferences.tr("Tên Repository mới (vd: my-app)", "New repository name"),
                        text: $publishRepoName
                    )
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                    TextField(
                        preferences.tr("Mô tả ngắn (tùy chọn)", "Short description (optional)"),
                        text: $publishDescription
                    )
                    .font(.system(size: 13))

                    Toggle(isOn: $publishIsPrivate) {
                        HStack(spacing: 6) {
                            Image(systemName: publishIsPrivate ? "lock.fill" : "globe")
                                .foregroundColor(publishIsPrivate ? .orange : .blue)
                            Text(preferences.tr("Private Repository (Chỉ mình bạn xem)", "Private Repository"))
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }

                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        guard workspace.saveAllTabs() else { return }
                        let name = publishRepoName
                        let desc = publishDescription
                        let isPriv = publishIsPrivate
                        Task { @MainActor () -> Void in
                            let ok = await gitService.publishWorkspaceToNewRepo(
                                name: name,
                                description: desc,
                                isPrivate: isPriv,
                                workspaceRoot: workspace.rootURL
                            )
                            if ok {
                                workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                let rawURL = gitService.remoteOriginURL
                                publishedRepoURLString = rawURL.hasSuffix(".git") ? String(rawURL.dropLast(4)) : rawURL
                            }
                        }
                    } label: {
                        if gitService.isBusy {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.8)
                                Text(preferences.tr("Đang tạo Repo & Push Code...", "Creating Repo & Pushing..."))
                            }
                        } else {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.up.to.line")
                                Text(preferences.tr("Tạo Repo & Push Toàn Bộ Code", "Create Repo & Push Workspace"))
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .disabled(gitService.isBusy || publishRepoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let repoLink = publishedRepoURLString, let url = URL(string: repoLink) {
                        IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                            safariTarget = GitHubSafariURLItem(url: url)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "safari")
                                Text(preferences.tr("Mở Repo vừa tạo trên GitHub", "Open Repository on GitHub"))
                            }
                        }
                    }
                }
            } header: {
                Text(preferences.tr("Đưa Dự Án Lên GitHub (Publish)", "Publish Local Workspace to GitHub"))
            }

            if !gitService.remoteOriginURL.isEmpty {
                Section {
                    HStack {
                        Text("Remote")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(gitService.remoteOriginURL)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    TextField(preferences.tr("Tiêu đề Pull Request...", "Pull Request title..."), text: $prTitleInput)
                        .font(.system(size: 13))

                    TextField(preferences.tr("Nhánh đích (Base branch, vd: main)", "Base branch (e.g. main)"), text: $prBaseBranch)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    TextField(preferences.tr("Mô tả thay đổi...", "Description..."), text: $prBodyInput)
                        .font(.system(size: 12.5))

                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        let title = prTitleInput
                        let body = prBodyInput
                        let base = prBaseBranch
                        Task { @MainActor () -> Void in
                            if let prURL = await gitService.createPullRequest(
                                title: title,
                                body: body,
                                head: gitService.currentBranch,
                                base: base
                            ) {
                                createdPRURLString = prURL
                                prTitleInput = ""
                                prBodyInput = ""
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.branch")
                            Text(preferences.tr("Tạo Pull Request (\(gitService.currentBranch) -> \(prBaseBranch))", "Create Pull Request"))
                        }
                    }
                    .padding(.vertical, 2)
                    .disabled(gitService.isBusy || !githubAuth.isSignedIn || prTitleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let prLink = createdPRURLString, let url = URL(string: prLink) {
                        IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                            safariTarget = GitHubSafariURLItem(url: url)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "safari")
                                Text(preferences.tr("Xem Pull Request vừa tạo", "Open Created Pull Request"))
                            }
                        }
                    }
                } header: {
                    Text(preferences.tr("Tạo Pull Request Nhanh", "Quick Create Pull Request"))
                }
            }

            if !gitService.statusBanner.isEmpty {
                Section(preferences.tr("Trạng thái Git", "Git Status")) {
                    Text(gitService.statusBanner)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Tab 3: GitHub Actions CI & Releases
    private var actionsAndReleasesTabView: some View {
        Form {
            Section(preferences.tr("Kho lưu trữ mục tiêu (owner/repo)", "Target Repository (owner/repo)")) {
                HStack(spacing: 8) {
                    TextField("owner/repo", text: $ciRepoInput)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    Button {
                        Task { await loadActionsAndReleases() }
                    } label: {
                        if isLoadingCI {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Label(preferences.tr("Tải", "Fetch"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoadingCI || parseOwnerRepo(ciRepoInput) == nil)
                }

                if !githubAuth.repositories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(githubAuth.repositories.prefix(8)) { repo in
                                Button {
                                    ciRepoInput = repo.fullName
                                    Task { await loadActionsAndReleases() }
                                } label: {
                                    Text(repo.name)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(ciRepoInput == repo.fullName ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14))
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if let ciStatusMessage {
                    Text(ciStatusMessage)
                        .font(.caption)
                        .foregroundColor(.green)
                }
                if let ciErrorMessage {
                    Text(ciErrorMessage)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            Section(preferences.tr("Lượt chạy GitHub Actions (\(ciRuns.count))", "GitHub Actions Runs (\(ciRuns.count))")) {
                if ciRuns.isEmpty && !isLoadingCI {
                    Text(preferences.tr(
                        "Nhập owner/repo rồi bấm Tải để theo dõi CI, xem log và chạy lại job lỗi.",
                        "Enter owner/repo and tap Fetch to track CI runs, open logs, and re-run failed jobs."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                ForEach(ciRuns) { run in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: ciStatusIcon(run))
                                .foregroundColor(ciStatusColor(run))
                                .font(.system(size: 15, weight: .bold))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(run.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text("#\(run.runNumber) • \(run.headBranch) • \(run.headSHA) • \(run.displayTitle)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                        }

                        HStack(spacing: 8) {
                            Text(run.status == "completed" ? (run.conclusion.isEmpty ? "completed" : run.conclusion) : run.status)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(ciStatusColor(run).opacity(0.18))
                                .foregroundColor(ciStatusColor(run))
                                .cornerRadius(4)

                            Text(run.updatedAt, style: .relative)
                                .font(.caption2)
                                .foregroundColor(.secondary)

                            Spacer()

                            if let url = URL(string: run.htmlURL) {
                                Button {
                                    safariTarget = GitHubSafariURLItem(url: url)
                                } label: {
                                    Label("Logs ↗", systemImage: "safari")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                            }

                            if run.status == "completed" && run.conclusion != "success" && githubAuth.isSignedIn {
                                Button {
                                    Task { await rerunFailedRun(run) }
                                } label: {
                                    Label(preferences.tr("Chạy lại", "Re-run"), systemImage: "arrow.clockwise")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(preferences.tr("Bản phát hành (Releases & IPA/VSIX)", "Releases & Artifacts")) {
                if ciReleases.isEmpty && !isLoadingCI {
                    Text(preferences.tr("Chưa có bản Release nào cho kho này.", "No releases found for this repository."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                ForEach(ciReleases) { rel in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(rel.tagName)
                                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.accentColor)
                            if rel.isPrerelease {
                                Text("pre")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.2))
                                    .foregroundColor(.orange)
                                    .cornerRadius(4)
                            }
                            Spacer()
                            Text(rel.publishedAt, style: .date)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        if rel.name != rel.tagName {
                            Text(rel.name)
                                .font(.caption)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                        }
                        ForEach(rel.assets) { asset in
                            if let url = URL(string: asset.downloadURL) {
                                Button {
                                    safariTarget = GitHubSafariURLItem(url: url)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .foregroundColor(.blue)
                                        Text(asset.name)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(asset.sizeBytes), countStyle: .file))
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func parseOwnerRepo(_ raw: String) -> (String, String)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasSuffix(".git") { cleaned = String(cleaned.dropLast(4)) }
        if let range = cleaned.range(of: "github.com/") {
            cleaned = String(cleaned[range.upperBound...])
        } else if let range = cleaned.range(of: "github.com:") {
            cleaned = String(cleaned[range.upperBound...])
        }
        let comps = cleaned.split(separator: "/").map(String.init)
        guard comps.count >= 2, !comps[0].isEmpty, !comps[1].isEmpty else { return nil }
        return (comps[0], comps[1])
    }

    private func ciStatusIcon(_ run: GitHubWorkflowRun) -> String {
        if run.status != "completed" { return "clock.arrow.circlepath" }
        switch run.conclusion {
        case "success": return "checkmark.circle.fill"
        case "failure", "timed_out": return "xmark.circle.fill"
        case "cancelled", "skipped": return "minus.circle.fill"
        default: return "questionmark.circle.fill"
        }
    }

    private func ciStatusColor(_ run: GitHubWorkflowRun) -> Color {
        if run.status != "completed" { return .orange }
        switch run.conclusion {
        case "success": return .green
        case "failure", "timed_out": return .red
        default: return .secondary
        }
    }

    private func loadActionsAndReleases() async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else {
            ciErrorMessage = preferences.tr("Nhập đúng dạng owner/repo.", "Enter a valid owner/repo.")
            return
        }
        isLoadingCI = true
        ciErrorMessage = nil
        ciStatusMessage = nil
        defer { isLoadingCI = false }
        do {
            async let fetchedRuns = githubAuth.fetchWorkflowRuns(owner: owner, repo: repo)
            async let fetchedReleases = githubAuth.fetchReleases(owner: owner, repo: repo)
            ciRuns = try await fetchedRuns
            ciReleases = (try? await fetchedReleases) ?? []
        } catch {
            ciErrorMessage = error.localizedDescription
        }
    }

    private func rerunFailedRun(_ run: GitHubWorkflowRun) async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else { return }
        ciErrorMessage = nil
        ciStatusMessage = nil
        do {
            try await githubAuth.rerunFailedJobs(owner: owner, repo: repo, runID: run.id)
            ciStatusMessage = preferences.tr("Đã gửi yêu cầu chạy lại #\(run.runNumber).", "Requested re-run for #\(run.runNumber).")
            await loadActionsAndReleases()
        } catch {
            ciErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Tab 4: Pull Requests & Issues Pro (Diff Review, Approve, Merge, Issues)
    private var prAndIssuesTabView: some View {
        List {
            Section(preferences.tr("Kho GitHub", "Repository")) {
                HStack(spacing: 8) {
                    TextField("owner/repo", text: $ciRepoInput)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button {
                        Task { await loadPRsAndIssues() }
                    } label: {
                        if isLoadingPRs {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                }

                Picker("", selection: $prSubMode) {
                    Text("Pull Requests (\(pullRequests.count))").tag(0)
                    Text("Issues (\(issues.count))").tag(1)
                }
                .pickerStyle(.segmented)

                Picker(preferences.tr("Trạng thái", "State"), selection: $prStateFilter) {
                    Text(preferences.tr("Đang mở", "Open")).tag("open")
                    Text(preferences.tr("Đã đóng", "Closed")).tag("closed")
                }
                .pickerStyle(.segmented)
                .onChange(of: prStateFilter) { _ in
                    Task { await loadPRsAndIssues() }
                }

                if let prStatusMessage {
                    Text(prStatusMessage)
                        .font(.caption)
                        .foregroundColor(.green)
                }
                if let prErrorMessage {
                    Text(prErrorMessage)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            if prSubMode == 0 {
                Section(preferences.tr("Danh sách Pull Requests", "Pull Requests")) {
                    if pullRequests.isEmpty && !isLoadingPRs {
                        Text(preferences.tr("Không có PR nào. Bấm tải lại hoặc kiểm tra owner/repo.", "No pull requests found. Tap refresh or verify owner/repo."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    ForEach(pullRequests) { pr in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "arrow.triangle.pull")
                                    .foregroundColor(pr.state == "open" ? .green : .purple)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("#\(pr.number) \(pr.title)")
                                        .font(.system(size: 13, weight: .bold))
                                    Text("\(pr.headRef) → \(pr.baseRef) • @\(pr.authorLogin)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if pr.isDraft {
                                    Text("Draft")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.2))
                                        .cornerRadius(4)
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    prErrorMessage = nil
                                    selectedPRFiles = []
                                    prReviewComment = ""
                                    selectedPRForReview = pr
                                    Task { await loadFilesForPR(pr) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.text.magnifyingglass")
                                        Text(preferences.tr("Xem Diff & Review", "Diff & Review"))
                                    }
                                    .font(.system(size: 11.5, weight: .semibold))
                                }
                                .buttonStyle(.borderedProminent)

                                if let url = URL(string: pr.htmlURL) {
                                    Button {
                                        safariTarget = GitHubSafariURLItem(url: url)
                                    } label: {
                                        Text("Web ↗")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            } else {
                Section(preferences.tr("Tạo Issue mới", "Create New Issue")) {
                    TextField(preferences.tr("Tiêu đề Issue...", "Issue title..."), text: $newIssueTitle)
                        .font(.system(size: 13))
                    TextField(preferences.tr("Mô tả chi tiết...", "Details..."), text: $newIssueBody)
                        .font(.system(size: 12.5))
                    Button {
                        Task { await submitNewIssue() }
                    } label: {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                            Text(preferences.tr("Đăng Issue lên GitHub", "Create GitHub Issue"))
                        }
                        .font(.system(size: 12.5, weight: .bold))
                    }
                    .disabled(newIssueTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmittingPROrIssue)
                }

                Section(preferences.tr("Danh sách Issues", "Issues")) {
                    if issues.isEmpty && !isLoadingPRs {
                        Text(preferences.tr("Không có Issue nào.", "No issues found."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    ForEach(issues) { issue in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .top) {
                                Image(systemName: issue.state == "open" ? "smallcircle.filled.circle" : "checkmark.circle.fill")
                                    .foregroundColor(issue.state == "open" ? .green : .purple)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("#\(issue.number) \(issue.title)")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("@\(issue.authorLogin) • \(issue.commentsCount) comments")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if let url = URL(string: issue.htmlURL) {
                                    Button("Web ↗") {
                                        safariTarget = GitHubSafariURLItem(url: url)
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                }
                            }
                            if !issue.labels.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 4) {
                                        ForEach(issue.labels, id: \.self) { label in
                                            Text(label)
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.16))
                                                .foregroundColor(.accentColor)
                                                .cornerRadius(4)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .onAppear {
            if pullRequests.isEmpty && issues.isEmpty && !ciRepoInput.isEmpty {
                Task { await loadPRsAndIssues() }
            }
        }
    }

    private func prReviewDetailSheet(pr: GitHubPullRequestItem) -> some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                if let err = prErrorMessage, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.system(size: 13))
                        Text(err)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button {
                            prErrorMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.red.opacity(0.12))
                    Divider()
                }

                List {
                Section(preferences.tr("Thông tin PR #\(pr.number)", "PR #\(pr.number) Overview")) {
                    Text(pr.title)
                        .font(.system(size: 14, weight: .bold))
                    Text("\(pr.headRef) → \(pr.baseRef) • @\(pr.authorLogin)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    if !pr.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(pr.body)
                            .font(.caption)
                            .foregroundColor(.primary)
                            .lineLimit(8)
                    }
                }

                if pr.state == "open" && githubAuth.isSignedIn {
                    Section(preferences.tr("Duyệt & Merge PR trực tiếp", "Review & Merge on iPhone")) {
                        TextField(preferences.tr("Ghi chú review (tùy chọn)...", "Review comment (optional)..."), text: $prReviewComment)
                            .font(.system(size: 12.5))

                        HStack(spacing: 8) {
                            Button {
                                Task { await sendPRReview(pr: pr, event: .approve) }
                            } label: {
                                Text("Approve")
                                    .font(.system(size: 12, weight: .bold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .disabled(isSubmittingPROrIssue)

                            Button {
                                Task { await sendPRReview(pr: pr, event: .comment) }
                            } label: {
                                Text("Comment")
                                    .font(.system(size: 12, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSubmittingPROrIssue)
                        }

                        Picker(preferences.tr("Kiểu Merge", "Merge Method"), selection: $prMergeMethod) {
                            ForEach(GitHubMergeMethod.allCases) { m in
                                Text(m.title).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)

                        Button {
                            Task { await performPRMerge(pr: pr) }
                        } label: {
                            HStack {
                                Image(systemName: "arrow.triangle.merge")
                                Text(preferences.tr("Merge Pull Request #\(pr.number)", "Merge Pull Request #\(pr.number)"))
                            }
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .disabled(isSubmittingPROrIssue)
                    }
                }

                Section(preferences.tr("Thay đổi File (\(selectedPRFiles.count))", "Changed Files (\(selectedPRFiles.count))")) {
                    if isLoadingPRFiles {
                        HStack {
                            ProgressView()
                            Text(preferences.tr("Đang tải diff...", "Loading diff..."))
                                .font(.caption)
                        }
                    } else if selectedPRFiles.isEmpty {
                        Text(preferences.tr("Không có diff văn bản.", "No text diff available."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(selectedPRFiles) { file in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(file.filename)
                                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("+\(file.additions) -\(file.deletions)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }
                                if !file.patch.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            ForEach(Array(file.patch.components(separatedBy: "\n").prefix(80).enumerated()), id: \.offset) { _, line in
                                                Text(line)
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .foregroundColor(line.hasPrefix("+") ? .green : (line.hasPrefix("-") ? .red : (line.hasPrefix("@@") ? .blue : .primary)))
                                            }
                                        }
                                        .padding(6)
                                    }
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .cornerRadius(6)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                }
            }
            .navigationTitle("PR #\(pr.number)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        selectedPRForReview = nil
                    }
                }
            }
        }
    }

    private func githubTabPill(tag: Int, icon: String, title: String) -> some View {
        let isSelected = selectedTab == tag
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedTab = tag
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(isSelected ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
            .foregroundColor(isSelected ? .white : .primary)
            .clipShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    private func loadPRsAndIssues() async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else {
            prErrorMessage = preferences.tr("Nhập đúng dạng owner/repo.", "Enter a valid owner/repo.")
            return
        }
        isLoadingPRs = true
        prErrorMessage = nil
        prStatusMessage = nil
        defer { isLoadingPRs = false }
        do {
            async let fetchedPRs = githubAuth.fetchPullRequests(owner: owner, repo: repo, state: prStateFilter)
            async let fetchedIssues = githubAuth.fetchIssues(owner: owner, repo: repo, state: prStateFilter)
            pullRequests = try await fetchedPRs
            issues = (try? await fetchedIssues) ?? []
        } catch {
            prErrorMessage = error.localizedDescription
        }
    }

    private func loadFilesForPR(_ pr: GitHubPullRequestItem) async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else { return }
        isLoadingPRFiles = true
        defer { isLoadingPRFiles = false }
        selectedPRFiles = (try? await githubAuth.fetchPullRequestFiles(owner: owner, repo: repo, number: pr.number)) ?? []
    }

    private func sendPRReview(pr: GitHubPullRequestItem, event: GitHubReviewEvent) async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else { return }
        isSubmittingPROrIssue = true
        prErrorMessage = nil
        defer { isSubmittingPROrIssue = false }
        do {
            try await githubAuth.submitPullRequestReview(owner: owner, repo: repo, number: pr.number, event: event, body: prReviewComment)
            prStatusMessage = preferences.tr("Đã gửi \(event.rawValue) cho PR #\(pr.number).", "Submitted \(event.rawValue) on PR #\(pr.number).")
            prReviewComment = ""
            selectedPRForReview = nil
        } catch {
            prErrorMessage = error.localizedDescription
        }
    }

    private func performPRMerge(pr: GitHubPullRequestItem) async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else { return }
        isSubmittingPROrIssue = true
        prErrorMessage = nil
        defer { isSubmittingPROrIssue = false }
        do {
            let msg = try await githubAuth.mergePullRequest(owner: owner, repo: repo, number: pr.number, method: prMergeMethod)
            prStatusMessage = msg
            selectedPRForReview = nil
            await loadPRsAndIssues()
        } catch {
            prErrorMessage = error.localizedDescription
        }
    }

    private func submitNewIssue() async {
        guard let (owner, repo) = parseOwnerRepo(ciRepoInput) else {
            prErrorMessage = preferences.tr("Nhập đúng dạng owner/repo trước.", "Enter owner/repo first.")
            return
        }
        let title = newIssueTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        isSubmittingPROrIssue = true
        prErrorMessage = nil
        defer { isSubmittingPROrIssue = false }
        do {
            let created = try await githubAuth.createIssue(owner: owner, repo: repo, title: title, body: newIssueBody)
            prStatusMessage = preferences.tr("Đã tạo Issue #\(created.number).", "Created Issue #\(created.number).")
            newIssueTitle = ""
            newIssueBody = ""
            await loadPRsAndIssues()
        } catch {
            prErrorMessage = error.localizedDescription
        }
    }
}
