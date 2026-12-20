import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

extension DeveloperPowerToolsSheet {
    // MARK: - 2b. .http / .rest Collection Runner & Code Exporter

    var httpCollectionView: some View {
        let parsedDoc = parsedCollectionDoc
        let secretKeys = collectionReferencedSecretKeys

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
                    "Parsed Requests ({0})", values: ["\(parsedDoc.requests.count)"])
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
                            Text(L10n.tr("Sao chép", "Copy"))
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
                    startCollectionRequest(req, document: document)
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
                        Label(L10n.tr("Sao chép cURL (đã ẩn dữ liệu nhạy cảm)", "Copy cURL (Redacted)"), systemImage: "terminal")
                    }
                    Button {
                        copyExportedCollectionRequest(req, document: document, format: .fetchJS)
                    } label: {
                        Label(L10n.tr("Sao chép JS fetch (đã ẩn dữ liệu nhạy cảm)", "Copy JS fetch (Redacted)"), systemImage: "curlybraces")
                    }
                    Button {
                        copyExportedCollectionRequest(req, document: document, format: .swiftURLSession)
                    } label: {
                        Label(L10n.tr("Sao chép Swift URLSession (đã ẩn dữ liệu nhạy cảm)", "Copy Swift URLSession (Redacted)"), systemImage: "swift")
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

    func isSymbolicLinkPath(_ path: String) -> Bool {
        DeveloperPowerToolsFileHelper.isSymbolicLinkPath(path)
    }

    func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        DeveloperPowerToolsFileHelper.hasSymlinkInRelativeChain(relativePath, under: root)
    }

    func isCanonicalPathInsideRoot(_ url: URL, rootCanon: String) -> Bool {
        DeveloperPowerToolsFileHelper.isCanonicalPathInsideRoot(url, rootCanon: rootCanon)
    }

    func isCanonicalPathInsideOrEqualRoot(_ url: URL, rootCanon: String) -> Bool {
        DeveloperPowerToolsFileHelper.isCanonicalPathInsideOrEqualRoot(url, rootCanon: rootCanon)
    }

    private func scrubCollectionSecrets(_ text: String, secretValues: [String]) -> String {
        guard !text.isEmpty, !secretValues.isEmpty else { return text }
        var result = text
        for secret in secretValues where !secret.isEmpty {
            result = result.replacingOccurrences(of: secret, with: "<REDACTED>")
        }
        return result
    }

    func resolveExplicitSecretTemplates(in text: String) -> (resolved: String, redacted: String, secretValues: [String], missingKeys: [String]) {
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

    func refreshWorkspaceHTTPFiles(loadFirstIfUnselected: Bool) {
        httpScanTask?.cancel()
        httpScanRunID &+= 1
        let runID = httpScanRunID
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)

        httpScanTask = Task { @MainActor in
            let detached = Task.detached(priority: .utility) { () -> [String] in
                DeveloperPowerToolsFileHelper.scanWorkspaceHTTPFiles(
                    root: capturedRoot,
                    rootCanon: capturedRootCanon
                )
            }
            let found = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard !Task.isCancelled,
                  httpScanRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }
            httpScanTask = nil
            workspaceHTTPFiles = found
            if !selectedHTTPFilePath.isEmpty && !found.contains(selectedHTTPFilePath) {
                selectedHTTPFilePath = ""
            }
            if loadFirstIfUnselected, selectedHTTPFilePath.isEmpty, let first = found.first {
                selectedHTTPFilePath = first
                loadSelectedHTTPFile(relativePath: first)
            }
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
        guard isCanonicalPathInsideRoot(fileURL, rootCanon: rootCanon),
              let resolvedRel = workspace.relativePathIfInsideRoot(fileURL),
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            collectionErrorBanner = preferences.tr(
                "Không thể mở file (không phải tệp thường nằm trong workspace).",
                "Could not open file (not a regular file inside the workspace)."
            )
            return
        }
        switch DeveloperPowerToolsFileHelper.readRegularUTF8FileAtomically(
            at: fileURL,
            maxBytes: DeveloperPowerToolsFileHelper.maxHTTPCollectionFileBytes
        ) {
        case .success(let content):
            httpCollectionSource = content
            collectionNotice = preferences.tr("Đã mở \(relativePath)", "Loaded {0}", values: ["\(relativePath)"])
            collectionErrorBanner = nil
        case .tooLarge:
            collectionErrorBanner = preferences.tr(
                "File .http vượt quá giới hạn 512 KB.",
                ".http file exceeds the 512 KB size limit."
            )
        case .symlinkOrUnsafe, .notRegularFile:
            collectionErrorBanner = preferences.tr(
                "Không thể mở file (không phải tệp thường nằm trong workspace).",
                "Could not open file (not a regular file inside the workspace)."
            )
        case .missing, .unreadable:
            collectionErrorBanner = preferences.tr(
                "Không thể đọc nội dung UTF-8 của \(relativePath).",
                "Could not read UTF-8 content from {0}.", values: ["\(relativePath)"])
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

        let sourceSnapshot = httpCollectionSource
        workspace.afterBaseline {
            guard workspace.rootURL == rootURL else { return }
            if workspace.applyAgentFileEdit(relativePath: targetRelPath, newContent: sourceSnapshot) {
                selectedHTTPFilePath = targetRelPath
                refreshWorkspaceHTTPFiles(loadFirstIfUnselected: false)
                collectionNotice = preferences.tr("Đã lưu \(targetRelPath) (không lưu secret thô).", "Saved {0} (secrets stay in Keychain).", values: ["\(targetRelPath)"])
                collectionErrorBanner = nil
            } else {
                collectionErrorBanner = preferences.tr("Không thể lưu file \(targetRelPath).", "Could not save {0}.", values: ["\(targetRelPath)"])
            }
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
        collectionNotice = preferences.tr("Đã copy \(label) (đã ẩn secret).", "Copied {0} snippet (secrets redacted).", values: ["\(label)"])
        collectionErrorBanner = nil
    }

    private func startCollectionRequest(_ req: HTTPCollectionRequest, document: HTTPCollectionDocument) {
        collectionRequestTask?.cancel()
        collectionRequestRunID &+= 1
        let runID = collectionRequestRunID
        collectionRequestTask = Task { @MainActor in
            await runCollectionRequest(req, document: document, runID: runID)
        }
    }

    private func runCollectionRequest(
        _ req: HTTPCollectionRequest,
        document: HTTPCollectionDocument,
        runID: UInt64
    ) async {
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
        var secretHeaderNames: Set<String> = []
        for header in req.headers {
            let hadSecretCount = resolvedSecretValues.count
            let valInterp = HTTPCollectionCore.interpolate(header.value, fileVariables: document.variables, secretResolver: trackingSecretResolver)
            allMissing.append(contentsOf: valInterp.missingKeys)
            resolvedHeaders.append(HTTPHeaderPair(key: header.key, value: valInterp.resolved))
            let hasExplicitSecret = !HTTPCollectionCore.referencedSecretKeys(in: header.value).isEmpty
                || resolvedSecretValues.count > hadSecretCount
                || resolvedSecretValues.contains(where: { !$0.isEmpty && valInterp.resolved.contains($0) })
            if hasExplicitSecret || !PowerToolsNetworkSecurity.isSafeCrossOriginHeaderName(header.key) {
                secretHeaderNames.insert(header.key)
            }
        }

        let bodyInterp = HTTPCollectionCore.interpolate(req.body, fileVariables: document.variables, secretResolver: trackingSecretResolver)
        allMissing.append(contentsOf: bodyInterp.missingKeys)

        var dedupMissing: [String] = []
        var seenMissing: Set<String> = []
        for key in allMissing where seenMissing.insert(key).inserted {
            dedupMissing.append(key)
        }
        if !dedupMissing.isEmpty {
            if collectionRequestRunID == runID {
                collectionRequestTask = nil
            }
            collectionErrorBanner = preferences.tr(
                "Thiếu biến/secret: \(dedupMissing.joined(separator: ", ")). Hãy thêm trong Kho Secret (Keychain).",
                "Missing variables/secrets: {0}. Add them in Keychain Secrets.", values: ["\(dedupMissing.joined(separator: ", "))"])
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
            if collectionRequestRunID == runID {
                collectionRequestTask = nil
            }
            wsEndpointURL = safeTemplateWSURL.isEmpty ? req.rawURL : safeTemplateWSURL
            if !req.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                wsMessageDraft = safeTemplateWSBody
            }
            apiSubMode = .webSocket
            wsController.connect(
                rawURL: cleanURL,
                displayURL: safeRedactedURL.isEmpty ? req.rawURL : safeRedactedURL,
                headers: resolvedHeaders,
                secretValues: resolvedSecretValues,
                secretHeaderNames: secretHeaderNames
            )
            return
        }

        guard let url = URL(string: cleanURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            if collectionRequestRunID == runID {
                collectionRequestTask = nil
            }
            let safeURLDisplay = safeRedactedURL.isEmpty ? req.rawURL : safeRedactedURL
            collectionResponseTitle = req.name
            collectionResponseStatus = "INVALID URL"
            collectionResponseBody = preferences.tr("URL không hợp lệ: \(safeURLDisplay)", "Invalid HTTP/HTTPS URL: {0}", values: ["\(safeURLDisplay)"])
            return
        }

        runningCollectionRequestID = req.id
        collectionResponseTitle = req.name
        let start = Date()
        defer {
            if collectionRequestRunID == runID {
                runningCollectionRequestID = nil
                collectionRequestTask = nil
            }
        }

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
            let (status, data) = try await PowerToolsBoundedHTTPClient.perform(
                urlReq,
                secretHeaderNames: secretHeaderNames
            )
            guard !Task.isCancelled, collectionRequestRunID == runID else { return }
            collectionResponseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            collectionResponseStatus = "HTTP \(status)"
            collectionResponseBody = scrubCollectionSecrets(
                PowerToolsBoundedHTTPClient.formatResponseBodyPreview(from: data),
                secretValues: resolvedSecretValues
            )
        } catch {
            guard !Task.isCancelled, collectionRequestRunID == runID else { return }
            collectionResponseLatencyMs = Int(Date().timeIntervalSince(start) * 1000)
            collectionResponseStatus = "ERROR"
            collectionResponseBody = PowerToolsBoundedHTTPClient.truncateUTF8Preview(
                scrubCollectionSecrets(error.localizedDescription, secretValues: resolvedSecretValues)
            )
        }
    }
}
