import Darwin
import Foundation
import SwiftUI
import UIKit

public struct DebugTestOpsSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var projectAgent: ProjectAgentService

    public var initialTab: Int
    public var onJumpToLocation: ((String, Int) -> Void)?

    enum OpsTab: Int, CaseIterable {
        case dap = 0
        case tests = 1
        case logs = 2
        case cpStress = 3
    }

    enum TestFilterKind: String, CaseIterable, Identifiable {
        case all
        case failed
        case passed
        case skipped

        var id: String { rawValue }
    }

    enum LogInputMode: String, CaseIterable, Identifiable {
        case docker
        case journalctl
        case pm2
        case workspaceFile
        case offlinePaste

        var id: String { rawValue }

        var remoteSource: LogTailSourceKind? {
            switch self {
            case .docker: return .docker
            case .journalctl: return .journalctl
            case .pm2: return .pm2
            case .workspaceFile: return .workspaceFile
            case .offlinePaste: return nil
            }
        }

        var displayName: String {
            switch self {
            case .docker: return "Docker"
            case .journalctl: return "Journald"
            case .pm2: return "PM2"
            case .workspaceFile: return L10n.tr("Tệp Workspace", "Workspace File")
            case .offlinePaste: return L10n.tr("Dán Offline", "Offline Paste")
            }
        }
    }

    struct ValidatedFileTarget {
        let relativePath: String
        let canonicalPath: String
        let url: URL
    }

    // Shared UI state
    @State var selectedTab: OpsTab
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil

    // Cached validation state (avoids repeated lstat / disk syscalls in body; actions always re-validate authoritatively)
    @State var cachedActiveDebugPath: String? = nil
    @State var cachedActiveDebugBlockReason: String? = nil
    @State var cachedLogTargetValid: Bool = false
    @State var cachedCPFastValid: Bool = false
    @State var cachedCPBruteValid: Bool = false
    @State var cachedCPGenValid: Bool = false

    // Tab 0 — DAP Debug (#21)
    @State var breakpoints: [DAPBreakpoint] = []
    @State var newBreakpointLineText: String = "1"
    @State var newBreakpointCondition: String = ""
    @State var debugLanguage: String = "python"
    @State var isRunningDebug: Bool = false
    @State var debugRunID: UInt64 = 0
    @State var debugTask: Task<Void, Never>? = nil
    @State var debugFrames: [DAPStackFrame] = []
    @State var debugVariables: [DAPVariable] = []
    @State var debugRawOutput: String = ""
    @State var showDebugOfflinePaste: Bool = false
    @State var debugOfflinePasteText: String = ""

    // Tab 1 — Tests & Coverage (#22)
    @State var detectedFramework: TestFrameworkKind = .pytest
    @State var selectedFramework: TestFrameworkKind = .pytest
    @State var testWithCoverage: Bool = true
    @State var isRunningTests: Bool = false
    @State var rerunningTestID: String? = nil
    @State var testRunID: UInt64 = 0
    @State var testTask: Task<Void, Never>? = nil
    @State var testSummary: TestSuiteSummary? = nil
    @State var testFilter: TestFilterKind = .all
    @State var filteredTestCases: [TestCaseResult] = []
    @State var expandedFailedTestIDs: Set<String> = []
    @State var coverageSummaries: [FileCoverageSummary] = []
    @State var testRawOutput: String = ""
    @State var showTestOfflinePaste: Bool = false
    @State var testOfflineOutputPaste: String = ""
    @State var testOfflineLCOVPaste: String = ""

    // Tab 2 — Live Log Tail (#23)
    @State var logMode: LogInputMode = .docker
    @State var logTargetInput: String = ""
    @State var logTailLines: Int = 100
    @State var isFetchingLogs: Bool = false
    @State var logTailRunID: UInt64 = 0
    @State var isAutoPollingLogs: Bool = false
    @State var logPollTask: Task<Void, Never>? = nil
    @State var logFetchTask: Task<Void, Never>? = nil
    @State var logOfflinePasteText: String = ""
    @State var allLogEntries: [StructuredLogEntry] = []
    @State var filteredLogEntries: [StructuredLogEntry] = []
    @State var selectedMinLogLevel: StructuredLogLevel? = nil
    @State var logOnlyJSON: Bool = false
    @State var logSearchQuery: String = ""
    @State var expandedLogIDs: Set<Int> = []

    // Tab 3 — CP Stress (#24)
    @State var cpLanguage: CPLanguage = .cpp
    @State var cpFastPath: String = "main.cpp"
    @State var cpBrutePath: String = "brute.cpp"
    @State var cpGenPath: String = "gen.cpp"
    @State var cpIterations: Int = 50
    @State var isScaffoldingCP: Bool = false
    @State var isRunningStress: Bool = false
    @State var stressRunID: UInt64 = 0
    @State var stressTask: Task<Void, Never>? = nil
    @State var stressReport: CPStressTestReport? = nil
    @State var stressRawOutput: String = ""
    @State var showStressOfflinePaste: Bool = false
    @State var stressOfflinePasteText: String = ""
    @State var workspaceCandidateFiles: [String] = []

    static let debugLanguageOptions: [(id: String, label: String)] = [
        ("python", "Python"),
        ("cpp", "C++"),
        ("c", "C"),
        ("node", "Node/JS")
    ]

    static let tailLineChoices: [Int] = [50, 100, 200, 500]

    static let filterLogLevels: [StructuredLogLevel?] = [
        nil, .debug, .info, .warn, .error, .fatal
    ]

    @MainActor
    public init(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService,
        projectAgent: ProjectAgentService,
        initialTab: Int = 0,
        onJumpToLocation: ((String, Int) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.sshService = sshService
        self.projectAgent = projectAgent
        self.initialTab = initialTab
        self.onJumpToLocation = onJumpToLocation
        self._selectedTab = State(initialValue: OpsTab(rawValue: initialTab) ?? .dap)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Debug & Test Tab", selection: $selectedTab) {
                    Text("DAP").tag(OpsTab.dap)
                    Text(L10n.tr("Kiểm thử", "Tests")).tag(OpsTab.tests)
                    Text("Logs").tag(OpsTab.logs)
                    Text("CP Stress").tag(OpsTab.cpStress)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                if let notice = actionNotice {
                    statusBannerRow(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    statusBannerRow(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .dap:
                    dapDebugTab
                case .tests:
                    testExplorerTab
                case .logs:
                    liveLogTailTab
                case .cpStress:
                    cpStressTab
                }
            }
            .navigationTitle(L10n.tr("Gỡ lỗi, Kiểm thử & Vận hành", "Debug, Tests & Ops"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        cancelActiveRemoteTasks(clearRemoteOutputs: false)
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapWorkspaceContext()
            }
            .onDisappear {
                cancelActiveRemoteTasks(clearRemoteOutputs: false)
            }
            .onChange(of: selectedTab) { newTab in
                if newTab != .logs {
                    stopLogAutoPolling()
                }
                refreshValidationCaches()
            }
            .onChange(of: sshService.connectionEpoch) { _ in
                cancelActiveRemoteTasks(clearRemoteOutputs: true)
                refreshValidationCaches()
            }
            .onChange(of: sshService.activeMountedRemoteProjectPath) { _ in
                refreshValidationCaches()
            }
            .onChange(of: workspace.rootURL) { _ in
                cancelActiveRemoteTasks(clearRemoteOutputs: true)
                actionNotice = nil
                errorNotice = nil
                breakpoints = []
                bootstrapWorkspaceContext()
            }
            .onChange(of: workspace.activeTabID) { _ in
                seedDebugLanguageFromActiveTab()
                seedCPFastPathFromActiveTabIfEmpty()
                refreshValidationCaches()
            }
            .onChange(of: workspace.openTabs.count) { _ in
                refreshValidationCaches()
            }
            .onChange(of: testFilter) { _ in
                recomputeFilteredTestCases()
            }
            .onChange(of: selectedMinLogLevel) { _ in
                recomputeFilteredLogs()
            }
            .onChange(of: logOnlyJSON) { _ in
                recomputeFilteredLogs()
            }
            .onChange(of: logSearchQuery) { _ in
                recomputeFilteredLogs()
            }
            .onChange(of: logMode) { newMode in
                if newMode == .offlinePaste {
                    stopLogAutoPolling()
                }
                refreshValidationCaches()
            }
            .onChange(of: logTargetInput) { _ in
                refreshValidationCaches()
            }
            .onChange(of: isAutoPollingLogs) { enabled in
                if enabled {
                    startLogAutoPolling()
                } else {
                    stopLogAutoPolling()
                }
            }
            .onChange(of: cpLanguage) { newLang in
                updateDefaultCPPaths(for: newLang)
                refreshValidationCaches()
            }
            .onChange(of: cpFastPath) { _ in
                refreshValidationCaches()
            }
            .onChange(of: cpBrutePath) { _ in
                refreshValidationCaches()
            }
            .onChange(of: cpGenPath) { _ in
                refreshValidationCaches()
            }
        }
    }
}
