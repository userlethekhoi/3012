import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Actions: Tab 2 Community Marketplace (#41)

    func defaultFolderName(for item: MarketplaceCatalogItem) -> String {
        switch item.id {
        case "template-fastapi-service": return "FastAPIStarter"
        case "template-vite-vanilla-web": return "WebStarter"
        case "template-cpp20-cp": return "Cpp20Starter"
        case "template-node-rest-api": return "NodeAPIStarter"
        default:
            let cleaned = item.id
                .replacingOccurrences(of: "template-", with: "")
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
            let trimmed = String(cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-.")).prefix(40))
            return CommunityMarketplaceCore.isValidTemplateFolderName(trimmed) ? trimmed : "TemplateStarter"
        }
    }

    func templateFolderBinding(for item: MarketplaceCatalogItem) -> Binding<String> {
        let fallback = defaultFolderName(for: item)
        return Binding(
            get: { templateFolderDrafts[item.id] ?? fallback },
            set: { templateFolderDrafts[item.id] = $0 }
        )
    }

    func fetchRemoteMarketplaceCatalog() {
        let cleanURL = remoteCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ecosystemIsSafePublicHTTPSURL(cleanURL) else {
            errorNotice = L10n.tr("URL catalog phải là HTTPS công khai hợp lệ.", "Remote catalog URL must be a valid public HTTPS URL.")
            return
        }
        UserDefaults.standard.set(cleanURL, forKey: Self.marketplaceRemoteURLDefaultsKey)

        marketplaceFetchTask?.cancel()
        marketplaceFetchRunID &+= 1
        let runID = marketplaceFetchRunID
        isFetchingCatalog = true
        errorNotice = nil
        actionNotice = nil

        marketplaceFetchTask = Task { @MainActor in
            defer {
                if marketplaceFetchRunID == runID {
                    isFetchingCatalog = false
                    marketplaceFetchTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: cleanURL,
                    method: "GET",
                    headers: ["Accept": "application/json"],
                    maxResponseBytes: CommunityMarketplaceCore.maxCatalogJSONBytes
                )
                guard !Task.isCancelled, marketplaceFetchRunID == runID else { return }
                if let parsed = CommunityMarketplaceCore.parseRemoteCatalogJSON(data) {
                    remoteCatalogItems = parsed
                    actionNotice = L10n.tr("Đã xác thực & nạp \(parsed.count) mục từ catalog HTTPS.", "Validated & loaded {0} item(s) from HTTPS index.", values: ["\(parsed.count)"])
                } else {
                    errorNotice = L10n.tr("JSON catalog không đúng định dạng hoặc vượt quá 1 MB.", "Invalid catalog JSON schema or exceeds 1 MB cap.")
                }
            } catch {
                if !Task.isCancelled && marketplaceFetchRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    func installMarketplaceItem(_ item: MarketplaceCatalogItem) {
        errorNotice = nil
        actionNotice = nil

        switch item.kind {
        case .theme:
            guard let hex = item.accentHex, CommunityMarketplaceCore.isValidHexColor(hex) else {
                errorNotice = L10n.tr("Mã màu Theme không hợp lệ.", "Invalid theme accent hex color.")
                return
            }
            applyCustomAccentHex(hex)
            actionNotice = L10n.tr(
                "Đã áp dụng màu nhấn '\(item.name)' (\(hex)) vào 3012 IDE!",
                "Applied '{0}' accent ({1}) to 3012 IDE!", values: ["\(item.name)", "\(hex)"])

        case .skill:
            guard let skillRelPath = CommunityMarketplaceCore.safeSkillRelativePath(for: item),
                  let skillMarkdown = item.skillMarkdown,
                  !skillMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  skillMarkdown.utf8.count <= CommunityMarketplaceCore.maxSkillMarkdownBytes,
                  !skillMarkdown.contains("\0") else {
                errorNotice = L10n.tr("Gói AI Skill không hợp lệ hoặc vượt quá 64 KB.", "Invalid AI skill payload or exceeds 64 KB limit.")
                return
            }
            let slug = ((skillRelPath as NSString).lastPathComponent as NSString).deletingPathExtension
            installWorkspaceFilesAtomically(
                itemName: item.name,
                files: [PendingMarketplaceFile(relativePath: skillRelPath, content: skillMarkdown)],
                checkpointLabel: "Marketplace Skill • \(item.name)",
                folderToVerify: ".3012/skills",
                successAction: .skill(
                    slashCommand: "/\(slug)",
                    title: item.name,
                    instruction: skillMarkdown,
                    relativePath: skillRelPath
                ),
                allowOverwrite: false
            )

        case .template:
            let folderName = (templateFolderDrafts[item.id] ?? defaultFolderName(for: item))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let targetFiles = CommunityMarketplaceCore.safeTemplateInstallFiles(for: item, folderName: folderName) else {
                errorNotice = L10n.tr(
                    "Tên thư mục hoặc đường dẫn tệp mẫu không hợp lệ (chỉ dùng A-Z, 0-9, ., _, -).",
                    "Invalid folder name or unsafe template paths (use A-Z, 0-9, ., _, -)."
                )
                return
            }
            installWorkspaceFilesAtomically(
                itemName: item.name,
                files: targetFiles.map { PendingMarketplaceFile(relativePath: $0.relativePath, content: $0.content) },
                checkpointLabel: "Marketplace Template • \(folderName)",
                folderToVerify: folderName,
                successAction: .template(fileCount: targetFiles.count, folderName: folderName),
                allowOverwrite: false
            )
        }
    }

    func confirmPendingMarketplaceOverwrite(_ pending: PendingMarketplaceOverwrite) {
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == pending.expectedRootCanon else {
            errorNotice = L10n.tr(
                "Đã hủy ghi đè vì workspace đã thay đổi trong lúc chờ xác nhận.",
                "Cancelled overwrite because the active workspace changed before confirmation."
            )
            return
        }
        installWorkspaceFilesAtomically(
            itemName: pending.itemName,
            files: pending.files,
            checkpointLabel: pending.checkpointLabel,
            folderToVerify: pending.folderToVerify,
            successAction: pending.successAction,
            allowOverwrite: true
        )
    }

    private func handleMarketplaceInstallSuccess(_ action: PendingMarketplaceSuccessAction) {
        switch action {
        case .skill(let slashCommand, let title, let instruction, let relativePath):
            aiService.addCustomSkill(
                slashCommand: slashCommand,
                title: title,
                instruction: instruction
            )
            actionNotice = L10n.tr(
                "Đã cài skill \(slashCommand) và lưu tại \(relativePath) qua Checkpoint!",
                "Installed {0} skill and wrote {1} via atomic Checkpoint!", values: ["\(slashCommand)", "\(relativePath)"])
        case .template(let fileCount, let folderName):
            actionNotice = L10n.tr(
                "Đã tạo \(fileCount) tệp trong \(folderName)/ qua Checkpoint!",
                "Created {0} starter file(s) in {1}/ via atomic Checkpoint!", values: ["\(fileCount)", "\(folderName)"])
        }
    }

    private func installWorkspaceFilesAtomically(
        itemName: String,
        files: [PendingMarketplaceFile],
        checkpointLabel: String,
        folderToVerify: String,
        successAction: PendingMarketplaceSuccessAction,
        allowOverwrite: Bool
    ) {
        guard !isInstallingItem, !workspace.isApplyingAgentCheckpoint else {
            errorNotice = L10n.tr("Một thao tác checkpoint khác đang chạy.", "Another checkpoint operation is already in progress.")
            return
        }

        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)

        guard !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(folderToVerify, under: capturedRoot) else {
            errorNotice = L10n.tr("Thư mục đích chứa symlink không an toàn.", "Target folder path contains an unsafe symlink.")
            return
        }
        let folderParts = folderToVerify.split(separator: "/", omittingEmptySubsequences: true)
        var walkURL = capturedRoot
        for part in folderParts {
            walkURL = walkURL.appendingPathComponent(String(part))
            if FileManager.default.fileExists(atPath: walkURL.path)
                && !EcosystemWorkspaceHelper.isNonSymlinkDirectory(atPath: walkURL.path) {
                errorNotice = L10n.tr("\(folderToVerify) có thành phần không phải thư mục.", "{0} has an existing non-directory path component.", values: ["\(folderToVerify)"])
                return
            }
        }

        // APFS case-insensitive protection for open tabs in read-only large or pending disk review state
        let blockedTabCanons = Set(
            workspace.openTabs
                .filter { $0.isReadOnlyLargeFile || $0.requiresDiskReview }
                .map { WorkspaceManager.canonicalPath($0.fileURL).lowercased() }
        )

        var collidingPaths: [String] = []
        for file in files {
            guard AgentFilePatchEngine.isSafeRelativePath(file.relativePath),
                  !AgentContextSecretGuard.isSensitivePath(file.relativePath),
                  !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot),
                  EcosystemWorkspaceHelper.validateParentDirectoriesExistAsNonSymlinkDirs(
                    forRelativePath: file.relativePath,
                    under: capturedRoot
                  ) else {
                errorNotice = L10n.tr("Đường dẫn tệp không an toàn: \(file.relativePath)", "Unsafe target file path: {0}", values: ["\(file.relativePath)"])
                return
            }
            let targetURL = capturedRoot.appendingPathComponent(file.relativePath)
            if blockedTabCanons.contains(WorkspaceManager.canonicalPath(targetURL).lowercased()) {
                errorNotice = L10n.tr(
                    "Tệp \(file.relativePath) đang ở chế độ chỉ đọc hoặc chờ duyệt đĩa.",
                    "{0} is open in read-only or pending disk review mode.", values: ["\(file.relativePath)"])
                return
            }
            if !allowOverwrite {
                var existingStat = Darwin.stat()
                if Darwin.lstat(targetURL.path, &existingStat) == 0 {
                    collidingPaths.append(file.relativePath)
                }
            }
        }

        if !allowOverwrite && !collidingPaths.isEmpty {
            activeAlert = .overwriteMarketplaceFiles(PendingMarketplaceOverwrite(
                itemName: itemName,
                files: files,
                checkpointLabel: checkpointLabel,
                folderToVerify: folderToVerify,
                expectedRootCanon: capturedRootCanon,
                collidingPaths: collidingPaths,
                successAction: successAction
            ))
            return
        }

        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            errorNotice = L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi cài đặt.",
                "Resolve pending disk review in open tabs before installing."
            )
            return
        }

        marketplaceInstallTask?.cancel()
        marketplaceInstallRunID &+= 1
        let runID = marketplaceInstallRunID
        isInstallingItem = true

        marketplaceInstallTask = Task { @MainActor in
            defer {
                if marketplaceInstallRunID == runID {
                    isInstallingItem = false
                    marketplaceInstallTask = nil
                }
            }
            guard await workspace.saveAllTabsAsync(), workspace.rootURL == capturedRoot else {
                errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi cài đặt.", "Could not save open tabs before installing.")
                return
            }

            let detached = Task.detached(priority: .userInitiated) { () -> Result<[ProjectFileChange], Error> in
                do {
                    guard !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(folderToVerify, under: capturedRoot) else {
                        throw ProjectAgentFailure.invalidPath(folderToVerify)
                    }
                    var changes: [ProjectFileChange] = []
                    for file in files {
                        if Task.isCancelled { throw CancellationError() }
                        guard !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot),
                              EcosystemWorkspaceHelper.validateParentDirectoriesExistAsNonSymlinkDirs(
                                forRelativePath: file.relativePath,
                                under: capturedRoot
                              ) else {
                            throw ProjectAgentFailure.invalidPath(file.relativePath)
                        }
                        let safeURL = try ProjectFileAccess.target(file.relativePath, root: capturedRoot)
                        let existing = try EcosystemWorkspaceHelper.readExistingUTF8TextAtomically(at: safeURL)
                        if existing != file.content {
                            changes.append(ProjectFileChange(
                                path: file.relativePath,
                                before: existing,
                                after: file.content
                            ))
                        }
                    }
                    return .success(changes)
                } catch {
                    return .failure(error)
                }
            }

            let prepResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  marketplaceInstallRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
                  !workspace.isApplyingAgentCheckpoint else {
                if !Task.isCancelled && marketplaceInstallRunID == runID {
                    errorNotice = L10n.tr("Workspace đã thay đổi trước khi ghi Checkpoint.", "Workspace changed before atomic Checkpoint commit.")
                }
                return
            }

            switch prepResult {
            case .failure(let err):
                if !(err is CancellationError) {
                    errorNotice = err.localizedDescription
                }
            case .success(let changes):
                if !allowOverwrite {
                    let lateCollisions = changes.compactMap { $0.before != nil ? $0.path : nil }
                    if !lateCollisions.isEmpty {
                        activeAlert = .overwriteMarketplaceFiles(PendingMarketplaceOverwrite(
                            itemName: itemName,
                            files: files,
                            checkpointLabel: checkpointLabel,
                            folderToVerify: folderToVerify,
                            expectedRootCanon: capturedRootCanon,
                            collidingPaths: lateCollisions,
                            successAction: successAction
                        ))
                        return
                    }
                }
                if changes.isEmpty {
                    handleMarketplaceInstallSuccess(successAction)
                    return
                }
                do {
                    try await projectAgent.applyVPSChanges(
                        changes,
                        label: checkpointLabel,
                        workspace: workspace
                    )
                    guard !Task.isCancelled,
                          marketplaceInstallRunID == runID,
                          WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                        return
                    }
                    handleMarketplaceInstallSuccess(successAction)
                } catch {
                    if !Task.isCancelled && marketplaceInstallRunID == runID {
                        errorNotice = error.localizedDescription
                    }
                }
            }
        }
    }
}
