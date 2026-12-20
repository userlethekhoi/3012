import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Actions: 30s Onboarding Tour (#38)

    func refreshSandboxAvailability() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        sandboxCheckTask?.cancel()
        sandboxCheckRunID &+= 1
        let runID = sandboxCheckRunID

        sandboxCheckTask = Task { @MainActor in
            let detached = Task.detached(priority: .utility) { () -> Bool in
                let rootPrefix = capturedRootCanon == "/" ? "/" : capturedRootCanon + "/"
                for file in OnboardingTourCore.starterFiles {
                    guard AgentFilePatchEngine.isSafeRelativePath(file.relativePath),
                          !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot) else {
                        return false
                    }
                    let url = capturedRoot.appendingPathComponent(file.relativePath)
                    guard ProductivityFileSafetyHelper.isRegularNonSymlinkFile(atPath: url.path),
                          WorkspaceManager.canonicalPath(url).hasPrefix(rootPrefix) else {
                        return false
                    }
                }
                return true
            }
            let ready = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  sandboxCheckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }
            sandboxCheckTask = nil
            isSandboxReady = ready
        }
    }

    func createDemoTourSandboxAtomically() {
        guard !isCreatingSandbox, !workspace.isApplyingAgentCheckpoint else { return }

        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let folderName = OnboardingTourCore.demoFolderName

        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(folderName, under: capturedRoot) else {
            errorNotice = L10n.tr("Thư mục \(folderName) chứa symlink không an toàn.", "{0} contains an unsafe symlink.", values: ["\(folderName)"])
            return
        }
        let folderURL = capturedRoot.appendingPathComponent(folderName)
        if FileManager.default.fileExists(atPath: folderURL.path)
            && !ProductivityFileSafetyHelper.isNonSymlinkDirectory(atPath: folderURL.path) {
            errorNotice = L10n.tr("\(folderName) đã tồn tại dưới dạng tệp tin.", "{0} already exists as a non-directory file.", values: ["\(folderName)"])
            return
        }

        let blockedTabCanons = Set(
            workspace.openTabs
                .filter { $0.isReadOnlyLargeFile || $0.requiresDiskReview }
                .map { WorkspaceManager.canonicalPath($0.fileURL).lowercased() }
        )
        for file in OnboardingTourCore.starterFiles {
            guard AgentFilePatchEngine.isSafeRelativePath(file.relativePath),
                  !AgentContextSecretGuard.isSensitivePath(file.relativePath),
                  !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot) else {
                errorNotice = L10n.tr("Đường dẫn sandbox không an toàn: \(file.relativePath)", "Unsafe sandbox path: {0}", values: ["\(file.relativePath)"])
                return
            }
            let targetURL = capturedRoot.appendingPathComponent(file.relativePath)
            if blockedTabCanons.contains(WorkspaceManager.canonicalPath(targetURL).lowercased()) {
                errorNotice = L10n.tr(
                    "Tệp \(file.relativePath) đang ở chế độ chỉ đọc hoặc chờ duyệt đĩa.",
                    "{0} is open in read-only or pending disk review mode.", values: ["\(file.relativePath)"])
                return
            }
        }

        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            errorNotice = L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi tạo sandbox.",
                "Resolve pending disk review in open tabs before creating the sandbox."
            )
            return
        }

        sandboxCreateTask?.cancel()
        sandboxCreateRunID &+= 1
        let runID = sandboxCreateRunID
        isCreatingSandbox = true
        errorNotice = nil
        actionNotice = nil

        sandboxCreateTask = Task { @MainActor in
            defer {
                if sandboxCreateRunID == runID {
                    isCreatingSandbox = false
                    sandboxCreateTask = nil
                }
            }
            guard await workspace.saveAllTabsAsync(), workspace.rootURL == capturedRoot else {
                errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi tạo sandbox.", "Could not save open tabs before creating sandbox.")
                return
            }

            let detached = Task.detached(priority: .userInitiated) { () -> Result<[ProjectFileChange], Error> in
                do {
                    guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(folderName, under: capturedRoot) else {
                        throw ProjectAgentFailure.invalidPath(folderName)
                    }
                    var changes: [ProjectFileChange] = []
                    for file in OnboardingTourCore.starterFiles {
                        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot) else {
                            throw ProjectAgentFailure.invalidPath(file.relativePath)
                        }
                        let safeURL = try ProjectFileAccess.target(file.relativePath, root: capturedRoot)
                        let existing = try ProductivityFileSafetyHelper.readExistingUTF8TextAtomically(
                            at: safeURL,
                            relativePath: file.relativePath
                        )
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
            let prepareResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  sandboxCreateRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
                  !workspace.isApplyingAgentCheckpoint else {
                if !Task.isCancelled && sandboxCreateRunID == runID {
                    errorNotice = L10n.tr("Workspace đã thay đổi trong lúc tạo sandbox.", "Workspace changed while preparing sandbox.")
                }
                return
            }

            switch prepareResult {
            case .failure(let err):
                errorNotice = err.localizedDescription
            case .success(let changes):
                if changes.isEmpty {
                    isSandboxReady = true
                    completedTourStepIDs.insert("tour-step-1")
                    actionNotice = L10n.tr(
                        "Sandbox \(folderName) đã có đầy đủ 4 tệp mẫu.",
                        "{0} sandbox is already up to date with all 4 starter files.", values: ["\(folderName)"])
                    return
                }
                do {
                    try await projectAgent.applyVPSChanges(
                        changes,
                        label: "30s Tour • \(folderName)",
                        workspace: workspace
                    )
                    guard !Task.isCancelled,
                          sandboxCreateRunID == runID,
                          WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                        return
                    }
                    isSandboxReady = true
                    completedTourStepIDs.insert("tour-step-1")
                    actionNotice = L10n.tr(
                        "Đã tạo thành công \(changes.count) tệp trong \(folderName)/ qua Checkpoint!",
                        "Created {0} sandbox file(s) in {1}/ via atomic Checkpoint!", values: ["\(changes.count)", "\(folderName)"])
                } catch {
                    if !Task.isCancelled && sandboxCreateRunID == runID {
                        errorNotice = error.localizedDescription
                    }
                }
            }
        }
    }

    func performTourStepAction(_ step: OnboardingTourStep) {
        switch step.stepIndex {
        case 1:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Hãy bấm \"Tạo Sandbox \(OnboardingTourCore.demoFolderName)\" trước khi mở tệp.",
                    "Tap \"Create {0} Sandbox\" first to generate the starter files.", values: ["\(OnboardingTourCore.demoFolderName)"])
            }
        case 2:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1, afterOpen: {
                onRunActiveFile?()
            }) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Chưa tìm thấy \(step.targetRelativePath). Hãy tạo Sandbox trước.",
                    "{0} not found yet. Create the sandbox first.", values: ["\(step.targetRelativePath)"])
            }
        case 3:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1, afterOpen: {
                onOpenAIAssistant?()
            }) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Chưa tìm thấy \(step.targetRelativePath). Hãy tạo Sandbox trước.",
                    "{0} not found yet. Create the sandbox first.", values: ["\(step.targetRelativePath)"])
            }
        case 4:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Chưa tìm thấy \(step.targetRelativePath). Hãy tạo Sandbox trước.",
                    "{0} not found yet. Create the sandbox first.", values: ["\(step.targetRelativePath)"])
            }
        case 5:
            isTourCompleted = true
            completedTourStepIDs = Set(OnboardingTourCore.steps.map(\.id))
            UserDefaults.standard.set(true, forKey: ProductivityAndTourSheet.tourCompletedDefaultsKey)
            actionNotice = L10n.tr(
                "Chúc mừng! Bạn đã hoàn thành Tour 30 giây của 3012 Mobile IDE.",
                "Awesome! You completed the 30-second 3012 Mobile IDE tour."
            )
        default:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1) {
                completedTourStepIDs.insert(step.id)
            }
        }
    }

    func toggleStepCompleted(_ id: String) {
        if completedTourStepIDs.contains(id) {
            completedTourStepIDs.remove(id)
        } else {
            completedTourStepIDs.insert(id)
        }
    }

    func toggleTourCompleted() {
        isTourCompleted.toggle()
        UserDefaults.standard.set(isTourCompleted, forKey: ProductivityAndTourSheet.tourCompletedDefaultsKey)
        if isTourCompleted {
            completedTourStepIDs = Set(OnboardingTourCore.steps.map(\.id))
            actionNotice = L10n.tr("Đã đánh dấu hoàn thành Tour khởi động.", "Marked 30s onboarding tour as complete.")
        } else {
            completedTourStepIDs.removeAll()
            actionNotice = L10n.tr("Đã đặt lại tiến độ Tour.", "Reset onboarding tour progress.")
        }
    }
}
