import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Actions: Walkthrough (#36)

    func loadWalkthroughDeckFromWorkspace(silentIfMissing: Bool) {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let displayName = workspace.workspaceDisplayName
        deckTask?.cancel()
        deckRunID &+= 1
        let runID = deckRunID
        isLoadingDeck = true
        if !silentIfMissing {
            errorNotice = nil
            actionNotice = nil
        }

        deckTask = Task { @MainActor in
            let detached = Task.detached(priority: .userInitiated) { () -> (CodeWalkthroughDeck?, [String: [(lineNumber: Int, text: String)]]) in
                guard let loaded = ProductivityFileSafetyHelper.loadDeckFromDisk(root: capturedRoot, rootCanon: capturedRootCanon) else {
                    return (nil, [:])
                }
                let slices = ProductivityFileSafetyHelper.loadSlideCodeSlices(for: loaded, root: capturedRoot, rootCanon: capturedRootCanon)
                return (loaded, slices)
            }
            let (loadedDeck, loadedSlices) = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  deckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isLoadingDeck = false
            deckTask = nil
            if let loadedDeck {
                deck = loadedDeck
                slideCodeCache = loadedSlices
                if !silentIfMissing {
                    actionNotice = L10n.tr(
                        "Đã tải \(loadedDeck.slides.count) slide từ \(CodeWalkthroughCore.deckRelativePath).",
                        "Loaded {0} slide(s) from {1}.", values: ["\(loadedDeck.slides.count)", "\(CodeWalkthroughCore.deckRelativePath)"])
                }
            } else {
                if deck.title.isEmpty || deck.title == "Code Walkthrough" {
                    deck.title = "\(displayName) Code Walkthrough"
                }
                if !silentIfMissing {
                    errorNotice = L10n.tr(
                        "Chưa có tệp \(CodeWalkthroughCore.deckRelativePath) hợp lệ. Hãy bấm \"Tự tạo Deck\".",
                        "No valid {0} found. Tap \"Auto-Generate\" to create one.", values: ["\(CodeWalkthroughCore.deckRelativePath)"])
                }
            }
        }
    }

    func autoGenerateWalkthroughDeck() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let workspaceName = workspace.workspaceDisplayName
        deckTask?.cancel()
        deckRunID &+= 1
        let runID = deckRunID
        isLoadingDeck = true
        errorNotice = nil
        actionNotice = nil

        deckTask = Task { @MainActor in
            let detached = Task.detached(priority: .userInitiated) { () -> (CodeWalkthroughDeck, [String: [(lineNumber: Int, text: String)]]) in
                let scanned = ProductivityFileSafetyHelper.scanWorkspaceForWalkthrough(
                    root: capturedRoot,
                    rootCanon: capturedRootCanon,
                    maxFiles: 120,
                    maxFileBytes: 256 * 1024
                )
                let built = CodeWalkthroughCore.buildAutoDeck(
                    from: scanned,
                    workspaceName: workspaceName,
                    maxSlides: 8
                )
                let slices = ProductivityFileSafetyHelper.loadSlideCodeSlices(
                    for: built,
                    root: capturedRoot,
                    rootCanon: capturedRootCanon
                )
                return (built, slices)
            }
            let (builtDeck, builtSlices) = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  deckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isLoadingDeck = false
            deckTask = nil
            deck = builtDeck
            slideCodeCache = builtSlices
            if builtDeck.slides.isEmpty {
                errorNotice = L10n.tr(
                    "Không tìm thấy tệp mã nguồn an toàn nào để tạo slide.",
                    "No eligible non-sensitive source files found to build slides."
                )
            } else {
                actionNotice = L10n.tr(
                    "Đã tự tạo \(builtDeck.slides.count) slide walkthrough. Bấm \"Lưu Deck\" để lưu vào .3012/walkthrough.json.",
                    "Auto-generated {0} walkthrough slide(s). Tap \"Save Deck\" to persist.", values: ["\(builtDeck.slides.count)"])
            }
        }
    }

    private func reloadSlideCodeCacheForCurrentDeck() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let snapshotDeck = deck
        deckTask?.cancel()
        deckRunID &+= 1
        let runID = deckRunID
        isLoadingDeck = true

        deckTask = Task { @MainActor in
            let detached = Task.detached(priority: .userInitiated) {
                ProductivityFileSafetyHelper.loadSlideCodeSlices(
                    for: snapshotDeck,
                    root: capturedRoot,
                    rootCanon: capturedRootCanon
                )
            }
            let slices = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  deckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isLoadingDeck = false
            deckTask = nil
            slideCodeCache = slices
        }
    }

    func saveWalkthroughDeckAtomically() {
        guard !isSavingDeck, !workspace.isApplyingAgentCheckpoint else { return }
        guard let encodedJSON = CodeWalkthroughCore.encodeDeck(deck) else {
            errorNotice = L10n.tr(
                "Không thể mã hóa bộ slide (vượt quá giới hạn 512 KiB).",
                "Could not encode walkthrough deck (exceeds 512 KiB limit)."
            )
            return
        }

        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let deckRel = CodeWalkthroughCore.deckRelativePath

        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(deckRel, under: capturedRoot) else {
            errorNotice = L10n.tr("Từ chối ghi vào đường dẫn chứa symlink.", "Refusing to write through a symlink path.")
            return
        }

        let dot3012Dir = capturedRoot.appendingPathComponent(".3012")
        if FileManager.default.fileExists(atPath: dot3012Dir.path)
            && !ProductivityFileSafetyHelper.isNonSymlinkDirectory(atPath: dot3012Dir.path) {
            errorNotice = L10n.tr(".3012 không phải thư mục hợp lệ.", ".3012 is not a regular directory.")
            return
        }

        let targetURL = capturedRoot.appendingPathComponent(deckRel)
        let targetCanonLower = WorkspaceManager.canonicalPath(targetURL).lowercased()
        if workspace.openTabs.contains(where: {
            WorkspaceManager.canonicalPath($0.fileURL).lowercased() == targetCanonLower && ($0.isReadOnlyLargeFile || $0.requiresDiskReview)
        }) {
            errorNotice = L10n.tr(
                "Tệp walkthrough.json đang ở chế độ chỉ đọc hoặc chờ duyệt đĩa.",
                "walkthrough.json is open in read-only or pending disk review mode."
            )
            return
        }
        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            errorNotice = L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi lưu.",
                "Resolve pending disk review in open tabs before saving."
            )
            return
        }

        saveDeckTask?.cancel()
        saveDeckRunID &+= 1
        let runID = saveDeckRunID
        isSavingDeck = true
        errorNotice = nil
        actionNotice = nil

        saveDeckTask = Task { @MainActor in
            defer {
                if saveDeckRunID == runID {
                    isSavingDeck = false
                    saveDeckTask = nil
                }
            }
            guard await workspace.saveAllTabsAsync(), workspace.rootURL == capturedRoot else {
                errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi ghi Deck.", "Could not save open tabs before writing deck.")
                return
            }
            let detached = Task.detached(priority: .userInitiated) { () -> Result<String?, Error> in
                do {
                    guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(deckRel, under: capturedRoot) else {
                        throw ProjectAgentFailure.invalidPath(deckRel)
                    }
                    let safeURL = try ProjectFileAccess.target(deckRel, root: capturedRoot)
                    return .success(try ProductivityFileSafetyHelper.readExistingUTF8TextAtomically(
                        at: safeURL,
                        relativePath: deckRel
                    ))
                } catch {
                    return .failure(error)
                }
            }
            let beforeResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  saveDeckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
                  !workspace.isApplyingAgentCheckpoint else {
                if !Task.isCancelled && saveDeckRunID == runID {
                    errorNotice = L10n.tr("Workspace đã thay đổi trong lúc lưu.", "Workspace changed while preparing save.")
                }
                return
            }

            switch beforeResult {
            case .failure(let err):
                errorNotice = err.localizedDescription
            case .success(let beforeContent):
                if beforeContent == encodedJSON {
                    actionNotice = L10n.tr("Bộ slide đã được lưu sẵn tại \(deckRel).", "Walkthrough deck is already up to date at {0}.", values: ["\(deckRel)"])
                    return
                }
                let change = ProjectFileChange(path: deckRel, before: beforeContent, after: encodedJSON)
                do {
                    try await projectAgent.applyVPSChanges([change], label: "Walkthrough Deck", workspace: workspace)
                    guard !Task.isCancelled,
                          saveDeckRunID == runID,
                          WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                        return
                    }
                    actionNotice = L10n.tr("Đã lưu bộ slide nguyên tử tại \(deckRel).", "Saved walkthrough deck atomically to {0}.", values: ["\(deckRel)"])
                } catch {
                    if !Task.isCancelled && saveDeckRunID == runID {
                        errorNotice = error.localizedDescription
                    }
                }
            }
        }
    }

    func beginAddingSlide() {
        editingSlideID = nil
        if let activeTab = workspace.activeTab,
           let rel = workspace.relativePathIfInsideRoot(activeTab.fileURL),
           CodeWalkthroughCore.isAllowedSlideRelativePath(rel) {
            draftSlideTitle = activeTab.fileURL.lastPathComponent
            draftSlidePath = rel
        } else {
            draftSlideTitle = "Slide \(deck.slides.count + 1)"
            draftSlidePath = ""
        }
        draftSlideStartLine = "1"
        draftSlideEndLine = "35"
        draftSlideNotes = ""
        draftSlideSnippet = ""
        isEditingSlide = true
    }

    func beginEditingSlide(_ slide: CodeWalkthroughSlide) {
        editingSlideID = slide.id
        draftSlideTitle = slide.title
        draftSlidePath = slide.relativePath
        draftSlideStartLine = String(slide.startLine)
        draftSlideEndLine = String(slide.endLine)
        draftSlideNotes = slide.speakerNotes
        draftSlideSnippet = slide.codeSnippetOverride ?? ""
        isEditingSlide = true
    }

    func commitDraftSlide() {
        let rawRel = draftSlidePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRel = rawRel.hasPrefix("./") ? String(rawRel.dropFirst(2)) : rawRel
        let cleanSnippet = draftSlideSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : String(draftSlideSnippet.prefix(32_768))

        if rawRel.isEmpty {
            guard cleanSnippet != nil else {
                errorNotice = L10n.tr(
                    "Hãy nhập đường dẫn tệp hợp lệ hoặc dán đoạn code ghi đè.",
                    "Provide a valid workspace file path or a code snippet override."
                )
                return
            }
        } else {
            guard CodeWalkthroughCore.isAllowedSlideRelativePath(rawRel) else {
                errorNotice = L10n.tr(
                    "Đường dẫn không hợp lệ hoặc bị chặn bởi Secret Guard: \(rawRel)",
                    "Invalid or sensitive file path rejected: {0}", values: ["\(rawRel)"])
                return
            }
        }

        let rawStart = Int(draftSlideStartLine.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        let start = min(CodeWalkthroughCore.maxLineNumber, max(1, rawStart))
        let defaultEnd = min(CodeWalkthroughCore.maxLineNumber, start + 34)
        let rawEnd = Int(draftSlideEndLine.trimmingCharacters(in: .whitespacesAndNewlines)) ?? defaultEnd
        let end = min(CodeWalkthroughCore.maxLineNumber, max(start, rawEnd))
        let cleanTitle = draftSlideTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty
            ? (cleanRel.isEmpty ? "Slide \(deck.slides.count + 1)" : (cleanRel as NSString).lastPathComponent)
            : String(cleanTitle.prefix(200))

        let slide = CodeWalkthroughSlide(
            id: editingSlideID ?? UUID().uuidString,
            title: finalTitle,
            relativePath: cleanRel,
            startLine: start,
            endLine: end,
            speakerNotes: String(draftSlideNotes.prefix(4_000)),
            codeSnippetOverride: cleanSnippet
        )

        if let editID = editingSlideID,
           let idx = deck.slides.firstIndex(where: { $0.id == editID }) {
            deck.slides[idx] = slide
        } else if deck.slides.count < CodeWalkthroughCore.maxSlides {
            deck.slides.append(slide)
        }

        isEditingSlide = false
        editingSlideID = nil
        errorNotice = nil
        reloadSlideCodeCacheForCurrentDeck()
    }

    func moveSlide(at index: Int, direction: Int) {
        let target = index + direction
        guard index >= 0, index < deck.slides.count, target >= 0, target < deck.slides.count else { return }
        deck.slides.swapAt(index, target)
    }

    func deleteSlide(id: String) {
        deck.slides.removeAll { $0.id == id }
        slideCodeCache.removeValue(forKey: id)
    }

    func presentWalkthrough(startingAt index: Int) {
        guard !deck.slides.isEmpty else { return }
        presenterStartIndex = max(0, min(index, deck.slides.count - 1))
        showPresenter = true
    }
}
