import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

public struct DeveloperPowerToolsSheet: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var preferences: EditorPreferences
    @Environment(\.dismiss) var dismiss

    private enum ToolTab: Int, CaseIterable {
        case cpJudge = 0
        case miniPostman = 1
        case envEditor = 2
        case colorClipboard = 3
    }

    enum APISubMode: Int, CaseIterable {
        case request = 0
        case collection = 1
        case webSocket = 2
    }

    @State private var selectedTab: ToolTab = .cpJudge
    @State var apiSubMode: APISubMode = .request

    // 1. CP Test Judge State
    @State var testCases: [CPTestCaseItem] = [
        CPTestCaseItem(input: "5\n42 7 19 88 3\n", expectedOutput: "3 7 19 42 88")
    ]
    @State var isJudging: Bool = false
    @State var cpJudgeTask: Task<Void, Never>? = nil
    @State var cpJudgeRunID: UInt64 = 0

    // 2. Mini Postman State
    @State var httpMethod: String = "GET"
    @State var requestURL: String = "https://httpbin.org/get"
    @State var requestHeadersText: String = "Content-Type: application/json"
    @State var requestBodyText: String = "{\n  \"app\": \"3012\"\n}"
    @State var responseStatusBadge: String = ""
    @State var responseLatencyMs: Int = 0
    @State var responseBody: String = ""
    @State var isSendingHTTP: Bool = false
    @State var postmanNotice: String? = nil
    @State var httpRequestTask: Task<Void, Never>? = nil
    @State var httpRequestRunID: UInt64 = 0

    // 2b. .http Collection & Keychain Secret Vault State
    @State var workspaceHTTPFiles: [String] = []
    @State var selectedHTTPFilePath: String = ""
    @State var httpCollectionSource: String = """
    @baseUrl = https://httpbin.org

    ### Health Check (REST)
    GET {{baseUrl}}/get
    Accept: application/json
    Authorization: Bearer {{secret:API_TOKEN}}

    ### GraphQL Sample
    POST {{baseUrl}}/post
    X-Request-Type: GraphQL
    Content-Type: application/json

    query Viewer {
      viewer {
        id
        name
      }
    }

    ### Echo WebSocket
    WS wss://echo.websocket.events
    """
    @State var parsedCollectionDoc: HTTPCollectionDocument = HTTPCollectionDocument(variables: [:], requests: [])
    @State var collectionReferencedSecretKeys: [String] = []
    @State var isCollectionSourceExpanded: Bool = false
    @State var showHTTPSecretVault: Bool = false
    @State var secretVaultRefreshTick: Int = 0
    @State var runningCollectionRequestID: String? = nil
    @State var collectionResponseTitle: String = ""
    @State var collectionResponseStatus: String = ""
    @State var collectionResponseLatencyMs: Int = 0
    @State var collectionResponseBody: String = ""
    @State var collectionNotice: String? = nil
    @State var collectionErrorBanner: String? = nil
    @State var httpScanTask: Task<Void, Never>? = nil
    @State var httpScanRunID: UInt64 = 0
    @State var collectionRequestTask: Task<Void, Never>? = nil
    @State var collectionRequestRunID: UInt64 = 0

    // 2c. Live WebSocket Tester State
    @StateObject var wsController = LiveWebSocketTesterController()
    @State var wsEndpointURL: String = "wss://echo.websocket.events"
    @State var wsMessageDraft: String = "{\"type\": \"ping\", \"app\": \"3012\"}"

    // 3. .env Visual Editor State
    @State var envPairs: [(id: UUID, key: String, value: String, hidden: Bool)] = []
    @State var loadedEnvWorkspaceCanon: String = ""
    @State var newEnvKey: String = ""
    @State var newEnvValue: String = ""
    @State var envSaveNotice: String? = nil
    @State var envSaveIsError: Bool = false
    @State var envHasUnsavedEdits: Bool = false

    // 4. Color Picker & Clipboard History State
    @State var pickedColor: Color = .blue
    @State var clipNotes: [String] = []
    @State var newClipText: String = ""

    public init(
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        sshService: SSHWorkspaceService,
        preferences: EditorPreferences
    ) {
        self.workspace = workspace
        self.runner = runner
        self.sshService = sshService
        self.preferences = preferences
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Developer Tool", selection: $selectedTab) {
                    Text("CP Judge").tag(ToolTab.cpJudge)
                    Text("API Test").tag(ToolTab.miniPostman)
                    Text(".env").tag(ToolTab.envEditor)
                    Text(preferences.tr("Màu & Clip", "Color & Clip")).tag(ToolTab.colorClipboard)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                Divider()

                switch selectedTab {
                case .cpJudge:
                    cpJudgeView
                case .miniPostman:
                    miniPostmanView
                case .envEditor:
                    envEditorView
                case .colorClipboard:
                    colorClipboardView
                }
            }
            .navigationTitle(preferences.tr("Công cụ Lập trình Viên", "Developer Power Tools"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        if envHasUnsavedEdits { saveEnvPairs() }
                        cancelActiveTasks()
                        wsController.disconnect(silent: true)
                        dismiss()
                    }
                }
            }
            .onChange(of: selectedTab) { _ in
                if envHasUnsavedEdits { saveEnvPairs() }
            }
            .onChange(of: httpCollectionSource) { newSource in
                refreshParsedHTTPCollection(newSource)
            }
            .onChange(of: workspace.rootURL) { _ in
                envHasUnsavedEdits = false
                loadedEnvWorkspaceCanon = ""
                envSaveNotice = nil
                envSaveIsError = false
                selectedHTTPFilePath = ""
                workspaceHTTPFiles = []
                cancelActiveTasks()
                loadEnvPairs()
                refreshWorkspaceHTTPFiles(loadFirstIfUnselected: true)
            }
            .onDisappear {
                if envHasUnsavedEdits { saveEnvPairs() }
                cancelActiveTasks()
                wsController.disconnect(silent: true)
            }
            .onAppear {
                refreshParsedHTTPCollection(httpCollectionSource)
                loadEnvPairs()
                loadClipboardHistory()
                refreshWorkspaceHTTPFiles(loadFirstIfUnselected: true)
            }
            .sheet(isPresented: $showHTTPSecretVault) {
                HTTPCollectionSecretVaultSheet(
                    referencedKeys: collectionReferencedSecretKeys,
                    preferences: preferences
                ) {
                    secretVaultRefreshTick += 1
                }
            }
        }
    }

    private func refreshParsedHTTPCollection(_ source: String) {
        parsedCollectionDoc = HTTPCollectionCore.parse(source)
        collectionReferencedSecretKeys = HTTPCollectionCore.referencedSecretKeys(in: source)
    }

    private func cancelActiveTasks() {
        cpJudgeRunID &+= 1
        cpJudgeTask?.cancel()
        cpJudgeTask = nil
        isJudging = false

        httpRequestRunID &+= 1
        httpRequestTask?.cancel()
        httpRequestTask = nil
        isSendingHTTP = false

        collectionRequestRunID &+= 1
        collectionRequestTask?.cancel()
        collectionRequestTask = nil
        runningCollectionRequestID = nil

        httpScanRunID &+= 1
        httpScanTask?.cancel()
        httpScanTask = nil
    }
}
