import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

public struct EcosystemMarketplaceSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var projectAgent: ProjectAgentService
    private let injectedPreferences: EditorPreferences?

    private static let maxPreviewChars = 24_000

    // Keychain accounts (STRICTLY secrets ONLY)
    static let gatewayKeychainKey = "ecosystem.aigateway.apikey.v1"
    static let sandboxKeychainKey = "ecosystem.cloudsandbox.token.v1"

    // Non-secret UserDefaults keys (ZERO secrets ever written here)
    static let gatewayConfigDefaultsKey = "3012.ecosystem.aigateway.config.v1"
    static let gatewayLinkedProfileDefaultsKey = "3012.ecosystem.aigateway.linkedProfileID.v1"
    static let sandboxBrokerURLDefaultsKey = "3012.ecosystem.cloudsandbox.brokerURL.v1"
    static let sandboxRegionDefaultsKey = "3012.ecosystem.cloudsandbox.region.v1"
    static let sandboxTTLDefaultsKey = "3012.ecosystem.cloudsandbox.ttl.v1"
    static let sandboxTemplateDefaultsKey = "3012.ecosystem.cloudsandbox.template.v1"
    static let marketplaceRemoteURLDefaultsKey = "3012.ecosystem.marketplace.remoteURL.v1"

    enum EcosystemTab: Int, CaseIterable {
        case aiGateway = 0
        case cloudLinux = 1
        case marketplace = 2
        case showcase = 3
    }

    @State var selectedTab: EcosystemTab
    @State var customAccentHex: String
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil

    // Tab 0 — AI Gateway (#39)
    @State var gatewayDisplayName: String = "Custom AI Gateway"
    @State var gatewayBaseURL: String = ""
    @State var gatewayDefaultModel: String = ""
    @State var gatewayOrgID: String = ""
    @State var gatewayAPIKeyDraft: String = ""
    @State var hasStoredGatewayKey: Bool = false
    @State var isCheckingGateway: Bool = false
    @State var gatewayQuota: AIGatewayQuotaSnapshot? = nil
    @State var gatewayModels: [String] = []
    @State var gatewayFetchTask: Task<Void, Never>? = nil
    @State var gatewayFetchRunID: UInt64 = 0

    // Tab 1 — Cloud Linux Sandbox (#40)
    @State var sandboxBrokerURL: String = ""
    @State var sessionsBrokerURL: String = ""
    @State var sandboxTokenDraft: String = ""
    @State var hasStoredSandboxToken: Bool = false
    @State var selectedSandboxTemplate: SandboxTemplateKind = .ubuntuFull
    @State var sandboxRegion: String = "us-east"
    @State var sandboxTTLMinutes: Int = 60
    @State var sandboxSessions: [CloudSandboxSession] = []
    @State var selectedSandboxID: String? = nil
    @State var sandboxCommand: String = "uname -a && pwd"
    @State var sandboxExecTimeout: Int = 30
    @State var lastExecResult: CloudSandboxExecResult? = nil
    @State var isRunningSandboxOp: Bool = false
    @State var activeAlert: EcosystemConfirmAlert? = nil
    @State var sandboxOpTask: Task<Void, Never>? = nil
    @State var sandboxOpRunID: UInt64 = 0

    // Tab 2 — Community Marketplace (#41)
    @State var selectedMarketplaceFilter: MarketplaceItemKind? = nil
    @State var marketplaceQuery: String = ""
    @State var remoteCatalogURL: String = ""
    @State var remoteCatalogItems: [MarketplaceCatalogItem] = []
    @State var isFetchingCatalog: Bool = false
    @State var isInstallingItem: Bool = false
    @State var expandedMarketplaceID: String? = nil
    @State var templateFolderDrafts: [String: String] = [:]
    @State var marketplaceFetchTask: Task<Void, Never>? = nil
    @State var marketplaceFetchRunID: UInt64 = 0
    @State var marketplaceInstallTask: Task<Void, Never>? = nil
    @State var marketplaceInstallRunID: UInt64 = 0

    // Tab 3 — Project Showcase & Changelog (#42)
    @State var showcaseStats: ProjectShowcaseStats = ProjectShowcaseStats(
        projectName: "Workspace",
        totalFiles: 0,
        totalLines: 0,
        languages: [],
        topLevelEntries: [],
        highlights: []
    )
    @State var showcaseMermaid: String = ""
    @State var showcaseVersionTag: String = "v1.0.0"
    @State var showcaseTagline: String = ""
    @State var selectedShowcaseStyle: ShowcasePostStyle = .githubReadme
    @State var showcaseTruncated: Bool = false
    @State var isScanningShowcase: Bool = false
    @State var hasScannedShowcase: Bool = false
    @State var renderedShowcaseImage: UIImage? = nil
    @State var showcaseScanTask: Task<Void, Never>? = nil
    @State var showcaseScanRunID: UInt64 = 0

    @MainActor
    public init(
        workspace: WorkspaceManager,
        aiService: AIAgentService,
        projectAgent: ProjectAgentService,
        initialTab: Int = 0,
        preferences: EditorPreferences? = nil
    ) {
        self.workspace = workspace
        self.aiService = aiService
        self.projectAgent = projectAgent
        self.injectedPreferences = preferences
        let initialAccent = preferences?.customAccentHex
            ?? (UserDefaults.standard.string(forKey: "3012.customAccentHex") ?? "")
        self._customAccentHex = State(initialValue: initialAccent)
        self._selectedTab = State(initialValue: EcosystemTab(rawValue: initialTab) ?? .aiGateway)
    }

    var activeAccentHex: String {
        if CommunityMarketplaceCore.isValidHexColor(customAccentHex) {
            return customAccentHex
        }
        if let injected = injectedPreferences,
           CommunityMarketplaceCore.isValidHexColor(injected.activePalette.accent) {
            return injected.activePalette.accent
        }
        return "#38BDF8"
    }

    func applyCustomAccentHex(_ hex: String) {
        customAccentHex = hex
        if let injected = injectedPreferences {
            injected.customAccentHex = hex
        } else {
            UserDefaults.standard.set(hex, forKey: "3012.customAccentHex")
            NotificationCenter.default.post(name: .editorPreferencesDidSync, object: nil)
        }
        if hasScannedShowcase {
            refreshCachedShowcaseCardImage()
        }
    }

    private var isAlertPresented: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { presented in
                if !presented {
                    activeAlert = nil
                }
            }
        )
    }

    func boundedPreview(_ text: String) -> String {
        guard text.count > EcosystemMarketplaceSheet.maxPreviewChars else { return text }
        let omitted = text.count - EcosystemMarketplaceSheet.maxPreviewChars
        return String(text.prefix(EcosystemMarketplaceSheet.maxPreviewChars))
            + "\n\n... [+\(omitted) chars truncated in preview — Copy exports full text]"
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Ecosystem Tab", selection: $selectedTab) {
                    Text(L10n.tr("AI Gateway", "AI Gateway")).tag(EcosystemTab.aiGateway)
                    Text(L10n.tr("Cloud Linux", "Cloud Linux")).tag(EcosystemTab.cloudLinux)
                    Text(L10n.tr("Chợ cộng đồng", "Marketplace")).tag(EcosystemTab.marketplace)
                    Text(L10n.tr("Showcase", "Showcase")).tag(EcosystemTab.showcase)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                if let notice = actionNotice {
                    bannerRow(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    bannerRow(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .aiGateway:
                    aiGatewayTab
                case .cloudLinux:
                    cloudSandboxTab
                case .marketplace:
                    marketplaceTab
                case .showcase:
                    showcaseTab
                }
            }
            .navigationTitle(L10n.tr("Hệ sinh thái Open-Core 3012", "3012 Open-Core Ecosystem"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadPersistedNonSecretConfigs()
                if selectedTab == .showcase && !hasScannedShowcase {
                    triggerWorkspaceShowcaseScan()
                }
            }
            .onChange(of: selectedTab) { newTab in
                if newTab == .showcase && !hasScannedShowcase {
                    triggerWorkspaceShowcaseScan()
                }
            }
            .onChange(of: workspace.rootURL) { _ in
                handleWorkspaceChanged()
            }
            .onChange(of: gatewayBaseURL) { _ in
                gatewayFetchTask?.cancel()
                gatewayFetchTask = nil
                gatewayFetchRunID &+= 1
                isCheckingGateway = false
                gatewayQuota = nil
                gatewayModels = []
            }
            .onChange(of: sandboxBrokerURL) { newBroker in
                let trimmed = newBroker.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sessionsBrokerURL.isEmpty && trimmed != sessionsBrokerURL {
                    sandboxOpTask?.cancel()
                    sandboxOpTask = nil
                    sandboxOpRunID &+= 1
                    isRunningSandboxOp = false
                    sandboxSessions = []
                    selectedSandboxID = nil
                    lastExecResult = nil
                    sessionsBrokerURL = ""
                    if case .provisionSandbox = activeAlert {
                        activeAlert = nil
                    } else if case .destroySandbox = activeAlert {
                        activeAlert = nil
                    }
                }
            }
            .onDisappear {
                cancelAllBackgroundTasks()
            }
            .alert(
                activeAlert?.title ?? "",
                isPresented: isAlertPresented,
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .provisionSandbox(let bound):
                    Button(L10n.tr("Khởi tạo", "Provision")) {
                        provisionSandbox(bound)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}

                case .destroySandbox(let bound):
                    Button(L10n.tr("Xóa phiên", "Destroy"), role: .destructive) {
                        destroySandbox(bound)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}

                case .overwriteMarketplaceFiles(let pending):
                    Button(L10n.tr("Ghi đè & Cài đặt", "Overwrite & Install"), role: .destructive) {
                        confirmPendingMarketplaceOverwrite(pending)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                }
            } message: { alert in
                Text(alert.message)
            }
        }
    }
}
