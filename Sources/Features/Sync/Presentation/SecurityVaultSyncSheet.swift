import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Unified Security, Biometric Vault, CVE Audit & Settings Sync Studio (#31–#34)

public struct SecurityVaultSyncSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var vaultService: BiometricVaultService

    let onJumpToLocation: ((String, Int) -> Void)?

    enum SecurityTab: Int, CaseIterable {
        case vault = 0
        case secrets = 1
        case cveAudit = 2
        case sync = 3
    }

    enum OfflineManifestKind: String, CaseIterable, Identifiable {
        case packageJSON = "package.json"
        case requirementsTxt = "requirements.txt"
        case cargoToml = "Cargo.toml"
        case packageResolved = "Package.resolved"
        case goMod = "go.mod"

        var id: String { rawValue }
    }

    @State private var selectedTab: SecurityTab
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil

    // Tab 0 — Biometric Vault (#31)
    @State var isTogglingAppLock: Bool = false

    // Tab 1 — Pre-Commit Secret Scanner (#32)
    @StateObject var scanner = SecretScanViewModel()

    // Tab 2 — OSV.dev CVE Auditor (#33)
    @State var isDiscoveringManifests: Bool = false
    @State private var hasAutoDiscoveredManifests: Bool = false
    @State var manifestDiscoverRunID: UInt64 = 0
    @State var manifestDiscoverTask: Task<Void, Never>? = nil
    @State var discoveredManifestPaths: [String] = []
    @State var parsedDependencies: [DependencySpec] = []
    @State var dependenciesAreFromWorkspace: Bool = true
    @State var showOfflinePasteArea: Bool = false
    @State var offlineManifestKind: OfflineManifestKind = .packageJSON
    @State var offlineManifestText: String = ""
    @State var isAuditingCVEs: Bool = false
    @State var cveAuditRunID: UInt64 = 0
    @State var cveAuditTask: Task<Void, Never>? = nil
    @State var hasRunCVEAudit: Bool = false
    @State var cveVulnerabilities: [DependencyVulnerability] = []

    // Tab 3 — Cross-Device Settings Sync (#34)
    @State var exportedJSON: String = ""
    @State var exportedKeyCount: Int = 0
    @State var exportedScrubbedCount: Int = 0
    @State var importJSONInput: String = ""
    @State var pendingImportBundle: SyncSettingsBundle? = nil
    @State var pendingImportMerge: SyncMergeResult? = nil
    @State var pendingImportRejectedKeys: [String] = []
    @State var showApplySyncConfirmAlert: Bool = false

    @MainActor
    public init(
        workspace: WorkspaceManager,
        vaultService: BiometricVaultService? = nil,
        initialTab: Int = 0,
        onJumpToLocation: ((String, Int) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.vaultService = vaultService ?? .shared
        self.onJumpToLocation = onJumpToLocation
        self._selectedTab = State(initialValue: SecurityTab(rawValue: initialTab) ?? .vault)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Security Tab", selection: $selectedTab) {
                    Text(L10n.tr("Vault", "Vault")).tag(SecurityTab.vault)
                    Text(L10n.tr("Secrets", "Secrets")).tag(SecurityTab.secrets)
                    Text(L10n.tr("CVE Audit", "CVE Audit")).tag(SecurityTab.cveAudit)
                    Text(L10n.tr("Sync", "Sync")).tag(SecurityTab.sync)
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
                case .vault:
                    vaultPrivacyTab
                case .secrets:
                    secretScannerTab
                case .cveAudit:
                    cveAuditorTab
                case .sync:
                    settingsSyncTab
                }
            }
            .navigationTitle(L10n.tr("Bảo mật, Vault & Đồng bộ", "Security, Vault & Sync"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                vaultService.refreshBiometryCapabilities()
                if selectedTab == .cveAudit && !hasAutoDiscoveredManifests && parsedDependencies.isEmpty {
                    hasAutoDiscoveredManifests = true
                    discoverWorkspaceManifests()
                }
            }
            .onDisappear {
                scanner.cancel(clearResults: false)
                manifestDiscoverTask?.cancel()
                manifestDiscoverTask = nil
                cveAuditTask?.cancel()
                cveAuditTask = nil
                manifestDiscoverRunID &+= 1
                cveAuditRunID &+= 1
                isDiscoveringManifests = false
                isAuditingCVEs = false
            }
            .onChange(of: selectedTab) { newTab in
                if newTab == .vault {
                    vaultService.refreshBiometryCapabilities()
                } else if newTab == .cveAudit && !hasAutoDiscoveredManifests && parsedDependencies.isEmpty {
                    hasAutoDiscoveredManifests = true
                    discoverWorkspaceManifests()
                }
            }
            .onChange(of: importJSONInput) { _ in
                if pendingImportBundle != nil || pendingImportMerge != nil || !pendingImportRejectedKeys.isEmpty {
                    pendingImportBundle = nil
                    pendingImportMerge = nil
                    pendingImportRejectedKeys = []
                }
            }
            .onChange(of: workspace.rootURL) { _ in
                scanner.cancel(clearResults: true)
                manifestDiscoverTask?.cancel()
                manifestDiscoverTask = nil
                cveAuditTask?.cancel()
                cveAuditTask = nil
                manifestDiscoverRunID &+= 1
                cveAuditRunID &+= 1
                isDiscoveringManifests = false
                isAuditingCVEs = false
                hasAutoDiscoveredManifests = false
                if dependenciesAreFromWorkspace {
                    discoveredManifestPaths = []
                    parsedDependencies = []
                    cveVulnerabilities = []
                    hasRunCVEAudit = false
                }
            }
            .alert(
                L10n.tr("Áp dụng gói cài đặt đồng bộ?", "Apply Synced Settings Bundle?"),
                isPresented: $showApplySyncConfirmAlert
            ) {
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                Button(L10n.tr("Áp dụng", "Apply")) {
                    applyPendingSyncBundle()
                }
            } message: {
                let added = pendingImportMerge?.addedKeys.count ?? 0
                let updated = pendingImportMerge?.updatedKeys.count ?? 0
                let rejected = pendingImportRejectedKeys.count
                Text(L10n.tr(
                    "Sẽ thêm \(added) mục và cập nhật \(updated) mục cài đặt không chứa bí mật (\(rejected) mục bị từ chối). Khóa API và Keychain sẽ không bị thay đổi.",
                    "This will add \(added) and update \(updated) non-secret preference keys (\(rejected) rejected). API keys and Keychain secrets are never modified."
                ))
            }
        }
    }
}
