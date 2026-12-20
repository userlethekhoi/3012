import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Unified Productivity, Walkthrough, Onboarding Tour & iPad Pro Sheet (#35–#38)

public struct ProductivityAndTourSheet: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.appInteractions) var dropInteractions
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var projectAgent: ProjectAgentService

    let onJumpToLocation: ((String, Int) -> Void)?
    let onRunActiveFile: (() -> Void)?
    let onOpenAIAssistant: (() -> Void)?

    static let activityLogDefaultsKey = "3012.productivity.activityLog.v1"
    static let tourCompletedDefaultsKey = "3012.onboarding.tourCompleted.v1"

    private enum StudioTab: Int, CaseIterable {
        case walkthrough = 0
        case pomodoro = 1
        case tour = 2
        case ipadPro = 3
    }

    @State private var selectedTab: StudioTab
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil

    // Tab 0 — AirPlay Code Walkthrough (#36)
    @State var deck: CodeWalkthroughDeck = CodeWalkthroughDeck(
        title: L10n.tr("Hướng dẫn đọc mã", "Code Walkthrough"),
        subtitle: "",
        slides: []
    )
    @State var slideCodeCache: [String: [(lineNumber: Int, text: String)]] = [:]
    @State var isLoadingDeck: Bool = false
    @State var isSavingDeck: Bool = false
    @State private var hasInitializedDeck: Bool = false
    @State var deckTask: Task<Void, Never>? = nil
    @State var deckRunID: UInt64 = 0
    @State var showPresenter: Bool = false
    @State var presenterStartIndex: Int = 0
    @State var isEditingSlide: Bool = false
    @State var editingSlideID: String? = nil
    @State var draftSlideTitle: String = ""
    @State var draftSlidePath: String = ""
    @State var draftSlideStartLine: String = "1"
    @State var draftSlideEndLine: String = "35"
    @State var draftSlideNotes: String = ""
    @State var draftSlideSnippet: String = ""

    // Tab 1 — Focus Pomodoro & Dev Analytics (#37)
    @State var pomodoroState: PomodoroState = PomodoroState.initial(preset: .classic25_5, activeLanguage: "Swift")
    @State var pomodoroTimerTask: Task<Void, Never>? = nil
    @State var pomodoroTimerRunID: UInt64 = 0
    @State var lastTimerTickDate: Date = Date()
    @State var activityRecords: [DevActivitySessionRecord] = []
    @State var activitySummary: DevActivitySummary = DevActivitySummary(
        totalSeconds: 0,
        todaySeconds: 0,
        completedPomodoros: 0,
        currentStreakDays: 0,
        longestStreakDays: 0,
        byLanguage: []
    )
    @State var showResetActivityAlert: Bool = false

    // Tab 2 — 30s Interactive Onboarding Tour (#38)
    @State var isTourCompleted: Bool = false
    @State var isSandboxReady: Bool = false
    @State var isCreatingSandbox: Bool = false
    @State var completedTourStepIDs: Set<String> = []
    @State var sandboxCheckTask: Task<Void, Never>? = nil
    @State var sandboxCheckRunID: UInt64 = 0
    @State var saveDeckTask: Task<Void, Never>? = nil
    @State var saveDeckRunID: UInt64 = 0
    @State var sandboxCreateTask: Task<Void, Never>? = nil
    @State var sandboxCreateRunID: UInt64 = 0
    @State var dropImportTask: Task<Void, Never>? = nil
    @State var dropImportRunID: UInt64 = 0

    // Tab 3 — iPadOS Desktop Pro & Drop Zone (#35)
    @State var isDropTargeted: Bool = false
    @State var isImportingDrop: Bool = false
    @State var dropTargetSubfolder: String = ""
    @State var lastImportedPaths: [String] = []
    @State var lastSkippedReasons: [String] = []
    @State var shortcutSearchQuery: String = ""
    @State var selectedShortcutCategory: String = "All"

    @MainActor
    public init(
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        initialTab: Int = 0,
        onJumpToLocation: ((String, Int) -> Void)? = nil,
        onRunActiveFile: (() -> Void)? = nil,
        onOpenAIAssistant: (() -> Void)? = nil
    ) {
        self.workspace = workspace
        self.projectAgent = projectAgent
        self.onJumpToLocation = onJumpToLocation
        self.onRunActiveFile = onRunActiveFile
        self.onOpenAIAssistant = onOpenAIAssistant
        self._selectedTab = State(initialValue: StudioTab(rawValue: initialTab) ?? .walkthrough)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                IDESectionTabs(selection: $selectedTab, items: [
                    (StudioTab.walkthrough, "list.number", L10n.tr("Walkthrough", "Walkthrough")),
                    (StudioTab.pomodoro, "timer", L10n.tr("Pomodoro", "Pomodoro")),
                    (StudioTab.tour, "play.rectangle", L10n.tr("Tour 30s", "30s Tour")),
                    (StudioTab.ipadPro, "ipad", L10n.tr("iPad Pro", "iPad Pro"))
                ])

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
                case .walkthrough:
                    walkthroughTab
                case .pomodoro:
                    pomodoroTab
                case .tour:
                    onboardingTourTab
                case .ipadPro:
                    iPadProTab
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: AppLanguage.current == .vietnamese)
            .navigationTitle(L10n.tr("Năng suất, Slide & iPad Pro", "Productivity, Slides & iPad Pro"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .fullScreenCover(isPresented: $showPresenter) {
                CodeWalkthroughPresenterView(
                    deck: deck,
                    slideLines: slideCodeCache,
                    initialSlideIndex: presenterStartIndex
                )
            }
            .alert(
                L10n.tr("Xóa lịch sử tập trung & thống kê?", "Reset Dev Activity & Pomodoro Stats?"),
                isPresented: $showResetActivityAlert
            ) {
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                Button(L10n.tr("Xóa toàn bộ", "Reset All"), role: .destructive) {
                    resetActivityHistory()
                }
            } message: {
                Text(L10n.tr(
                    "Toàn bộ thống kê thời gian code theo ngôn ngữ, streak ngày và số phiên Pomodoro sẽ bị xóa khỏi thiết bị này.",
                    "All recorded coding durations, language breakdown, streaks, and completed Pomodoro counts will be cleared on this device."
                ))
            }
            .onAppear {
                syncDetectedLanguage()
                loadActivityRecordsFromDefaults()
                isTourCompleted = UserDefaults.standard.bool(forKey: ProductivityAndTourSheet.tourCompletedDefaultsKey)
                refreshSandboxAvailability()
                if !hasInitializedDeck {
                    hasInitializedDeck = true
                    loadWalkthroughDeckFromWorkspace(silentIfMissing: true)
                }
            }
            .onDisappear {
                cancelAllBackgroundTasks()
            }
            .onChange(of: workspace.activeTabID) { _ in
                syncDetectedLanguage()
            }
            .onChange(of: workspace.rootURL) { _ in
                deckTask?.cancel()
                deckTask = nil
                saveDeckTask?.cancel()
                saveDeckTask = nil
                sandboxCreateTask?.cancel()
                sandboxCreateTask = nil
                dropImportTask?.cancel()
                dropImportTask = nil
                sandboxCheckTask?.cancel()
                sandboxCheckTask = nil
                deckRunID &+= 1
                saveDeckRunID &+= 1
                sandboxCreateRunID &+= 1
                dropImportRunID &+= 1
                sandboxCheckRunID &+= 1
                isLoadingDeck = false
                isSavingDeck = false
                isCreatingSandbox = false
                isImportingDrop = false
                slideCodeCache = [:]
                deck = CodeWalkthroughDeck(title: L10n.tr("Hướng dẫn đọc mã \(workspace.workspaceDisplayName)", "{0} Code Walkthrough", values: ["\(workspace.workspaceDisplayName)"]), subtitle: "", slides: [])
                lastImportedPaths = []
                lastSkippedReasons = []
                refreshSandboxAvailability()
                loadWalkthroughDeckFromWorkspace(silentIfMissing: true)
            }
        }
    }
}
