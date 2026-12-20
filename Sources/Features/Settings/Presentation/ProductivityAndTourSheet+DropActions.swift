import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Actions: iPadOS Desktop Pro & Drop Zone (#35)

    func handleDroppedProviders(_ providers: [NSItemProvider]) {
        guard !isImportingDrop else { return }
        let targetSub = dropTargetSubfolder.trimmingCharacters(in: .whitespacesAndNewlines)
        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)

        dropImportTask?.cancel()
        dropImportRunID &+= 1
        let runID = dropImportRunID
        isImportingDrop = true
        errorNotice = nil
        actionNotice = nil

        dropImportTask = Task { @MainActor in
            defer {
                if dropImportRunID == runID {
                    isImportingDrop = false
                    dropImportTask = nil
                }
            }
            let result = await WorkspaceFileDropImporter.importDroppedProviders(
                providers,
                into: workspace,
                projectAgent: projectAgent,
                targetSubfolder: targetSub.isEmpty ? nil : targetSub,
                canImport: { !dropInteractions.isLocked() && dropImportRunID == runID }
            )
            guard !Task.isCancelled,
                  dropImportRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }
            lastImportedPaths = result.importedPaths
            lastSkippedReasons = result.skippedReasons
            if !result.importedPaths.isEmpty {
                actionNotice = L10n.tr(
                    "Đã nhập an toàn \(result.importedPaths.count) tệp qua Checkpoint.",
                    "Safely imported {0} file(s) via atomic Checkpoint.", values: ["\(result.importedPaths.count)"])
            } else if let firstReason = result.skippedReasons.first {
                errorNotice = firstReason
            }
        }
    }

    func filteredKeyboardShortcuts() -> [KeyboardShortcutReference] {
        let trimmedQuery = shortcutSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return WorkspaceDropImportPolicy.iPadKeyboardShortcuts.filter { item in
            let matchesCategory = selectedShortcutCategory == "All" || item.category == selectedShortcutCategory
            guard matchesCategory else { return false }
            if trimmedQuery.isEmpty { return true }
            return item.title.lowercased().contains(trimmedQuery)
                || item.description.lowercased().contains(trimmedQuery)
                || item.keys.lowercased().contains(trimmedQuery)
                || item.category.lowercased().contains(trimmedQuery)
        }
    }

    func currentMultipleScenesEnabled() -> Bool {
        guard let manifest = Bundle.main.infoDictionary?["UIApplicationSceneManifest"] as? [String: Any],
              let supports = manifest["UIApplicationSupportsMultipleScenes"] as? Bool else {
            return false
        }
        return supports
    }

    // MARK: - Shared Safe File Jump & Cleanup Helpers

    @discardableResult
    func safeOpenWorkspaceFile(
        relativePath: String,
        line: Int,
        afterOpen: (() -> Void)? = nil
    ) -> Bool {
        let safeLine = min(CodeWalkthroughCore.maxLineNumber, max(1, line))
        let trimmedRel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CodeWalkthroughCore.isAllowedSlideRelativePath(trimmedRel) else {
            errorNotice = L10n.tr("Từ chối mở đường dẫn nhạy cảm hoặc không hợp lệ.", "Refusing to open invalid or sensitive path.")
            return false
        }
        let cleanRel = trimmedRel.hasPrefix("./") ? String(trimmedRel.dropFirst(2)) : trimmedRel
        let ext = (cleanRel as NSString).pathExtension.lowercased()
        if ProductivityFileSafetyHelper.binaryFileExtensions.contains(ext) {
            errorNotice = L10n.tr(
                "Không thể mở tệp nhị phân hoặc tệp nén (.\(ext)) trong trình soạn thảo.",
                "Cannot open binary or archive file (.{0}) in the text editor.", values: ["\(ext)"])
            return false
        }
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(cleanRel, under: rootURL) else {
            errorNotice = L10n.tr("Không mở liên kết tượng trưng (symlink).", "Refusing to open symbolic link target.")
            return false
        }
        let targetURL = rootURL.appendingPathComponent(cleanRel)
        guard ProductivityFileSafetyHelper.isRegularNonSymlinkFile(atPath: targetURL.path) else {
            return false
        }
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return false
        }

        if let onJumpToLocation {
            onJumpToLocation(cleanRel, safeLine)
            dismiss()
            afterOpen?()
            return true
        }
        workspace.openFile(at: targetURL)
        if let tab = workspace.activeTab,
           WorkspaceManager.canonicalPath(tab.fileURL).lowercased() == targetCanon.lowercased() {
            let offset = ProductivityFileSafetyHelper.utf16Offset(forOneBasedLine: safeLine, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        dismiss()
        afterOpen?()
        return true
    }

    func cancelAllBackgroundTasks() {
        deckTask?.cancel()
        deckTask = nil
        deckRunID &+= 1
        isLoadingDeck = false

        saveDeckTask?.cancel()
        saveDeckTask = nil
        saveDeckRunID &+= 1
        isSavingDeck = false

        sandboxCreateTask?.cancel()
        sandboxCreateTask = nil
        sandboxCreateRunID &+= 1
        isCreatingSandbox = false

        dropImportTask?.cancel()
        dropImportTask = nil
        dropImportRunID &+= 1
        isImportingDrop = false

        sandboxCheckTask?.cancel()
        sandboxCheckTask = nil
        sandboxCheckRunID &+= 1

        pomodoroTimerTask?.cancel()
        pomodoroTimerTask = nil
        pomodoroTimerRunID &+= 1
        pomodoroState.isRunning = false
    }

    @ViewBuilder
    func bannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isError ? .red : .primary)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
