import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

public struct CPTestCaseItem: Identifiable, Codable, Equatable {
    public let id: UUID
    public var input: String
    public var expectedOutput: String
    public var actualOutput: String = ""
    public var passed: Bool? = nil
    public var durationMs: Int? = nil

    public init(id: UUID = UUID(), input: String, expectedOutput: String) {
        self.id = id
        self.input = input
        self.expectedOutput = expectedOutput
    }
}

public struct DeveloperPowerToolsSheet: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var preferences: EditorPreferences
    @Environment(\.dismiss) private var dismiss

    private enum ToolTab: Int, CaseIterable {
        case cpJudge = 0
        case miniPostman = 1
        case envEditor = 2
        case colorClipboard = 3
    }

    private enum APISubMode: Int, CaseIterable {
        case request = 0
        case collection = 1
        case webSocket = 2
    }

    @State private var selectedTab: ToolTab = .cpJudge
    @State private var apiSubMode: APISubMode = .request

    // 1. CP Test Judge State
    @State private var testCases: [CPTestCaseItem] = [
        CPTestCaseItem(input: "5\n42 7 19 88 3\n", expectedOutput: "3 7 19 42 88")
    ]
    @State private var isJudging: Bool = false

    // 2. Mini Postman State
    @State private var httpMethod: String = "GET"
    @State private var requestURL: String = "https://httpbin.org/get"
    @State private var requestHeadersText: String = "Content-Type: application/json"
    @State private var requestBodyText: String = "{\n  \"app\": \"3012\"\n}"
    @State private var responseStatusBadge: String = ""
    @State private var responseLatencyMs: Int = 0
    @State private var responseBody: String = ""
    @State private var isSendingHTTP: Bool = false
    @State private var postmanNotice: String? = nil

    // 2b. .http Collection & Keychain Secret Vault State
    @State private var workspaceHTTPFiles: [String] = []
    @State private var selectedHTTPFilePath: String = ""
    @State private var httpCollectionSource: String = """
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
    @State private var isCollectionSourceExpanded: Bool = false
    @State private var showHTTPSecretVault: Bool = false
    @State private var secretVaultRefreshTick: Int = 0
    @State private var runningCollectionRequestID: String? = nil
    @State private var collectionResponseTitle: String = ""
    @State private var collectionResponseStatus: String = ""
    @State private var collectionResponseLatencyMs: Int = 0
    @State private var collectionResponseBody: String = ""
    @State private var collectionNotice: String? = nil
    @State private var collectionErrorBanner: String? = nil

    // 2c. Live WebSocket Tester State
    @StateObject private var wsController = LiveWebSocketTesterController()
    @State private var wsEndpointURL: String = "wss://echo.websocket.events"
    @State private var wsMessageDraft: String = "{\"type\": \"ping\", \"app\": \"3012\"}"

    // 3. .env Visual Editor State
    @State private var envPairs: [(id: UUID, key: String, value: String, hidden: Bool)] = []
    @State private var newEnvKey: String = ""
    @State private var newEnvValue: String = ""
    @State private var envSaveNotice: String? = nil
    @State private var envSaveIsError: Bool = false
    @State private var envHasUnsavedEdits: Bool = false

    // 4. Color Picker & Clipboard History State
    @State private var pickedColor: Color = .blue
    @State private var clipNotes: [String] = []
    @State private var newClipText: String = ""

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
                        dismiss()
                    }
                }
            }
            .onChange(of: selectedTab) { _ in
                if envHasUnsavedEdits { saveEnvPairs() }
            }
            .onDisappear {
                if envHasUnsavedEdits { saveEnvPairs() }
                wsController.disconnect(silent: true)
            }
            .onAppear {
                loadEnvPairs()
                loadClipboardHistory()
                refreshWorkspaceHTTPFiles(loadFirstIfUnselected: true)
            }
            .sheet(isPresented: $showHTTPSecretVault) {
                HTTPCollectionSecretVaultSheet(
                    referencedKeys: HTTPCollectionCore.referencedSecretKeys(in: httpCollectionSource),
                    preferences: preferences
                ) {
                    secretVaultRefreshTick += 1
                }
            }
        }
    }

    // MARK: - 1. Competitive Programming Multi-Test Judge
    private var cpJudgeView: some View {
        Form {
            Section {
                if let tab = workspace.activeTab {
                    HStack {
                        Label(tab.title, systemImage: "doc.text")
                        Spacer()
                        Text(tab.language.rawValue)
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text(preferences.tr("Hãy mở 1 file code (C++, Python, Go...) để chấm test.", "Open a code file to judge test cases."))
                        .foregroundColor(.secondary)
                }

                HStack {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        testCases.append(CPTestCaseItem(input: "", expectedOutput: ""))
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle")
                            Text(preferences.tr("Thêm Test", "Add Test"))
                        }
                        .font(.system(size: 12, weight: .semibold))
                    }

                    Spacer()

                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        Task { await runAllTests() }
                    } label: {
                        HStack(spacing: 6) {
                            if isJudging { ProgressView().scaleEffect(0.75) }
                            Text(preferences.tr("Chấm toàn bộ (\(testCases.count))", "Run All Tests (\(testCases.count))"))
                                .font(.system(size: 12.5, weight: .bold))
                        }
                    }
                    .disabled(isJudging || workspace.activeTab == nil)
                }
            }

            ForEach(Array(testCases.enumerated()), id: \.element.id) { idx, tc in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Test #\(idx + 1)")
                                .font(.system(size: 13, weight: .bold))
                            Spacer()
                            if let ms = tc.durationMs {
                                Text("\(ms) ms")
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                            }
                            if let passed = tc.passed {
                                Text(passed ? "AC" : "WA")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background((passed ? Color.green : Color.red).opacity(0.2))
                                    .foregroundColor(passed ? .green : .red)
                                    .clipShape(Capsule())
                            }
                            Button(role: .destructive) {
                                testCases.removeAll { $0.id == tc.id }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                        }

                        Text("Input (stdin):")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextEditor(text: bindingForTestCaseInput(id: tc.id))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 54)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                        Text("Expected Output:")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextEditor(text: bindingForTestCaseExpected(id: tc.id))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 54)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                        if !tc.actualOutput.isEmpty {
                            Text("Actual Output:")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(tc.actualOutput)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .secondarySystemGroupedBackground))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                                .cornerRadius(6)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func bindingForTestCaseInput(id: UUID) -> Binding<String> {
        Binding(
            get: { testCases.first(where: { $0.id == id })?.input ?? "" },
            set: { newValue in
                if let idx = testCases.firstIndex(where: { $0.id == id }) {
                    testCases[idx].input = newValue
                }
            }
        )
    }

    private func bindingForTestCaseExpected(id: UUID) -> Binding<String> {
        Binding(
            get: { testCases.first(where: { $0.id == id })?.expectedOutput ?? "" },
            set: { newValue in
                if let idx = testCases.firstIndex(where: { $0.id == id }) {
                    testCases[idx].expectedOutput = newValue
                }
            }
        )
    }

    private func runAllTests() async {
        guard let tab = workspace.activeTab, workspace.saveAllTabs() else { return }
        let snapshot = testCases
        let codeSnapshot = tab.content
        let langSnapshot = tab.language
        let titleSnapshot = tab.title
        let rootSnapshot = workspace.rootURL
        let entrySnapshot = workspace.relativePath(for: tab.fileURL)
        isJudging = true
        defer { isJudging = false }

        for item in snapshot {
            guard workspace.rootURL == rootSnapshot else { break }
            let res = await runner.executeCodeSnapshot(
                code: codeSnapshot,
                language: langSnapshot,
                fileName: titleSnapshot,
                stdin: item.input,
                sshService: sshService,
                projectRoot: rootSnapshot,
                entryPath: entrySnapshot,
                bypassCache: false
            )
            guard let idx = testCases.firstIndex(where: { $0.id == item.id }) else { continue }
            let normActual = normalizeCPOutput(res.output)
            let normExpected = normalizeCPOutput(testCases[idx].expectedOutput)
            testCases[idx].actualOutput = res.output
            testCases[idx].durationMs = res.durationMs
            testCases[idx].passed = !res.failed && (normActual == normExpected)
        }
    }

    private func normalizeCPOutput(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var methodAllowsBody: Bool {
        !["GET", "HEAD", "DELETE"].contains(httpMethod)
    }

    // MARK: - 2. Mini Postman REST API Tester + .http Collections + Live WebSocket
    private var miniPostmanView: some View {
        VStack(spacing: 0) {
            Picker("API Mode", selection: $apiSubMode) {
                Text("Request").tag(APISubMode.request)
                Text(".http Collection").tag(APISubMode.collection)
                Text("WebSocket").tag(APISubMode.webSocket)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)

            Divider()

            switch apiSubMode {
            case .request:
                restSingleRequestView
            case .collection:
                httpCollectionView
            case .webSocket:
                liveWebSocketView
            }
        }
    }

    private var restSingleRequestView: some View {
        Form {
            Section(preferences.tr("Yêu cầu HTTP", "HTTP Request")) {
                Picker("Method", selection: $httpMethod) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"], id: \.self) { m in
                        Text(m).tag(m)
                    }
                }
                .pickerStyle(.menu)

                TextField("https://api.example.com/v1/...", text: $requestURL)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Headers (Key: Value per line):")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextEditor(text: $requestHeadersText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 54)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }

                if methodAllowsBody {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Body (JSON / Raw):")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextEditor(text: $requestBodyText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 75)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    }
                }

                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true, compact: true) {
                    Task { await sendHTTPRequest() }
                } label: {
                    HStack(spacing: 6) {
                        if isSendingHTTP { ProgressView().scaleEffect(0.75) }
                        Text(preferences.tr("Gửi Request", "Send Request"))
                    }
                }
                .disabled(isSendingHTTP)
            }

            if !responseStatusBadge.isEmpty || !responseBody.isEmpty {
                Section(preferences.tr("Phản hồi (Response)", "HTTP Response")) {
                    HStack {
                        Text(responseStatusBadge)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(responseStatusBadge.hasPrefix("HTTP 2") ? Color.green.opacity(0.2) : Color.orange.opacity(0.2))
                            .foregroundColor(responseStatusBadge.hasPrefix("HTTP 2") ? .green : .orange)
                            .clipShape(Capsule())
                        Spacer()
                        Text("\(responseLatencyMs) ms")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = responseBody
                        } label: {
                            Text(preferences.tr("Copy JSON", "Copy"))
                        }
                    }

                    ScrollView {
                        Text(responseBody)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(minHeight: 140, maxHeight: 260)
                }
            }

            Section(preferences.tr("Xuất Code 1-Chạm", "1-Tap Client Codegen")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = generateCurlCode()
                            postmanNotice = "Copied cURL command."
                        } label: {
                            Text("Copy cURL")
                        }
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = generateJSFetchCode()
                            postmanNotice = "Copied JavaScript fetch()."
                        } label: {
                            Text("Copy JS fetch")
                        }
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = generatePythonRequestsCode()
                            postmanNotice = "Copied Python requests code."
                        } label: {
                            Text("Copy Python")
                        }
                    }
                }
                if let postmanNotice {
                    Text(postmanNotice)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }
    }

    // MARK: - 2b. .http / .rest Collection Runner & Code Exporter

    private var httpCollectionView: some View {
        let parsedDoc = HTTPCollectionCore.parse(httpCollectionSource)
        let secretKeys = HTTPCollectionCore.referencedSecretKeys(in: httpCollectionSource)

        return Form {
            Section {
                HStack(spacing: 8) {
                    Picker(preferences.tr("Tệp .http", ".http File"), selection: $selectedHTTPFilePath) {
                        Text(preferences.tr("Scratch (Dán / Nháp)", "Scratch (Paste / Draft)")).tag("")
                        ForEach(workspaceHTTPFiles, id: \.self) { relPath in
                            Text(relPath).tag(relPath)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: selectedHTTPFilePath) { newRelPath in
                        loadSelectedHTTPFile(relativePath: newRelPath)
                    }

                    Spacer(minLength: 4)

                    Button {
                        refreshWorkspaceHTTPFiles(loadFirstIfUnselected: false)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                }

                HStack(spacing: 8) {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        saveCollectionToWorkspace()
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                        Text(
                            selectedHTTPFilePath.isEmpty
                                ? preferences.tr("Lưu .3012/requests/api.http", "Save .3012/requests/api.http")
                                : preferences.tr("Lưu file", "Save File")
                        )
                    }

                    Spacer(minLength: 4)

                    IDEPillButton(prominence: .secondary, tint: secretKeys.contains(where: { !hasCollectionSecret($0) }) ? .orange : .green) {
                        showHTTPSecretVault = true
                    } label: {
                        Image(systemName: "lock.shield")
                        Text(preferences.tr("Kho Secret", "Secrets"))
                    }
                }

                DisclosureGroup(
                    isExpanded: $isCollectionSourceExpanded
                ) {
                    TextEditor(text: $httpCollectionSource)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 150, maxHeight: 260)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25))
                        )
                        .padding(.vertical, 4)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Chỉnh sửa / dán nội dung .http", "Edit / Paste .http Source"))
                            .font(.system(size: 13, weight: .semibold))
                    }
                }

                if let collectionNotice {
                    Text(collectionNotice)
                        .font(.caption)
                        .foregroundColor(.green)
                }
                if let collectionErrorBanner {
                    Text(collectionErrorBanner)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } header: {
                Text(preferences.tr("Bộ sưu tập .http / .rest", ".http / .rest Collection"))
            } footer: {
                Text(
                    preferences.tr(
                        "Tự đọc .3012/requests/*.http và các file .http/.rest trong dự án. Biến {{secret:KEY}} được nạp từ iOS Keychain, không bao giờ ghi mật khẩu vào file.",
                        "Loads .3012/requests/*.http and workspace .http/.rest files. {{secret:KEY}} resolves from iOS Keychain and is never written into files."
                    )
                )
            }

            if !parsedDoc.variables.isEmpty || !secretKeys.isEmpty {
                Section(preferences.tr("Biến @var & Keychain Secrets", "@variables & Keychain Secrets")) {
                    if !parsedDoc.variables.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(parsedDoc.variables.keys.sorted(), id: \.self) { key in
                                    let val = parsedDoc.variables[key] ?? ""
                                    Text("@\(key) = \(val)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.12))
                                        .foregroundColor(.primary)
                                        .cornerRadius(6)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if !secretKeys.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(secretKeys, id: \.self) { key in
                                        let saved = hasCollectionSecret(key)
                                        Button {
                                            showHTTPSecretVault = true
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: saved ? "checkmark.circle.fill" : "key")
                                                    .font(.system(size: 10.5))
                                                Text("secret:\(key)")
                                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background((saved ? Color.green : Color.orange).opacity(0.15))
                                            .foregroundColor(saved ? .green : .orange)
                                            .clipShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .id(secretVaultRefreshTick)
                    }
                }
            }

            Section(
                preferences.tr(
                    "Danh sách Request (\(parsedDoc.requests.count))",
                    "Parsed Requests (\(parsedDoc.requests.count))"
                )
            ) {
                if parsedDoc.requests.isEmpty {
                    Text(
                        preferences.tr(
                            "Chưa phát hiện request nào. Dùng định dạng `GET https://...`, phân tách bằng `### Tên`.",
                            "No requests detected. Use `GET https://...` blocks separated by `### Name`."
                        )
                    )
                    .font(.footnote)
                    .foregroundColor(.secondary)
                } else {
                    ForEach(parsedDoc.requests) { req in
                        collectionRequestCard(req, document: parsedDoc)
                    }
                }
            }

            if !collectionResponseStatus.isEmpty || !collectionResponseBody.isEmpty {
                Section(
                    collectionResponseTitle.isEmpty
                        ? preferences.tr("Phản hồi Collection", "Collection Response")
                        : collectionResponseTitle
                ) {
                    HStack {
                        Text(collectionResponseStatus)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(collectionResponseStatus.hasPrefix("HTTP 2") ? Color.green.opacity(0.2) : Color.orange.opacity(0.2))
                            .foregroundColor(collectionResponseStatus.hasPrefix("HTTP 2") ? .green : .orange)
                            .clipShape(Capsule())
                        Spacer()
                        Text("\(collectionResponseLatencyMs) ms")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = collectionResponseBody
                            collectionNotice = preferences.tr("Đã copy nội dung phản hồi.", "Copied response body.")
                        } label: {
                            Text("Copy")
                        }
                    }

                    ScrollView {
                        Text(collectionResponseBody)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(minHeight: 130, maxHeight: 260)
                }
            }
        }
    }

    @ViewBuilder
    private func collectionRequestCard(
        _ req: HTTPCollectionRequest,
        document: HTTPCollectionDocument
    ) -> some View {
        let isRunning = (runningCollectionRequestID == req.id)
        let methodColor = httpMethodBadgeColor(req.method, kind: req.kind)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(req.method)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(methodColor.opacity(0.18))
                    .foregroundColor(methodColor)
                    .cornerRadius(4)

                if req.kind == .graphql {
                    Text("GraphQL")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.16))
                        .foregroundColor(.purple)
                        .clipShape(Capsule())
                } else if req.kind == .websocket {
                    Text("WS")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.teal.opacity(0.16))
                        .foregroundColor(.teal)
                        .clipShape(Capsule())
                }

                Text(req.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text("L\(req.lineNumber)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Text(req.rawURL)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)

            HStack(spacing: 8) {
                IDEPillButton(prominence: .prominent, tint: req.kind == .websocket ? .teal : .accentColor) {
                    Task { await runCollectionRequest(req, document: document) }
                } label: {
                    if isRunning {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: req.kind == .websocket ? "arrow.left.arrow.right.circle" : "play.fill")
                    }
                    Text(req.kind == .websocket ? preferences.tr("Mở WS", "Open WS") : preferences.tr("Chạy", "Run"))
                }
                .disabled(runningCollectionRequestID != nil)

                Menu {
                    Button {
                        copyExportedCollectionRequest(req, document: document, format: .curl)
                    } label: {
                        Label("Copy cURL (Redacted)", systemImage: "terminal")
                    }
                    Button {
                        copyExportedCollectionRequest(req, document: document, format: .fetchJS)
                    } label: {
                        Label("Copy JS fetch (Redacted)", systemImage: "curlybraces")
                    }
                    Button {
                        copyExportedCollectionRequest(req, document: document, format: .swiftURLSession)
                    } label: {
                        Label("Copy Swift URLSession (Redacted)", systemImage: "swift")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                        Text(preferences.tr("Xuất Code", "Export"))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.12)))
                }

                Spacer()

                if !req.headers.isEmpty {
                    Text("\(req.headers.count)H")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private enum CollectionExportFormat {
        case curl
        case fetchJS
        case swiftURLSession
    }

    private func httpMethodBadgeColor(_ method: String, kind: HTTPRequestKind) -> Color {
        if kind == .graphql { return .purple }
        if kind == .websocket { return .teal }
        switch method.uppercased() {
        case "GET": return .green
        case "POST": return .blue
        case "PUT", "PATCH": return .orange
        case "DELETE": return .red
        default: return .secondary
        }
    }

    private static let maxHTTPCollectionFileBytes: Int64 = 512 * 1024

    private static func httpSecretKeychainKey(for secretName: String) -> String {
        "3012.http.secret.\(secretName)"
    }

    private func resolveCollectionSecret(_ key: String) -> String? {
        guard let value = KeychainVault.loadString(forKey: Self.httpSecretKeychainKey(for: key)),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private func hasCollectionSecret(_ key: String) -> Bool {
        resolveCollectionSecret(key) != nil
    }

    private func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    private func isRegularNonSymlinkFilePath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
    }

    private func isDirectoryNonSymlinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    private func regularNonSymlinkFileSize(_ path: String) -> Int64? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { return nil }
        return Int64(st.st_size)
    }

    private func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in parts {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkPath(current.path) {
                return true
            }
        }
        return false
    }

    private func isCanonicalPathInsideRoot(_ url: URL, rootCanon: String) -> Bool {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        return targetCanon.hasPrefix(rootPrefix)
    }

    private func isCanonicalPathInsideOrEqualRoot(_ url: URL, rootCanon: String) -> Bool {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        if targetCanon == rootCanon { return true }
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        return targetCanon.hasPrefix(rootPrefix)
    }

    private func scrubCollectionSecrets(_ text: String, secretValues: [String]) -> String {
        guard !text.isEmpty, !secretValues.isEmpty else { return text }
        var result = text
        for secret in secretValues where !secret.isEmpty {
            result = result.replacingOccurrences(of: secret, with: "<REDACTED>")
        }
        return result
    }

    private func resolveExplicitSecretTemplates(in text: String) -> (resolved: String, redacted: String, secretValues: [String], missingKeys: [String]) {
        let keys = HTTPCollectionCore.referencedSecretKeys(in: text)
        guard !keys.isEmpty else {
            return (text, text, [], [])
        }
        var secretValues: [String] = []
        var seenSecrets: Set<String> = []
        var missingKeys: [String] = []
        var seenMissing: Set<String> = []
        var resolvedOut = ""
        var redactedOut = ""
        resolvedOut.reserveCapacity(text.count)
        redactedOut.reserveCapacity(text.count)

        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard let openRange = text.range(of: "{{", range: cursor..<text.endIndex) else {
                let tail = text[cursor...]
                resolvedOut += tail
                redactedOut += tail
                break
            }
            let prefix = text[cursor..<openRange.lowerBound]
            resolvedOut += prefix
            redactedOut += prefix
            let tokenStart = openRange.upperBound
            guard let closeRange = text.range(of: "}}", range: tokenStart..<text.endIndex) else {
                let tail = text[openRange.lowerBound...]
                resolvedOut += tail
                redactedOut += tail
                break
            }
            let rawToken = String(text[tokenStart..<closeRange.lowerBound])
            if rawToken.contains("\n") || rawToken.contains("{{") {
                resolvedOut += "{{"
                redactedOut += "{{"
                cursor = tokenStart
                continue
            }
            let trimmed = rawToken.trimmingCharacters(in: .whitespaces)
            let original = String(text[openRange.lowerBound..<closeRange.upperBound])
            if trimmed.lowercased().hasPrefix("secret:") {
                let key = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty, let secretVal = resolveCollectionSecret(key) {
                    if seenSecrets.insert(secretVal).inserted {
                        secretValues.append(secretVal)
                    }
                    resolvedOut += secretVal
                    redactedOut += "<REDACTED>"
                } else {
                    resolvedOut += original
                    redactedOut += original
                    if !key.isEmpty, seenMissing.insert(key).inserted {
                        missingKeys.append(key)
                    }
                }
            } else {
                resolvedOut += original
                redactedOut += original
            }
            cursor = closeRange.upperBound
        }
        return (resolvedOut, redactedOut, secretValues, missingKeys)
    }

    private func refreshWorkspaceHTTPFiles(loadFirstIfUnselected: Bool) {
        let root = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(root)
        let fm = FileManager.default
        var found: [String] = []
        var seen: Set<String> = []
        let skipDirs: Set<String> = [".git", "node_modules", ".build", "DerivedData", "Pods", ".swiftpm"]

        let requestsDir = root.appendingPathComponent(".3012/requests", isDirectory: true)
        if !hasSymlinkInRelativeChain(".3012/requests", under: root),
           isDirectoryNonSymlinkPath(requestsDir.path),
           isCanonicalPathInsideRoot(requestsDir, rootCanon: rootCanon),
           let items = try? fm.contentsOfDirectory(at: requestsDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = url.pathExtension.lowercased()
                guard ext == "http" || ext == "rest" else { continue }
                guard isRegularNonSymlinkFilePath(url.path),
                      isCanonicalPathInsideRoot(url, rootCanon: rootCanon),
                      let rel = workspace.relativePathIfInsideRoot(url),
                      AgentFilePatchEngine.isSafeRelativePath(rel),
                      !AgentContextSecretGuard.isSensitivePath(rel),
                      !hasSymlinkInRelativeChain(rel, under: root) else {
                    continue
                }
                if seen.insert(rel).inserted {
                    found.append(rel)
                }
            }
        }

        if let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) {
            while let obj = enumerator.nextObject() as? URL {
                // Never call skipDescendants() on symlinks or files on Darwin.
                if isSymbolicLinkPath(obj.path) {
                    continue
                }
                if isDirectoryNonSymlinkPath(obj.path) {
                    let name = obj.lastPathComponent
                    let lowerName = name.lowercased()
                    if skipDirs.contains(name)
                        || lowerName == ".ssh"
                        || lowerName == ".aws"
                        || !isCanonicalPathInsideRoot(obj, rootCanon: rootCanon) {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard isRegularNonSymlinkFilePath(obj.path) else { continue }
                let ext = obj.pathExtension.lowercased()
                guard ext == "http" || ext == "rest" else { continue }
                guard isCanonicalPathInsideRoot(obj, rootCanon: rootCanon),
                      let rel = workspace.relativePathIfInsideRoot(obj),
                      AgentFilePatchEngine.isSafeRelativePath(rel),
                      !AgentContextSecretGuard.isSensitivePath(rel),
                      !hasSymlinkInRelativeChain(rel, under: root) else {
                    continue
                }
                if seen.insert(rel).inserted {
                    found.append(rel)
                }
                if found.count >= 40 { break }
            }
        }

        workspaceHTTPFiles = found
        if !selectedHTTPFilePath.isEmpty && !found.contains(selectedHTTPFilePath) {
            selectedHTTPFilePath = ""
        }
        if loadFirstIfUnselected, selectedHTTPFilePath.isEmpty, let first = found.first {
            selectedHTTPFilePath = first
            loadSelectedHTTPFile(relativePath: first)
        }
    }

    private func loadSelectedHTTPFile(relativePath: String) {
        guard !relativePath.isEmpty else { return }
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        guard AgentFilePatchEngine.isSafeRelativePath(relativePath),
              !AgentContextSecretGuard.isSensitivePath(relativePath),
              !hasSymlinkInRelativeChain(relativePath, under: rootURL) else {
            collectionErrorBanner = preferences.tr(
                "Đường dẫn file .http không hợp lệ hoặc bị chặn vì bảo mật.",
                "Invalid or disallowed .http file path."
            )
            return
        }
        let fileURL = rootURL.appendingPathComponent(relativePath)
        guard let fileSize = regularNonSymlinkFileSize(fileURL.path),
              isCanonicalPathInsideRoot(fileURL, rootCanon: rootCanon),
              let resolvedRel = workspace.relativePathIfInsideRoot(fileURL),
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            collectionErrorBanner = preferences.tr(
                "Không thể mở file (không phải tệp thường nằm trong workspace).",
                "Could not open file (not a regular file inside the workspace)."
            )
            return
        }
        guard fileSize <= Self.maxHTTPCollectionFileBytes else {
            collectionErrorBanner = preferences.tr(
                "File .http vượt quá giới hạn 512 KB.",
                ".http file exceeds the 512 KB size limit."
            )
            return
        }
        if let content = try? String(contentsOf: fileURL, encoding: .utf8) {
            httpCollectionSource = content
            collectionNotice = preferences.tr("Đã mở \(relativePath)", "Loaded \(relativePath)")
            collectionErrorBanner = nil
        } else {
            collectionErrorBanner = preferences.tr(
                "Không thể đọc nội dung UTF-8 của \(relativePath).",
                "Could not read UTF-8 content from \(relativePath)."
            )
        }
    }

    private func saveCollectionToWorkspace() {
        let targetRelPath = selectedHTTPFilePath.isEmpty ? ".3012/requests/api.http" : selectedHTTPFilePath
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)

        guard AgentFilePatchEngine.isSafeRelativePath(targetRelPath),
              !AgentContextSecretGuard.isSensitivePath(targetRelPath),
              !hasSymlinkInRelativeChain(targetRelPath, under: rootURL) else {
            collectionErrorBanner = preferences.tr(
                "Đường dẫn lưu .http không hợp lệ hoặc chứa symlink không an toàn.",
                "Target .http path is invalid or contains an unsafe symbolic link."
            )
            return
        }

        let pathComponents = targetRelPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !pathComponents.isEmpty else {
            collectionErrorBanner = preferences.tr("Đường dẫn lưu không hợp lệ.", "Invalid target path.")
            return
        }
        var currentDir = rootURL
        for dirPart in pathComponents.dropLast() {
            currentDir = currentDir.appendingPathComponent(dirPart, isDirectory: true)
            if isSymbolicLinkPath(currentDir.path) {
                collectionErrorBanner = preferences.tr(
                    "Từ chối lưu vì thư mục cha chứa liên kết tượng trưng (symlink).",
                    "Refused to save because an ancestor directory is a symbolic link."
                )
                return
            }
            var st = Darwin.stat()
            if Darwin.lstat(currentDir.path, &st) == 0 {
                let isRealDir = (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
                guard isRealDir, isCanonicalPathInsideRoot(currentDir, rootCanon: rootCanon) else {
                    collectionErrorBanner = preferences.tr(
                        "Thư mục đích nằm ngoài workspace hoặc không hợp lệ.",
                        "Target directory resolves outside the workspace or is invalid."
                    )
                    return
                }
            }
        }

        let targetURL = rootURL.appendingPathComponent(targetRelPath)
        guard !isSymbolicLinkPath(targetURL.path),
              isCanonicalPathInsideRoot(targetURL, rootCanon: rootCanon) else {
            collectionErrorBanner = preferences.tr(
                "Đường dẫn file đích nằm ngoài workspace hoặc là symlink.",
                "Target file resolves outside the workspace or is a symbolic link."
            )
            return
        }
        var existingTargetStat = Darwin.stat()
        if Darwin.lstat(targetURL.path, &existingTargetStat) == 0 {
            let isRealFile = (UInt32(existingTargetStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
            guard isRealFile else {
                collectionErrorBanner = preferences.tr(
                    "Đường dẫn đích không phải tệp thường.",
                    "Target path is not a regular file."
                )
                return
            }
        }

        let parentDir = targetURL.deletingLastPathComponent()
        guard isCanonicalPathInsideOrEqualRoot(parentDir, rootCanon: rootCanon) else {
            collectionErrorBanner = preferences.tr(
                "Thư mục cha nằm ngoài workspace.",
                "Parent directory resolves outside the workspace."
            )
            return
        }

        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            collectionErrorBanner = preferences.tr("Không thể tạo thư mục lưu file.", "Could not create target directory.")
            return
        }

        guard !hasSymlinkInRelativeChain(targetRelPath, under: rootURL),
              isCanonicalPathInsideRoot(targetURL, rootCanon: rootCanon) else {
            collectionErrorBanner = preferences.tr(
                "Đường dẫn file đích không vượt qua kiểm tra an toàn.",
                "Target file failed containment verification."
            )
            return
        }

        if workspace.applyAgentFileEdit(relativePath: targetRelPath, newContent: httpCollectionSource) {
            selectedHTTPFilePath = targetRelPath
            refreshWorkspaceHTTPFiles(loadFirstIfUnselected: false)
            collectionNotice = preferences.tr("Đã lưu \(targetRelPath) (không lưu secret thô).", "Saved \(targetRelPath) (secrets stay in Keychain).")
            collectionErrorBanner = nil
        } else {
            collectionErrorBanner = preferences.tr("Không thể lưu file \(targetRelPath).", "Could not save \(targetRelPath).")
        }
    }

    private func copyExportedCollectionRequest(
        _ req: HTTPCollectionRequest,
        document: HTTPCollectionDocument,
        format: CollectionExportFormat
    ) {
        var resolvedSecretValues: [String] = []
        var seenSecrets: Set<String> = []
        let recordSecretValue: (String) -> Void = { key in
            if let value = resolveCollectionSecret(key), !value.isEmpty, seenSecrets.insert(value).inserted {
                resolvedSecretValues.append(value)
            }
        }

        for referencedKey in HTTPCollectionCore.referencedSecretKeys(in: httpCollectionSource) {
            recordSecretValue(referencedKey)
        }

        let redactedResolver: (String) -> String? = { key in
            recordSecretValue(key)
            return "<REDACTED>"
        }
        let urlRes = HTTPCollectionCore.interpolate(req.rawURL, fileVariables: document.variables, secretResolver: redactedResolver)
        let resolvedHeaders = req.headers.map { pair in
            let interpolated = HTTPCollectionCore.interpolate(pair.value, fileVariables: document.variables, secretResolver: redactedResolver)
            return HTTPHeaderPair(key: pair.key, value: interpolated.resolved)
        }
        let bodyRes = HTTPCollectionCore.interpolate(req.body, fileVariables: document.variables, secretResolver: redactedResolver)

        let snippet: String
        let label: String
        switch format {
        case .curl:
            snippet = HTTPCollectionCore.exportCurl(
                request: req,
                resolvedURL: urlRes.resolved,
                resolvedHeaders: resolvedHeaders,
                resolvedBody: bodyRes.resolved,
                redactSecrets: true,
                secretValues: resolvedSecretValues
            )
            label = "cURL"
        case .fetchJS:
            snippet = HTTPCollectionCore.exportFetchJS(
                request: req,
                resolvedURL: urlRes.resolved,
                resolvedHeaders: resolvedHeaders,
                resolvedBody: bodyRes.resolved,
                redactSecrets: true,
                secretValues: resolvedSecretValues
            )
            label = "JS fetch"
        case .swiftURLSession:
            snippet = HTTPCollectionCore.exportSwiftURLSession(
                request: req,
                resolvedURL: urlRes.resolved,
                resolvedHeaders: resolvedHeaders,
                resolvedBody: bodyRes.resolved,
                redactSecrets: true,
                secretValues: resolvedSecretValues
            )
            label = "Swift URLSession"
        }

        UIPasteboard.general.string = snippet
        collectionNotice = preferences.tr("Đã copy \(label) (đã ẩn secret).", "Copied \(label) snippet (secrets redacted).")
        collectionErrorBanner = nil
    }

    private func runCollectionRequest(_ req: HTTPCollectionRequest, document: HTTPCollectionDocument) async {
        collectionNotice = nil
        collectionErrorBanner = nil

        var resolvedSecretValues: [String] = []
        var seenSecrets: Set<String> = []
        let trackingSecretResolver: (String) -> String? = { key in
            guard let value = resolveCollectionSecret(key) else { return nil }
            if seenSecrets.insert(value).inserted {
                resolvedSecretValues.append(value)
            }
            return value
        }

        var allMissing: [String] = []
        let urlInterp = HTTPCollectionCore.interpolate(req.rawURL, fileVariables: document.variables, secretResolver: trackingSecretResolver)
        allMissing.append(contentsOf: urlInterp.missingKeys)

        var resolvedHeaders: [HTTPHeaderPair] = []
        for header in req.headers {
            let valInterp = HTTPCollectionCore.interpolate(header.value, fileVariables: document.variables, secretResolver: trackingSecretResolver)
            allMissing.append(contentsOf: valInterp.missingKeys)
            resolvedHeaders.append(HTTPHeaderPair(key: header.key, value: valInterp.resolved))
        }

        let bodyInterp = HTTPCollectionCore.interpolate(req.body, fileVariables: document.variables, secretResolver: trackingSecretResolver)
        allMissing.append(contentsOf: bodyInterp.missingKeys)

        var dedupMissing: [String] = []
        var seenMissing: Set<String> = []
        for key in allMissing where seenMissing.insert(key).inserted {
            dedupMissing.append(key)
        }
        if !dedupMissing.isEmpty {
            collectionErrorBanner = preferences.tr(
                "Thiếu biến/secret: \(dedupMissing.joined(separator: ", ")). Hãy thêm trong Kho Secret (Keychain).",
                "Missing variables/secrets: \(dedupMissing.joined(separator: ", ")). Add them in Keychain Secrets."
            )
            return
        }

        let cleanURL = urlInterp.resolved.trimmingCharacters(in: .whitespacesAndNewlines)
        let redactedResolver: (String) -> String? = { _ in "<REDACTED>" }
        let templatePreserveResolver: (String) -> String? = { key in "{{secret:\(key)}}" }

        let safeRedactedURL = scrubCollectionSecrets(
            HTTPCollectionCore.interpolate(req.rawURL, fileVariables: document.variables, secretResolver: redactedResolver)
                .resolved
                .trimmingCharacters(in: .whitespacesAndNewlines),
            secretValues: resolvedSecretValues
        )
        let safeTemplateWSURL = scrubCollectionSecrets(
            HTTPCollectionCore.interpolate(req.rawURL, fileVariables: document.variables, secretResolver: templatePreserveResolver)
                .resolved
                .trimmingCharacters(in: .whitespacesAndNewlines),
            secretValues: resolvedSecretValues
        )
        let safeTemplateWSBody = scrubCollectionSecrets(
            HTTPCollectionCore.interpolate(req.body, fileVariables: document.variables, secretResolver: templatePreserveResolver)
                .resolved,
            secretValues: resolvedSecretValues
        )

        // WebSocket requests route directly to the Live WebSocket Tester tab
        if req.kind == .websocket {
            wsEndpointURL = safeTemplateWSURL.isEmpty ? req.rawURL : safeTemplateWSURL
            if !req.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                wsMessageDraft = safeTemplateWSBody
            }
            apiSubMode = .webSocket
            wsController.connect(
                rawURL: cleanURL,
                displayURL: safeRedactedURL.isEmpty ? req.rawURL : safeRedactedURL,
                headers: resolvedHeaders,
                secretValues: resolvedSecretValues
            )
            return
        }

        guard let url = URL(string: cleanURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            let safeURLDisplay = safeRedactedURL.isEmpty ? req.rawURL : safeRedactedURL
            collectionResponseTitle = req.name
            collectionResponseStatus = "INVALID URL"
            collectionResponseBody = preferences.tr("URL không hợp lệ: \(safeURLDisplay)", "Invalid HTTP/HTTPS URL: \(safeURLDisplay)")
            return
        }

        runningCollectionRequestID = req.id
        collectionResponseTitle = req.name
        let start = Date()
        defer { runningCollectionRequestID = nil }

        var urlReq = URLRequest(url: url)
        let effectiveMethod: String
        if req.kind == .graphql && req.method.uppercased() == "GRAPHQL" {
            effectiveMethod = "POST"
        } else {
            effectiveMethod = req.method.uppercased()
        }
        urlReq.httpMethod = effectiveMethod
        urlReq.timeoutInterval = 20

        var hasContentType = false
        for pair in resolvedHeaders {
            if pair.key.lowercased() == "content-type" {
                hasContentType = true
            }
            urlReq.setValue(pair.value, forHTTPHeaderField: pair.key)
        }

        let trimmedBody = bodyInterp.resolved.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty && !["GET", "HEAD"].contains(effectiveMethod) {
            if req.kind == .graphql && !trimmedBody.hasPrefix("{") {
                if !hasContentType {
                    urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
                let payload: [String: Any] = ["query": bodyInterp.resolved]
                urlReq.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [])
            } else {
                urlReq.httpBody = Data(bodyInterp.resolved.utf8)
            }
        }

        do {
            let (data, resp) = try await URLSession.shared.data(for: urlReq)
            collectionResponseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            collectionResponseStatus = "HTTP \(status)"
            if let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                collectionResponseBody = prettyStr
            } else {
                collectionResponseBody = String(data: data, encoding: .utf8) ?? "<\(data.count) bytes>"
            }
        } catch {
            collectionResponseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            collectionResponseStatus = "ERROR"
            collectionResponseBody = scrubCollectionSecrets(error.localizedDescription, secretValues: resolvedSecretValues)
        }
    }

    // MARK: - 2c. Live WebSocket Tester (iOS 15+ URLSessionWebSocketTask)

    private var liveWebSocketView: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    Circle()
                        .fill(wsController.isConnected ? Color.green : (wsController.isConnecting ? Color.blue : Color.secondary.opacity(0.5)))
                        .frame(width: 9, height: 9)
                    Text(
                        wsController.isConnected
                            ? preferences.tr("Đã kết nối (Connected)", "Connected")
                            : (wsController.isConnecting
                                ? preferences.tr("Đang kết nối...", "Connecting...")
                                : preferences.tr("Chưa kết nối (Disconnected)", "Disconnected"))
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(wsController.isConnected ? .green : (wsController.isConnecting ? .blue : .secondary))

                    Spacer()

                    if wsController.isConnected || wsController.isConnecting {
                        IDEPillButton(prominence: .destructive, tint: .red) {
                            wsController.disconnect(silent: false)
                        } label: {
                            Image(systemName: "xmark.circle")
                            Text(preferences.tr("Ngắt", "Disconnect"))
                        }
                    } else {
                        IDEPillButton(prominence: .prominent, tint: .teal) {
                            let resolved = resolveExplicitSecretTemplates(in: wsEndpointURL)
                            if !resolved.missingKeys.isEmpty {
                                wsController.statusDetail = preferences.tr(
                                    "Thiếu secret: \(resolved.missingKeys.joined(separator: ", "))",
                                    "Missing secrets: \(resolved.missingKeys.joined(separator: ", "))"
                                )
                                return
                            }
                            wsController.connect(
                                rawURL: resolved.resolved,
                                displayURL: resolved.redacted,
                                secretValues: resolved.secretValues
                            )
                        } label: {
                            Image(systemName: "arrow.left.arrow.right.circle")
                            Text(preferences.tr("Kết nối", "Connect"))
                        }
                    }
                }

                TextField("wss://echo.websocket.events", text: $wsEndpointURL)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .disabled(wsController.isConnected || wsController.isConnecting)

                if !wsController.statusDetail.isEmpty {
                    Text(wsController.statusDetail)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text(preferences.tr("Kết nối WebSocket (ws:// / wss://)", "WebSocket Connection (ws:// / wss://)"))
            }

            Section(preferences.tr("Gửi tin nhắn (Text Frame)", "Send Text Message")) {
                TextEditor(text: $wsMessageDraft)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 62, maxHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true, compact: true) {
                    let resolved = resolveExplicitSecretTemplates(in: wsMessageDraft)
                    if !resolved.missingKeys.isEmpty {
                        wsController.statusDetail = preferences.tr(
                            "Thiếu secret: \(resolved.missingKeys.joined(separator: ", "))",
                            "Missing secrets: \(resolved.missingKeys.joined(separator: ", "))"
                        )
                        return
                    }
                    Task {
                        await wsController.send(
                            text: resolved.resolved,
                            displayText: resolved.redacted,
                            secretValues: resolved.secretValues
                        )
                    }
                } label: {
                    Image(systemName: "paperplane")
                    Text(preferences.tr("Gửi tin nhắn", "Send Message"))
                }
                .disabled(!wsController.isConnected || wsMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section {
                HStack {
                    Text(
                        preferences.tr(
                            "\(wsController.messages.count) sự kiện",
                            "\(wsController.messages.count) entries"
                        )
                    )
                    .font(.caption.monospaced())
                    .foregroundColor(.secondary)
                    Spacer()
                    if !wsController.messages.isEmpty {
                        IDEPillButton(prominence: .secondary, tint: .secondary) {
                            wsController.clearLog()
                        } label: {
                            Image(systemName: "trash")
                            Text(preferences.tr("Xoá log", "Clear"))
                        }
                    }
                }

                if wsController.messages.isEmpty {
                    Text(
                        preferences.tr(
                            "Chưa có tin nhắn. Nhập địa chỉ ws:// hoặc wss:// rồi bấm Kết nối.",
                            "No messages yet. Enter a ws:// or wss:// URL and tap Connect."
                        )
                    )
                    .font(.footnote)
                    .foregroundColor(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(wsController.messages) { entry in
                                webSocketLogRow(entry)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(minHeight: 150, maxHeight: 280)
                }
            } header: {
                Text(preferences.tr("Nhật ký WebSocket Trực tiếp", "Live Message Log"))
            }
        }
    }

    @ViewBuilder
    private func webSocketLogRow(_ entry: WebSocketLogEntry) -> some View {
        let badge = entry.direction.badgeMeta
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(badge.label)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(badge.color.opacity(0.18))
                    .foregroundColor(badge.color)
                    .cornerRadius(4)
                Text(entry.formattedTime)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
            }
            Text(entry.payload)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(7)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(badge.color.opacity(0.22), lineWidth: 0.75)
        )
        .cornerRadius(7)
    }

    private func sendHTTPRequest() async {
        guard let url = URL(string: requestURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            responseStatusBadge = "INVALID URL"
            responseBody = preferences.tr(
                "Chỉ hỗ trợ URL http:// hoặc https:// (chặn file:// và giao thức khác).",
                "Only http:// and https:// URLs are allowed (file:// and other schemes are blocked)."
            )
            return
        }
        isSendingHTTP = true
        let start = Date()
        defer { isSendingHTTP = false }

        var req = URLRequest(url: url)
        req.httpMethod = httpMethod
        req.timeoutInterval = 20
        for header in parsedHeaders() {
            req.setValue(header.value, forHTTPHeaderField: header.key)
        }
        if methodAllowsBody && !requestBodyText.isEmpty {
            req.httpBody = Data(requestBodyText.utf8)
        }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            responseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            responseStatusBadge = "HTTP \(status)"
            if let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                responseBody = prettyStr
            } else {
                responseBody = String(data: data, encoding: .utf8) ?? "<\(data.count) bytes>"
            }
        } catch {
            responseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            responseStatusBadge = "ERROR"
            responseBody = error.localizedDescription
        }
    }

    private func parsedHeaders() -> [(key: String, value: String)] {
        requestHeadersText.components(separatedBy: .newlines).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let k = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let v = String(parts[1]).trimmingCharacters(in: .whitespaces)
            return k.isEmpty ? nil : (key: k, value: v)
        }
    }

    private func shellSingleQuoteEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "'", with: "'\\''")
    }

    private func jsonStringLiteral(_ raw: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [raw], options: []),
           let encoded = String(data: data, encoding: .utf8),
           encoded.count >= 2 {
            return String(encoded.dropFirst().dropLast())
        }
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    private func generateCurlCode() -> String {
        let cleanURL = requestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var cmd = "curl -X \(httpMethod) '\(shellSingleQuoteEscape(cleanURL))'"
        for h in parsedHeaders() {
            cmd += " -H '\(shellSingleQuoteEscape("\(h.key): \(h.value)"))'"
        }
        if methodAllowsBody && !requestBodyText.isEmpty {
            cmd += " --data-raw '\(shellSingleQuoteEscape(requestBodyText))'"
        }
        return cmd
    }

    private func generateJSFetchCode() -> String {
        let cleanURL = requestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let headersList = parsedHeaders()
        let headersObjectLines: String
        if headersList.isEmpty {
            headersObjectLines = "    \"Content-Type\": \"application/json\""
        } else {
            headersObjectLines = headersList.map {
                "    \(jsonStringLiteral($0.key)): \(jsonStringLiteral($0.value))"
            }.joined(separator: ",\n")
        }
        let bodyLine = (methodAllowsBody && !requestBodyText.isEmpty)
            ? ",\n  body: \(jsonStringLiteral(requestBodyText))"
            : ""
        return """
        const res = await fetch(\(jsonStringLiteral(cleanURL)), {
          method: \(jsonStringLiteral(httpMethod)),
          headers: {
        \(headersObjectLines)
          }\(bodyLine)
        });
        console.log(res.status, await res.text());
        """
    }

    private func generatePythonRequestsCode() -> String {
        let cleanURL = requestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let headersList = parsedHeaders()
        let headersArg: String
        if headersList.isEmpty {
            headersArg = ""
        } else {
            let entries = headersList.map {
                "\(jsonStringLiteral($0.key)): \(jsonStringLiteral($0.value))"
            }.joined(separator: ", ")
            headersArg = ", headers={\(entries)}"
        }
        let dataArg = (methodAllowsBody && !requestBodyText.isEmpty)
            ? ", data=\(jsonStringLiteral(requestBodyText))"
            : ""
        return """
        import requests
        r = requests.request(\(jsonStringLiteral(httpMethod)), \(jsonStringLiteral(cleanURL))\(headersArg)\(dataArg))
        print(r.status_code, r.text)
        """
    }

    // MARK: - 3. Visual .env Secret Editor
    private var envEditorView: some View {
        Form {
            Section {
                HStack {
                    TextField("KEY_NAME", text: $newEnvKey)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("value", text: $newEnvValue)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let k = newEnvKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty else { return }
                        envPairs.append((id: UUID(), key: k, value: newEnvValue, hidden: true))
                        newEnvKey = ""
                        newEnvValue = ""
                        saveEnvPairs()
                    } label: {
                        Text("+")
                            .font(.system(size: 13, weight: .bold))
                    }
                }
            } header: {
                Text(preferences.tr("Thêm biến môi trường (.env)", "Add Variable to .env"))
            }

            Section(preferences.tr("Biến đang có trong .env", "Workspace .env Variables")) {
                if envPairs.isEmpty {
                    Text(preferences.tr("Chưa có biến nào trong .env", "No variables yet in .env"))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(envPairs, id: \.id) { pair in
                        HStack(spacing: 8) {
                            Text(pair.key)
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .frame(minWidth: 90, alignment: .leading)
                            if pair.hidden {
                                SecureField("value", text: bindingForEnvValue(id: pair.id))
                                    .font(.system(size: 12, design: .monospaced))
                            } else {
                                TextField("value", text: bindingForEnvValue(id: pair.id))
                                    .font(.system(size: 12, design: .monospaced))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                            }
                            Button {
                                if let curIdx = envPairs.firstIndex(where: { $0.id == pair.id }) {
                                    envPairs[curIdx].hidden.toggle()
                                }
                            } label: {
                                Image(systemName: pair.hidden ? "eye" : "eye.slash")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.borderless)
                            Button(role: .destructive) {
                                envPairs.removeAll { $0.id == pair.id }
                                saveEnvPairs()
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Button {
                    saveEnvPairs()
                } label: {
                    Label(preferences.tr("Lưu file .env ngay (tự đồng bộ PC)", "Save .env Now (Auto-Syncs to PC)"), systemImage: "checkmark.circle.fill")
                }

                if let envSaveNotice {
                    Text(envSaveNotice)
                        .font(.caption)
                        .foregroundColor(envSaveIsError ? .red : .green)
                }
            }
        }
    }

    private func bindingForEnvValue(id: UUID) -> Binding<String> {
        Binding(
            get: { envPairs.first(where: { $0.id == id })?.value ?? "" },
            set: { newValue in
                if let idx = envPairs.firstIndex(where: { $0.id == id }) {
                    envPairs[idx].value = newValue
                    envHasUnsavedEdits = true
                }
            }
        )
    }

    private func parseEnvKeyValueLine(_ rawLine: String) -> (key: String, value: String)? {
        var trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        if trimmed.hasPrefix("export ") {
            trimmed = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        guard let eqIdx = trimmed.firstIndex(of: "=") else { return nil }
        let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        var value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
        if value.count >= 2,
           ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))) {
            value = String(value.dropFirst().dropLast())
        }
        return (key, value)
    }

    private func loadEnvPairs() {
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let envURL = rootURL.appendingPathComponent(".env")
        guard !isSymbolicLinkPath(envURL.path),
              isCanonicalPathInsideRoot(envURL, rootCanon: rootCanon) else {
            envPairs = []
            envHasUnsavedEdits = false
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối đọc .env: tệp là symlink hoặc nằm ngoài workspace.",
                "Blocked reading .env: file is a symbolic link or resolves outside the workspace."
            )
            return
        }
        var st = Darwin.stat()
        if Darwin.lstat(envURL.path, &st) == 0 {
            guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                envPairs = []
                envHasUnsavedEdits = false
                envSaveIsError = true
                envSaveNotice = preferences.tr(
                    "Từ chối đọc .env: đường dẫn không phải tệp thường.",
                    "Blocked reading .env: path is not a regular file."
                )
                return
            }
        }
        guard let text = try? String(contentsOf: envURL, encoding: .utf8) else {
            envPairs = []
            return
        }
        var loaded: [(id: UUID, key: String, value: String, hidden: Bool)] = []
        for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            guard let parsed = parseEnvKeyValueLine(rawLine) else { continue }
            loaded.append((id: UUID(), key: parsed.key, value: parsed.value, hidden: true))
        }
        envPairs = loaded
        envHasUnsavedEdits = false
    }

    private func sanitizeEnvField(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    private func formatEnvLine(key: String, value: String) -> String {
        let k = sanitizeEnvField(key).trimmingCharacters(in: .whitespacesAndNewlines)
        let v = sanitizeEnvField(value)
        let needsQuotes = v.contains("#") || v.hasPrefix(" ") || v.hasSuffix(" ")
        if needsQuotes {
            let escaped = v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\(k)=\"\(escaped)\""
        }
        return "\(k)=\(v)"
    }

    private func saveEnvPairs() {
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let envURL = rootURL.appendingPathComponent(".env")
        guard !isSymbolicLinkPath(envURL.path),
              isCanonicalPathInsideRoot(envURL, rootCanon: rootCanon) else {
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Từ chối lưu .env: tệp là symlink hoặc nằm ngoài workspace.",
                "Blocked saving .env: file is a symbolic link or resolves outside the workspace."
            )
            return
        }
        var existingStat = Darwin.stat()
        if Darwin.lstat(envURL.path, &existingStat) == 0 {
            guard (UInt32(existingStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                envHasUnsavedEdits = true
                envSaveIsError = true
                envSaveNotice = preferences.tr(
                    "Từ chối lưu .env: đường dẫn không phải tệp thường.",
                    "Blocked saving .env: path is not a regular file."
                )
                return
            }
        }
        let sanitizedPairs = envPairs.compactMap { item -> (key: String, value: String)? in
            let k = sanitizeEnvField(item.key).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { return nil }
            return (key: k, value: sanitizeEnvField(item.value))
        }

        var outputLines: [String] = []
        var consumedIndices = Set<Int>()

        if let existingText = try? String(contentsOf: envURL, encoding: .utf8) {
            let existingLines = existingText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for (lineIndex, rawLine) in existingLines.enumerated() {
                if lineIndex == existingLines.count - 1 && rawLine.isEmpty {
                    continue
                }
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    outputLines.append(rawLine)
                } else if let parsed = parseEnvKeyValueLine(rawLine) {
                    if let matchIdx = sanitizedPairs.indices.first(where: { !consumedIndices.contains($0) && sanitizedPairs[$0].key == parsed.key }) {
                        consumedIndices.insert(matchIdx)
                        let pair = sanitizedPairs[matchIdx]
                        outputLines.append(formatEnvLine(key: pair.key, value: pair.value))
                    }
                    // Deleted keys are omitted
                } else {
                    outputLines.append(rawLine)
                }
            }
        }

        for (idx, pair) in sanitizedPairs.enumerated() where !consumedIndices.contains(idx) {
            outputLines.append(formatEnvLine(key: pair.key, value: pair.value))
        }

        let text = outputLines.isEmpty ? "" : outputLines.joined(separator: "\n") + "\n"
        let saved = workspace.applyAgentFileEdit(relativePath: ".env", newContent: text)
        if saved {
            envHasUnsavedEdits = false
            envSaveIsError = false
            envSaveNotice = preferences.tr("Đã lưu .env (\(sanitizedPairs.count) biến).", "Saved .env (\(sanitizedPairs.count) keys).")
        } else {
            envHasUnsavedEdits = true
            envSaveIsError = true
            envSaveNotice = preferences.tr(
                "Không thể lưu .env (bị Secret Guard hoặc kiểm tra an toàn từ chối).",
                "Failed to save .env (blocked by Secret Guard or workspace safety checks)."
            )
        }
    }

    // MARK: - 4. Color Picker & Clipboard Snippet History
    private var colorClipboardView: some View {
        let uiColor = UIColor(pickedColor)
        var rf: CGFloat = 0
        var gf: CGFloat = 0
        var bf: CGFloat = 0
        var af: CGFloat = 1
        if !uiColor.getRed(&rf, green: &gf, blue: &bf, alpha: &af),
           let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = uiColor.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components, comps.count >= 3 {
            rf = comps[0]
            gf = comps[1]
            bf = comps[2]
        }
        let r = max(0, min(255, Int(round(rf * 255))))
        let g = max(0, min(255, Int(round(gf * 255))))
        let b = max(0, min(255, Int(round(bf * 255))))
        let hexStr = String(format: "#%02X%02X%02X", r, g, b)
        let rgbStr = "rgb(\(r), \(g), \(b))"
        let swiftUIStr = String(format: "Color(red: %.2f, green: %.2f, blue: %.2f)", Double(r) / 255.0, Double(g) / 255.0, Double(b) / 255.0)

        return Form {
            Section(preferences.tr("Chọn & Chuyển mã Màu CSS / SwiftUI", "CSS & SwiftUI Color Generator")) {
                ColorPicker(preferences.tr("Chọn màu trực quan", "Pick Color"), selection: $pickedColor, supportsOpacity: false)
                colorRow("HEX", hexStr)
                colorRow("CSS", rgbStr)
                colorRow("SwiftUI", swiftUIStr)
            }

            Section(preferences.tr("Lịch sử Snippet / Clipboard nhanh", "Quick Snippet & Clipboard Vault")) {
                HStack {
                    TextField(preferences.tr("Lưu nhanh lệnh hoặc đoạn code...", "Save snippet or note..."), text: $newClipText)
                        .font(.system(size: 12.5, design: .monospaced))
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let clean = newClipText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        clipNotes.insert(clean, at: 0)
                        newClipText = ""
                        persistClipboardHistory()
                    } label: {
                        Text(preferences.tr("Lưu", "Save"))
                    }
                }

                Button {
                    if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        clipNotes.insert(clip, at: 0)
                        persistClipboardHistory()
                    }
                } label: {
                    Label(preferences.tr("Lưu nội dung hiện có trong Clipboard", "Capture Current Clipboard"), systemImage: "doc.on.clipboard")
                }

                ForEach(Array(clipNotes.enumerated()), id: \.offset) { idx, note in
                    HStack {
                        Text(note)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(2)
                        Spacer()
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = note
                        } label: {
                            Text(preferences.tr("Copy", "Copy"))
                        }
                        Button(role: .destructive) {
                            if clipNotes.indices.contains(idx) {
                                clipNotes.remove(at: idx)
                                persistClipboardHistory()
                            }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func colorRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.monospaced())
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            IDEPillButton(prominence: .secondary, tint: .accentColor) {
                UIPasteboard.general.string = value
            } label: {
                Text(preferences.tr("Copy", "Copy"))
            }
        }
    }

    private func loadClipboardHistory() {
        clipNotes = UserDefaults.standard.stringArray(forKey: "3012.clipVault") ?? []
    }

    private func persistClipboardHistory() {
        if clipNotes.count > 30 {
            clipNotes = Array(clipNotes.prefix(30))
        }
        UserDefaults.standard.set(clipNotes, forKey: "3012.clipVault")
    }
}

// MARK: - Keychain Secret Vault Sheet for .http Collections

private struct HTTPCollectionSecretVaultSheet: View {
    let referencedKeys: [String]
    @ObservedObject var preferences: EditorPreferences
    let onUpdated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var extraKeys: [String] = []
    @State private var newKeyName: String = ""
    @State private var newKeyValue: String = ""
    @State private var draftValues: [String: String] = [:]
    @State private var savedKeys: Set<String> = []
    @State private var statusBanner: String? = nil

    private var allKeys: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for k in referencedKeys + extraKeys where !k.isEmpty && seen.insert(k).inserted {
            result.append(k)
        }
        return result
    }

    var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    TextField("API_TOKEN", text: $newKeyName)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField(preferences.tr("Giá trị bí mật (lưu trong Keychain)", "Secret value (stored in Keychain)"), text: $newKeyValue)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: true, compact: true) {
                        let cleanKey = newKeyName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanVal = newKeyValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanKey.isEmpty, !cleanVal.isEmpty else { return }
                        KeychainVault.saveString(cleanVal, forKey: "3012.http.secret.\(cleanKey)")
                        if !extraKeys.contains(cleanKey) {
                            extraKeys.append(cleanKey)
                        }
                        savedKeys.insert(cleanKey)
                        newKeyName = ""
                        newKeyValue = ""
                        statusBanner = preferences.tr("Đã lưu secret '\(cleanKey)' vào Keychain.", "Saved secret '\(cleanKey)' to Keychain.")
                        onUpdated()
                    } label: {
                        Image(systemName: "lock.shield")
                        Text(preferences.tr("Lưu Secret vào Keychain", "Save Secret to Keychain"))
                    }
                    .disabled(
                        newKeyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || newKeyValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                } header: {
                    Text(preferences.tr("Thêm Secret cho {{secret:KEY}}", "Add Secret for {{secret:KEY}}"))
                } footer: {
                    Text(
                        preferences.tr(
                            "Secret được mã hoá trong iOS Keychain và không bao giờ ghi vào file .http hoặc sao chép khi xuất cURL/fetch/Swift.",
                            "Secrets are encrypted in iOS Keychain and are never written into .http files or included in redacted exports."
                        )
                    )
                }

                Section(preferences.tr("Các khóa {{secret:...}} trong Collection", "Collection {{secret:...}} Keys")) {
                    if allKeys.isEmpty {
                        Text(preferences.tr("Chưa có biến {{secret:KEY}} nào trong tài liệu .http hiện tại.", "No {{secret:KEY}} placeholders found in the current .http document."))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(allKeys, id: \.self) { key in
                            let isSaved = savedKeys.contains(key)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(key)
                                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    Spacer()
                                    Text(isSaved ? preferences.tr("Đã lưu", "Saved") : preferences.tr("Chưa có", "Missing"))
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background((isSaved ? Color.green : Color.orange).opacity(0.16))
                                        .foregroundColor(isSaved ? .green : .orange)
                                        .clipShape(Capsule())
                                }

                                HStack(spacing: 8) {
                                    SecureField(
                                        isSaved
                                            ? preferences.tr("Nhập giá trị mới để cập nhật...", "Enter new value to update...")
                                            : preferences.tr("Nhập giá trị secret...", "Enter secret value..."),
                                        text: Binding(
                                            get: { draftValues[key] ?? "" },
                                            set: { draftValues[key] = $0 }
                                        )
                                    )
                                    .font(.system(size: 12, design: .monospaced))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)

                                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                        let val = (draftValues[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !val.isEmpty else { return }
                                        KeychainVault.saveString(val, forKey: "3012.http.secret.\(key)")
                                        draftValues[key] = ""
                                        savedKeys.insert(key)
                                        statusBanner = preferences.tr("Đã cập nhật '\(key)' trong Keychain.", "Updated '\(key)' in Keychain.")
                                        onUpdated()
                                    } label: {
                                        Text(preferences.tr("Lưu", "Save"))
                                    }
                                    .disabled((draftValues[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                    if isSaved {
                                        Button(role: .destructive) {
                                            KeychainVault.delete(forKey: "3012.http.secret.\(key)")
                                            savedKeys.remove(key)
                                            statusBanner = preferences.tr("Đã xoá '\(key)' khỏi Keychain.", "Deleted '\(key)' from Keychain.")
                                            onUpdated()
                                        } label: {
                                            Image(systemName: "trash")
                                                .foregroundColor(.red)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                }
            }
            .navigationTitle(preferences.tr("Kho Secret (.http Keychain)", ".http Secret Vault"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Xong", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                refreshSavedFlags()
            }
        }
    }

    private func refreshSavedFlags() {
        var present: Set<String> = []
        for key in allKeys {
            if let val = KeychainVault.loadString(forKey: "3012.http.secret.\(key)"), !val.isEmpty {
                present.insert(key)
            }
        }
        savedKeys = present
    }
}

// MARK: - Live WebSocket Tester Controller (iOS 15+ URLSessionWebSocketTask)

private enum WebSocketLogDirection {
    case outgoing
    case incoming
    case system
    case error

    var badgeMeta: (label: String, color: Color) {
        switch self {
        case .outgoing: return ("OUT", .blue)
        case .incoming: return ("IN", .green)
        case .system: return ("SYS", .secondary)
        case .error: return ("ERR", .red)
        }
    }
}

private struct WebSocketLogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let direction: WebSocketLogDirection
    let payload: String

    var formattedTime: String {
        timestamp.formatted(date: .omitted, time: .standard)
    }
}

private final class WebSocketCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    func replace(webSocketTask: URLSessionWebSocketTask?, receiveTask: Task<Void, Never>?) {
        lock.lock()
        let prevWS = self.webSocketTask
        let prevReceive = self.receiveTask
        self.webSocketTask = webSocketTask
        self.receiveTask = receiveTask
        lock.unlock()

        prevReceive?.cancel()
        prevWS?.cancel(with: .normalClosure, reason: nil)
    }

    func setReceiveTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let prevReceive = self.receiveTask
        self.receiveTask = task
        lock.unlock()
        prevReceive?.cancel()
    }

    func cancelAll() {
        replace(webSocketTask: nil, receiveTask: nil)
    }

    deinit {
        cancelAll()
    }
}

@MainActor
private final class LiveWebSocketTesterController: ObservableObject {
    @Published var isConnected: Bool = false
    @Published var isConnecting: Bool = false
    @Published var statusDetail: String = ""
    @Published var messages: [WebSocketLogEntry] = []

    private var activeTask: URLSessionWebSocketTask?
    private var connectionGeneration: UInt64 = 0
    private var activeSecretValues: [String] = []
    private let cancellationBox = WebSocketCancellationBox()

    private func scrub(_ text: String, extraSecrets: [String] = []) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        for secret in activeSecretValues where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<REDACTED>")
        }
        for secret in extraSecrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<REDACTED>")
        }
        return output
    }

    func connect(
        rawURL: String,
        displayURL: String? = nil,
        headers: [HTTPHeaderPair] = [],
        secretValues: [String] = []
    ) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss" else {
            statusDetail = L10n.tr("URL WebSocket phải bắt đầu bằng ws:// hoặc wss://", "WebSocket URL must start with ws:// or wss://")
            appendEntry(direction: .error, payload: statusDetail)
            return
        }

        disconnect(silent: true)
        connectionGeneration &+= 1
        let gen = connectionGeneration
        activeSecretValues = secretValues

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        for pair in headers {
            request.setValue(pair.value, forHTTPHeaderField: pair.key)
        }

        let wsTask = URLSession.shared.webSocketTask(with: request)
        activeTask = wsTask
        isConnecting = true
        isConnected = false
        let safeShownURL = scrub(displayURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmed)
        statusDetail = safeShownURL
        cancellationBox.replace(webSocketTask: wsTask, receiveTask: nil)

        wsTask.resume()
        appendEntry(direction: .system, payload: "Connecting to \(safeShownURL)…")

        wsTask.sendPing { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, self.connectionGeneration == gen else { return }
                if let error {
                    let safeError = self.scrub(error.localizedDescription)
                    self.isConnecting = false
                    self.isConnected = false
                    self.activeTask = nil
                    self.activeSecretValues = []
                    self.cancellationBox.cancelAll()
                    self.statusDetail = safeError
                    self.appendEntry(direction: .error, payload: "Handshake failed: \(safeError)")
                } else {
                    self.isConnecting = false
                    self.isConnected = true
                    self.appendEntry(direction: .system, payload: "Connected (ping OK)")
                }
            }
        }

        let loop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await wsTask.receive()
                    guard let self, self.connectionGeneration == gen else { break }
                    if !self.isConnected {
                        self.isConnecting = false
                        self.isConnected = true
                    }
                    switch message {
                    case .string(let text):
                        self.appendEntry(direction: .incoming, payload: text)
                    case .data(let data):
                        let preview = String(data: data, encoding: .utf8) ?? "<Binary \(data.count) bytes>"
                        self.appendEntry(direction: .incoming, payload: preview)
                    @unknown default:
                        self.appendEntry(direction: .incoming, payload: "<Unknown WebSocket frame>")
                    }
                } catch {
                    guard let self, self.connectionGeneration == gen else { break }
                    let safeError = self.scrub(error.localizedDescription)
                    self.isConnecting = false
                    self.isConnected = false
                    self.activeTask = nil
                    self.activeSecretValues = []
                    self.cancellationBox.cancelAll()
                    self.appendEntry(direction: .system, payload: "Disconnected: \(safeError)")
                    break
                }
            }
        }
        cancellationBox.setReceiveTask(loop)
    }

    func send(text: String, displayText: String? = nil, secretValues: [String] = []) async {
        guard let wsTask = activeTask, isConnected else { return }
        let safeDisplay = scrub(displayText ?? text, extraSecrets: secretValues)
        appendEntry(direction: .outgoing, payload: safeDisplay)
        do {
            try await wsTask.send(.string(text))
        } catch {
            appendEntry(direction: .error, payload: "Send failed: \(scrub(error.localizedDescription, extraSecrets: secretValues))")
        }
    }

    func disconnect(silent: Bool) {
        let wasActive = isConnected || isConnecting || activeTask != nil
        connectionGeneration &+= 1
        activeTask = nil
        activeSecretValues = []
        cancellationBox.cancelAll()
        isConnected = false
        isConnecting = false
        if !silent && wasActive {
            appendEntry(direction: .system, payload: "Disconnected by user")
        }
    }

    func clearLog() {
        messages.removeAll()
    }

    private func appendEntry(direction: WebSocketLogDirection, payload: String) {
        messages.insert(
            WebSocketLogEntry(timestamp: Date(), direction: direction, payload: payload),
            at: 0
        )
        if messages.count > 200 {
            messages = Array(messages.prefix(200))
        }
    }
}
