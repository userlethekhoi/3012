import Darwin
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Shared Safe File Access Helpers for File Inspectors

private enum InspectorFileSecurity {
    static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "p12", "pfx", "cer", "crt", "der", "p8",
        "key", "mobileprovision", "provisionprofile", "keystore", "jks", "exe", "dll",
        "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static let rasterImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp"
    ]

    @MainActor
    static func resolveExistingSafeFile(
        relativePath: String,
        workspace: WorkspaceManager
    ) -> (url: URL, relativePath: String)? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned) else {
            return nil
        }

        let candidate = workspace.rootURL.appendingPathComponent(cleaned)
        guard FileManager.default.fileExists(atPath: candidate.path),
              let vals = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              vals.isRegularFile == true,
              vals.isSymbolicLink != true else {
            return nil
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(candidate)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return nil
        }

        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return nil
        }
        return (candidate, resolvedRel)
    }

    @MainActor
    static func resolveSafeOutputFile(
        relativePath: String,
        workspace: WorkspaceManager
    ) -> (url: URL, relativePath: String)? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned) else {
            return nil
        }
        guard let target = try? ProjectFileAccess.target(cleaned, root: workspace.rootURL) else {
            return nil
        }

        let fm = FileManager.default
        if let targetAttrs = try? fm.attributesOfItem(atPath: target.path),
           (targetAttrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            return nil
        }

        var ancestor = target
        var suffix: [String] = []
        while !fm.fileExists(atPath: ancestor.path) {
            if let attrs = try? fm.attributesOfItem(atPath: ancestor.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                return nil
            }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return nil }
            ancestor = parent
        }

        var resolvedURL = URL(fileURLWithPath: WorkspaceManager.canonicalPath(ancestor))
        for component in suffix {
            resolvedURL.appendPathComponent(component)
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let resolvedCanon = resolvedURL.standardizedFileURL.path
        guard resolvedCanon.hasPrefix(rootPrefix) else {
            return nil
        }

        let resolvedRel = String(resolvedCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return nil
        }
        return (target, resolvedRel)
    }

    @MainActor
    static func listSafeWorkspaceFiles(
        workspace: WorkspaceManager,
        includeBinaries: Bool
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        for tab in workspace.openTabs where !tab.isReadOnlyLargeFile {
            guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            if !includeBinaries && binaryExtensions.contains(tab.fileURL.pathExtension.lowercased()) {
                continue
            }
            if seen.insert(rel).inserted {
                result.append(rel)
            }
        }

        for url in workspace.flattenFiles(in: workspace.fileTree) {
            guard let rel = workspace.relativePathIfInsideRoot(url),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            if !includeBinaries && binaryExtensions.contains(url.pathExtension.lowercased()) {
                continue
            }
            if seen.insert(rel).inserted {
                result.append(rel)
            }
        }

        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func readBoundedData(at url: URL, maxBytes: Int) -> (data: Data, totalBytes: Int)? {
        guard maxBytes > 0 else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            return nil
        }

        var chunk = Data()
        if st.st_size > 0 {
            chunk.reserveCapacity(Int(min(st.st_size, Int64(maxBytes))))
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while chunk.count < maxBytes {
            let toRead = min(buffer.count, maxBytes - chunk.count)
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                chunk.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        let totalBytes = max(Int(clamping: st.st_size), chunk.count)
        return (chunk, totalBytes)
    }

    static func uniqueExportRelativePath(
        stem: String,
        suffix: String,
        ext: String,
        directory: String,
        workspaceRoot: URL
    ) -> String {
        let cleanStem = stem.isEmpty ? "asset" : stem
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        let firstCandidate = "\(prefix)\(cleanStem)\(suffix).\(ext)"
        if !FileManager.default.fileExists(atPath: workspaceRoot.appendingPathComponent(firstCandidate).path) {
            return firstCandidate
        }
        for index in 2...99 {
            let candidate = "\(prefix)\(cleanStem)\(suffix)_\(index).\(ext)"
            if !FileManager.default.fileExists(atPath: workspaceRoot.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        let fallbackToken = String(UUID().uuidString.prefix(8)).lowercased()
        return "\(prefix)\(cleanStem)\(suffix)_\(fallbackToken).\(ext)"
    }

    static func humanReadableByteCount(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KiB", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.2f MiB", mb)
    }

    static func detectMagicSignature(in data: Data) -> String {
        let bytes = [UInt8](data.prefix(16))
        guard !bytes.isEmpty else { return "Empty" }
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "PNG Image"
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "JPEG Image"
        }
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
            return "GIF Image"
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return "WebP Image"
        }
        if bytes.count >= 4 && bytes[0] == 0x00 && bytes[1] == 0x61 && bytes[2] == 0x73 && bytes[3] == 0x6D {
            return "WebAssembly (.wasm)"
        }
        if bytes.count >= 4 && bytes[0] == 0x7F && bytes[1] == 0x45 && bytes[2] == 0x4C && bytes[3] == 0x46 {
            return "ELF Binary"
        }
        if bytes.count >= 4 {
            let magic = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            if magic == 0xFEEDFACF || magic == 0xCFFAEDFE || magic == 0xFEEDFACE || magic == 0xCEFAEDFE || magic == 0xCAFEBABE {
                return "Mach-O / Universal Binary"
            }
        }
        if bytes.count >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04 {
            return "ZIP / IPA Archive"
        }
        if bytes.count >= 4 && bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46 {
            return "PDF Document"
        }
        if bytes.count >= 15, let prefixStr = String(bytes: bytes.prefix(15), encoding: .ascii), prefixStr == "SQLite format 3" {
            return "SQLite 3 Database"
        }
        if !bytes.contains(0), String(data: data.prefix(256), encoding: .utf8) != nil {
            return "UTF-8 Text"
        }
        return "Raw Binary"
    }
}

// MARK: - #12 Dual-File Split Editor Sheet

public struct DualFileSplitEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences

    private struct SplitPaneState {
        var relativePath: String = ""
        var content: String = ""
        var savedContent: String = ""
        var loadError: String? = nil

        var isDirty: Bool {
            !relativePath.isEmpty && loadError == nil && content != savedContent
        }

        var lineCount: Int {
            guard !content.isEmpty else { return 1 }
            return content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").count
        }
    }

    private enum LayoutMode: String, CaseIterable {
        case auto
        case sideBySide
        case stacked
    }

    private struct PendingPaneSwitch: Identifiable {
        let id = UUID()
        let isA: Bool
        let relativePath: String
    }

    @State private var availableFiles: [String] = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var paneA = SplitPaneState()
    @State private var paneB = SplitPaneState()
    @State private var layoutMode: LayoutMode = .auto
    @State private var statusBanner: String? = nil
    @State private var errorBanner: String? = nil
    @State private var pendingPaneSwitch: PendingPaneSwitch? = nil

    public init(
        workspace: WorkspaceManager,
        preferences: EditorPreferences
    ) {
        self.workspace = workspace
        self.preferences = preferences
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                splitToolbar

                if let banner = statusBanner {
                    noticeBanner(text: banner, isError: false) {
                        statusBanner = nil
                    }
                }
                if let err = errorBanner {
                    noticeBanner(text: err, isError: true) {
                        errorBanner = nil
                    }
                }

                Divider()

                if availableFiles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 34))
                            .foregroundColor(.secondary)
                        Text(preferences.tr("Chưa có file văn bản nào trong workspace.", "No editable text files found in workspace."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    GeometryReader { geo in
                        let useHorizontal: Bool = {
                            switch layoutMode {
                            case .sideBySide: return true
                            case .stacked: return false
                            case .auto: return geo.size.width >= 600
                            }
                        }()

                        if useHorizontal {
                            HStack(spacing: 0) {
                                splitPaneView(
                                    title: preferences.tr("Khung A", "Pane A"),
                                    pane: $paneA,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: true, relativePath: $0) },
                                    onSave: { _ = savePane(isA: true) }
                                )
                                Divider()
                                splitPaneView(
                                    title: preferences.tr("Khung B", "Pane B"),
                                    pane: $paneB,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: false, relativePath: $0) },
                                    onSave: { _ = savePane(isA: false) }
                                )
                            }
                        } else {
                            VStack(spacing: 0) {
                                splitPaneView(
                                    title: preferences.tr("Khung A", "Pane A"),
                                    pane: $paneA,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: true, relativePath: $0) },
                                    onSave: { _ = savePane(isA: true) }
                                )
                                Divider()
                                splitPaneView(
                                    title: preferences.tr("Khung B", "Pane B"),
                                    pane: $paneB,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: false, relativePath: $0) },
                                    onSave: { _ = savePane(isA: false) }
                                )
                            }
                        }
                    }
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle(preferences.tr("Chia đôi Editor (2 File)", "Dual-File Split Editor"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapSplitEditor()
            }
            .alert(
                preferences.tr("Có thay đổi chưa lưu", "Unsaved Changes"),
                isPresented: Binding(
                    get: { pendingPaneSwitch != nil },
                    set: { isPresented in
                        if !isPresented { pendingPaneSwitch = nil }
                    }
                ),
                presenting: pendingPaneSwitch
            ) { pending in
                Button(preferences.tr("Lưu & Chuyển", "Save & Switch")) {
                    pendingPaneSwitch = nil
                    if savePane(isA: pending.isA) {
                        if pending.isA {
                            loadPaneA(relativePath: pending.relativePath)
                        } else {
                            loadPaneB(relativePath: pending.relativePath)
                        }
                    }
                }
                Button(preferences.tr("Bỏ thay đổi", "Discard Changes"), role: .destructive) {
                    pendingPaneSwitch = nil
                    if pending.isA {
                        loadPaneA(relativePath: pending.relativePath)
                    } else {
                        loadPaneB(relativePath: pending.relativePath)
                    }
                }
                Button(preferences.tr("Hủy", "Cancel"), role: .cancel) {
                    pendingPaneSwitch = nil
                }
            } message: { pending in
                let paneLabel = pending.isA
                    ? preferences.tr("Khung A", "Pane A")
                    : preferences.tr("Khung B", "Pane B")
                let currentPath = pending.isA ? paneA.relativePath : paneB.relativePath
                Text(preferences.tr(
                    "\(paneLabel) đang có chỉnh sửa chưa lưu tại '\(currentPath)'. Bạn muốn lưu trước khi chuyển sang '\(pending.relativePath)' không?",
                    "\(paneLabel) has unsaved edits in '\(currentPath)'. Save before switching to '\(pending.relativePath)'?"
                ))
            }
        }
    }

    private var splitToolbar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        swapPanes()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                            Text(preferences.tr("Đổi khung", "Swap"))
                        }
                    }

                    IDEPillButton(prominence: .prominent, tint: .green) {
                        saveBothPanes()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                            Text(preferences.tr("Lưu cả 2", "Save Both"))
                        }
                    }
                    .disabled(!paneA.isDirty && !paneB.isDirty)
                }
            }

            Picker("Layout", selection: $layoutMode) {
                Text(preferences.tr("Tự động", "Auto")).tag(LayoutMode.auto)
                Text(preferences.tr("Ngang", "2-Col")).tag(LayoutMode.sideBySide)
                Text(preferences.tr("Dọc", "Stack")).tag(LayoutMode.stacked)
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private func splitPaneView(
        title: String,
        pane: Binding<SplitPaneState>,
        palette: IDEColorPalette,
        onSelectPath: @escaping (String) -> Void,
        onSave: @escaping () -> Void
    ) -> some View {
        let state = pane.wrappedValue
        let detectedLang: CodeLanguage = state.relativePath.isEmpty
            ? .plainText
            : CodeLanguage.detect(
                from: workspace.rootURL.appendingPathComponent(state.relativePath),
                contentSample: String(state.content.prefix(1200))
            )

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Menu {
                    if !workspace.openTabs.isEmpty {
                        Section(preferences.tr("Tab đang mở", "Open Tabs")) {
                            ForEach(workspace.openTabs) { tab in
                                if !tab.isReadOnlyLargeFile,
                                   !tab.requiresDiskReview,
                                   let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                                   !AgentContextSecretGuard.isSensitivePath(rel),
                                   !InspectorFileSecurity.binaryExtensions.contains(tab.fileURL.pathExtension.lowercased()) {
                                    Button(rel) {
                                        onSelectPath(rel)
                                    }
                                }
                            }
                        }
                    }
                    Section(preferences.tr("File trong Workspace", "Workspace Files")) {
                        ForEach(availableFiles.prefix(80), id: \.self) { rel in
                            Button(rel) {
                                onSelectPath(rel)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                        Text(state.relativePath.isEmpty ? title : state.relativePath)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if state.isDirty {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
                }

                Spacer()

                Text("\(detectedLang.shortBadgeName) • \(state.lineCount)L")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)

                Button {
                    onSave()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(state.isDirty ? .green : .secondary)
                }
                .disabled(!state.isDirty)
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(hex: palette.headerBackground).opacity(0.9))

            Divider()

            if let loadErr = state.loadError {
                Text(loadErr)
                    .font(.system(size: 11.5))
                    .foregroundColor(.red)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                TextEditor(text: pane.content)
                    .font(.system(size: max(11, min(preferences.fontSize, 18)), design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bootstrapSplitEditor() {
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        availableFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: false)
        guard !availableFiles.isEmpty else { return }

        if paneA.relativePath.isEmpty {
            if let active = workspace.activeTab,
               !active.isReadOnlyLargeFile,
               !active.requiresDiskReview,
               let rel = workspace.relativePathIfInsideRoot(active.fileURL),
               availableFiles.contains(rel) {
                loadPaneA(relativePath: rel)
            } else {
                loadPaneA(relativePath: availableFiles[0])
            }
        }

        if paneB.relativePath.isEmpty {
            let secondTab = workspace.openTabs.compactMap { tab -> String? in
                guard !tab.isReadOnlyLargeFile,
                      !tab.requiresDiskReview,
                      let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                      rel != paneA.relativePath,
                      availableFiles.contains(rel) else { return nil }
                return rel
            }.first
            let fallback = availableFiles.first(where: { $0 != paneA.relativePath }) ?? paneA.relativePath
            loadPaneB(relativePath: secondTab ?? fallback)
        }
    }

    private func requestSelectPath(isA: Bool, relativePath: String) {
        let current = isA ? paneA : paneB
        if current.isDirty {
            pendingPaneSwitch = PendingPaneSwitch(isA: isA, relativePath: relativePath)
            return
        }
        if isA {
            loadPaneA(relativePath: relativePath)
        } else {
            loadPaneB(relativePath: relativePath)
        }
    }

    private func loadPaneA(relativePath: String) {
        paneA = loadPaneState(relativePath: relativePath)
    }

    private func loadPaneB(relativePath: String) {
        paneB = loadPaneState(relativePath: relativePath)
    }

    private func panesReferToSameFile(_ first: SplitPaneState, _ second: SplitPaneState) -> Bool {
        guard !first.relativePath.isEmpty, !second.relativePath.isEmpty else { return false }
        if first.relativePath == second.relativePath { return true }
        let urlA = workspace.rootURL.appendingPathComponent(first.relativePath)
        let urlB = workspace.rootURL.appendingPathComponent(second.relativePath)
        return WorkspaceManager.canonicalPath(urlA) == WorkspaceManager.canonicalPath(urlB)
    }

    private func loadPaneState(relativePath: String) -> SplitPaneState {
        guard let resolved = InspectorFileSecurity.resolveExistingSafeFile(relativePath: relativePath, workspace: workspace) else {
            return SplitPaneState(
                relativePath: relativePath,
                content: "",
                savedContent: "",
                loadError: preferences.tr("Không thể mở file (ngoài workspace hoặc file nhạy cảm).", "Blocked: file is outside workspace root or sensitive.")
            )
        }

        let targetCanon = WorkspaceManager.canonicalPath(resolved.url)
        if let openTab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
            if openTab.isReadOnlyLargeFile || openTab.requiresDiskReview {
                return SplitPaneState(
                    relativePath: resolved.relativePath,
                    content: "",
                    savedContent: "",
                    loadError: preferences.tr(
                        "File đang mở ở chế độ chỉ đọc (file lớn) hoặc cần duyệt xung đột trước khi sửa.",
                        "File is open in read-only large-file mode or requires disk review before editing."
                    )
                )
            }
            return SplitPaneState(
                relativePath: resolved.relativePath,
                content: openTab.content,
                savedContent: openTab.savedContent,
                loadError: nil
            )
        }

        if let text = TextFileTransaction.readSnapshot(at: resolved.url, maxBytes: 1_048_576) {
            return SplitPaneState(
                relativePath: resolved.relativePath,
                content: text,
                savedContent: text,
                loadError: nil
            )
        }

        return SplitPaneState(
            relativePath: resolved.relativePath,
            content: "",
            savedContent: "",
            loadError: preferences.tr("Không đọc được nội dung UTF-8 (file nhị phân hoặc quá 1 MiB).", "Could not read UTF-8 text (binary or > 1 MiB).")
        )
    }

    private func swapPanes() {
        let temp = paneA
        paneA = paneB
        paneB = temp
        statusBanner = preferences.tr("Đã đổi vị trí Khung A ↔ Khung B.", "Swapped Pane A ↔ Pane B.")
    }

    private func saveBothPanes() {
        let sameFile = panesReferToSameFile(paneA, paneB)
        if sameFile && paneA.isDirty && paneB.isDirty {
            if paneA.content != paneB.content {
                errorBanner = preferences.tr(
                    "Xung đột: Cả Khung A và Khung B đều có sửa đổi khác nhau cho '\(paneA.relativePath)'. Hãy lưu từng khung để chọn phiên bản cần giữ.",
                    "Conflict: Both Pane A and Pane B have different unsaved edits to '\(paneA.relativePath)'. Save one pane individually to choose which version to keep."
                )
                return
            }
            _ = savePane(isA: true)
            return
        }
        if paneA.isDirty {
            _ = savePane(isA: true)
        }
        if paneB.isDirty {
            _ = savePane(isA: false)
        }
    }

    @discardableResult
    private func savePane(isA: Bool) -> Bool {
        guard !BiometricVaultService.shared.isLocked else { return false }
        let state = isA ? paneA : paneB
        guard !state.relativePath.isEmpty, state.loadError == nil else { return false }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lưu lại sau.", "A checkpoint operation is in progress; please wait before saving.")
            return false
        }
        guard !capturedWorkspaceRoot.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedWorkspaceRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Đóng và mở lại Split Editor để tránh ghi nhầm project.", "Workspace changed. Reopen Split Editor before saving.")
            return false
        }
        guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: state.relativePath, workspace: workspace) else {
            errorBanner = preferences.tr("Đường dẫn không hợp lệ hoặc nhạy cảm.", "Rejected unsafe or sensitive target path.")
            return false
        }

        let savedCanon = WorkspaceManager.canonicalPath(resolved.url)
        if let existingTab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }),
           (existingTab.isReadOnlyLargeFile || existingTab.requiresDiskReview) {
            errorBanner = preferences.tr(
                "Không thể ghi đè file đang ở chế độ chỉ đọc hoặc chờ duyệt xung đột.",
                "Cannot overwrite a file open in read-only large-file or disk-review mode."
            )
            return false
        }

        do {
            workspace.cancelPendingAutoSaves()
            try TextFileTransaction.write(state.content, to: resolved.url)
            if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }) {
                let utf16Length = (state.content as NSString).length
                workspace.openTabs[tabIdx].content = state.content
                workspace.openTabs[tabIdx].savedContent = state.content
                workspace.openTabs[tabIdx].isRecoveredDraft = false
                workspace.openTabs[tabIdx].requiresDiskReview = false
                workspace.openTabs[tabIdx].selectedRangeLocation = min(workspace.openTabs[tabIdx].selectedRangeLocation, utf16Length)
                workspace.openTabs[tabIdx].selectedRangeLength = 0
            }

            let sameSibling = panesReferToSameFile(paneA, paneB)
            var siblingPreservedWarning: String? = nil
            if isA {
                paneA.savedContent = state.content
                if sameSibling {
                    if paneB.isDirty && paneB.content != state.content {
                        paneB.savedContent = state.content
                        siblingPreservedWarning = preferences.tr(
                            "Đã lưu Khung A. Khung B vẫn giữ bản sửa chưa lưu riêng của cùng file này.",
                            "Saved Pane A. Pane B still holds separate unsaved edits to this file."
                        )
                    } else {
                        paneB.content = state.content
                        paneB.savedContent = state.content
                    }
                }
            } else {
                paneB.savedContent = state.content
                if sameSibling {
                    if paneA.isDirty && paneA.content != state.content {
                        paneA.savedContent = state.content
                        siblingPreservedWarning = preferences.tr(
                            "Đã lưu Khung B. Khung A vẫn giữ bản sửa chưa lưu riêng của cùng file này.",
                            "Saved Pane B. Pane A still holds separate unsaved edits to this file."
                        )
                    } else {
                        paneA.content = state.content
                        paneA.savedContent = state.content
                    }
                }
            }

            // Emit single outbound workspace mutation (handles PC Sync + SFTP mirror once) without double SFTP upload.
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: resolved.relativePath, content: state.content))
            }
            workspace.recomputeAllFileStatuses()
            workspace.onFileSavedOrChanged?()
            errorBanner = siblingPreservedWarning
            statusBanner = preferences.tr("Đã lưu \(resolved.relativePath)", "Saved \(resolved.relativePath)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @ViewBuilder
    private func noticeBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.primary)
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

// MARK: - #13 Jupyter Notebook (.ipynb) Studio Sheet

public struct JupyterNotebookSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var preferences: EditorPreferences
    public let initialRelativePath: String?

    @State private var notebookFiles: [String] = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var selectedRelativePath: String = ""
    @State private var document = JupyterNotebookDocument(languageName: "python", cells: [])
    @State private var runningCellID: String? = nil
    @State private var isRunningAll: Bool = false
    @State private var notebookRunTask: Task<Void, Never>? = nil
    @State private var nextExecutionCount: Int = 1
    @State private var editingMarkdownCellIDs: Set<String> = []
    @State private var hasUnsavedChanges: Bool = false
    @State private var statusBanner: String? = nil
    @State private var errorBanner: String? = nil

    private var isExecutingNotebook: Bool {
        runningCellID != nil || isRunningAll
    }

    public init(
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        sshService: SSHWorkspaceService,
        preferences: EditorPreferences,
        initialRelativePath: String? = nil
    ) {
        self.workspace = workspace
        self.runner = runner
        self.sshService = sshService
        self.preferences = preferences
        self.initialRelativePath = initialRelativePath
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                notebookToolbar

                if let banner = statusBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.system(size: 12))
                        Text(banner)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(2)
                        Spacer()
                        Button { statusBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.12))
                }

                if let err = errorBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.system(size: 12))
                        Text(err)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.red)
                            .lineLimit(3)
                        Spacer()
                        Button { errorBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.12))
                }

                Divider()

                if selectedRelativePath.isEmpty {
                    emptyNotebookView
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(document.cells) { cell in
                                notebookCellCard(cell: cell, palette: palette)
                            }

                            HStack(spacing: 8) {
                                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                    appendCell(kind: .code)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                        Text(preferences.tr("Ô Code", "Code Cell"))
                                    }
                                }
                                .disabled(isExecutingNotebook)

                                IDEPillButton(prominence: .secondary, tint: .purple) {
                                    appendCell(kind: .markdown)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                        Text(preferences.tr("Ô Markdown", "Markdown Cell"))
                                    }
                                }
                                .disabled(isExecutingNotebook)

                                Spacer()
                            }
                            .padding(.top, 4)
                        }
                        .padding(12)
                    }
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle("Jupyter Notebook (.ipynb)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapNotebooks()
            }
            .onDisappear {
                notebookRunTask?.cancel()
                notebookRunTask = nil
            }
            .onChange(of: workspace.rootURL) { _ in
                notebookRunTask?.cancel()
                notebookRunTask = nil
            }
        }
    }

    private var notebookToolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    if notebookFiles.isEmpty {
                        Text(preferences.tr("Chưa có file .ipynb", "No .ipynb files yet"))
                    } else {
                        ForEach(notebookFiles, id: \.self) { path in
                            Button(path) {
                                loadNotebook(relativePath: path)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .foregroundColor(.orange)
                        Text(selectedRelativePath.isEmpty
                             ? preferences.tr("Chọn file .ipynb", "Pick .ipynb file")
                             : selectedRelativePath)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if hasUnsavedChanges {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
                .disabled(isExecutingNotebook)

                Spacer()

                Menu {
                    Button("Python 3 (SSH / Cloud)") {
                        document.languageName = "python"
                        hasUnsavedChanges = true
                    }
                    Button("JavaScript (Local QuickJS)") {
                        document.languageName = "javascript"
                        hasUnsavedChanges = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11))
                        Text(document.languageName.uppercased())
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .cornerRadius(6)
                }
                .disabled(isExecutingNotebook)
            }

            HStack(spacing: 8) {
                IDEPillButton(prominence: .secondary, tint: .orange) {
                    createSampleNotebook()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.badge.plus")
                        Text(preferences.tr("Tạo mẫu .ipynb", "New Sample"))
                    }
                }
                .disabled(isExecutingNotebook)

                IDEPillButton(prominence: .prominent, tint: .accentColor) {
                    startNotebookRunAll()
                } label: {
                    HStack(spacing: 4) {
                        if isRunningAll {
                            ProgressView().scaleEffect(0.7)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(preferences.tr("Chạy tất cả", "Run All"))
                    }
                }
                .disabled(selectedRelativePath.isEmpty || isExecutingNotebook)

                Spacer()

                IDEPillButton(prominence: .prominent, tint: .green) {
                    saveNotebook()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.down")
                        Text(preferences.tr("Lưu .ipynb", "Save"))
                    }
                }
                .disabled(selectedRelativePath.isEmpty || isExecutingNotebook)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var emptyNotebookView: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text")
                .font(.system(size: 38))
                .foregroundColor(.orange)
            Text(preferences.tr("Jupyter Notebook Studio (.ipynb)", "Jupyter Notebook Studio (.ipynb)"))
                .font(.headline)
            Text(preferences.tr(
                "Mở file .ipynb trong workspace hoặc tạo notebook mẫu để chỉnh sửa ô Markdown / Code và chạy ngay bằng QuickJS cục bộ hoặc Python (SSH / Cloud).",
                "Open a workspace .ipynb notebook or create a sample notebook to edit Markdown & Code cells and execute via local QuickJS or Python (SSH / Cloud)."
            ))
            .font(.caption)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)

            IDEActionButton(prominence: .prominent, tint: .orange, fullWidth: false) {
                createSampleNotebook()
            } label: {
                Label(preferences.tr("Tạo notebook_demo.ipynb", "Create notebook_demo.ipynb"), systemImage: "plus")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func notebookCellCard(cell: NotebookCell, palette: IDEColorPalette) -> some View {
        let cellID = cell.id
        let currentIndex = document.cells.firstIndex(where: { $0.id == cellID })
        let isRunningThis = (runningCellID == cellID)
        let isMarkdownPreview = (cell.kind == .markdown && !editingMarkdownCellIDs.contains(cellID))
        let sourceBinding = Binding<String>(
            get: {
                guard let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) else { return "" }
                return document.cells[resolvedIdx].source
            },
            set: { newValue in
                guard let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) else { return }
                document.cells[resolvedIdx].source = newValue
                hasUnsavedChanges = true
            }
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if cell.kind == .code {
                    let badge = cell.executionCount.map { "In [\($0)]:" } ?? "In [ ]:"
                    Text(badge)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.accentColor)
                } else {
                    Text(cell.kind == .markdown ? "MARKDOWN" : "RAW")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.15))
                        .foregroundColor(.purple)
                        .cornerRadius(4)
                }

                Spacer()

                if cell.kind == .markdown {
                    Button {
                        if editingMarkdownCellIDs.contains(cell.id) {
                            editingMarkdownCellIDs.remove(cell.id)
                        } else {
                            editingMarkdownCellIDs.insert(cell.id)
                        }
                    } label: {
                        Image(systemName: isMarkdownPreview ? "pencil" : "eye")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                }

                if cell.kind == .code {
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        startNotebookCellRun(cellID: cell.id)
                    } label: {
                        HStack(spacing: 4) {
                            if isRunningThis {
                                ProgressView().scaleEffect(0.65)
                            } else {
                                Image(systemName: "play.fill")
                            }
                            Text(preferences.tr("Chạy", "Run"))
                        }
                    }
                    .disabled(isExecutingNotebook)
                }

                Button {
                    if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                        moveCell(from: resolvedIdx, offset: -1)
                    }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11))
                }
                .disabled((currentIndex ?? 0) == 0 || isExecutingNotebook)
                .buttonStyle(.borderless)

                Button {
                    if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                        moveCell(from: resolvedIdx, offset: 1)
                    }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11))
                }
                .disabled((currentIndex ?? document.cells.count) >= document.cells.count - 1 || isExecutingNotebook)
                .buttonStyle(.borderless)

                Button(role: .destructive) {
                    if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                        deleteCell(at: resolvedIdx)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundColor(.red)
                }
                .disabled(isExecutingNotebook)
                .buttonStyle(.borderless)
            }

            if isMarkdownPreview {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cell.source.isEmpty ? preferences.tr("(Ô Markdown trống — bấm biểu tượng bút để sửa)", "(Empty Markdown cell — tap pencil to edit)") : cell.source)
                        .font(.system(size: 13))
                        .foregroundColor(cell.source.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
                .onTapGesture {
                    editingMarkdownCellIDs.insert(cell.id)
                }
            } else {
                TextEditor(text: sourceBinding)
                    .font(.system(size: 12.5, design: cell.kind == .code ? .monospaced : .default))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(minHeight: cell.kind == .code ? 76 : 60, maxHeight: 200)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                    )
            }

            if cell.kind == .code && !cell.outputs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(preferences.tr("Kết quả đầu ra", "Cell Output"))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = cell.outputs.joined(separator: "\n")
                            statusBanner = preferences.tr("Đã chép kết quả ô code.", "Copied cell output.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)

                        Button {
                            if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                                document.cells[resolvedIdx].outputs = []
                                hasUnsavedChanges = true
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }

                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(cell.outputs.joined(separator: "\n"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(7)
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(11)
    }

    private func bootstrapNotebooks() {
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        refreshNotebookList()
        if let initial = initialRelativePath,
           !initial.isEmpty,
           notebookFiles.contains(initial) {
            loadNotebook(relativePath: initial)
        } else if let active = workspace.activeTab,
                  active.fileURL.pathExtension.lowercased() == "ipynb",
                  let rel = workspace.relativePathIfInsideRoot(active.fileURL),
                  notebookFiles.contains(rel) {
            loadNotebook(relativePath: rel)
        } else if let first = notebookFiles.first, selectedRelativePath.isEmpty {
            loadNotebook(relativePath: first)
        }
    }

    private func refreshNotebookList() {
        notebookFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: false)
            .filter { $0.lowercased().hasSuffix(".ipynb") }
    }

    private func loadNotebook(relativePath: String) {
        guard !isExecutingNotebook else { return }
        guard let resolved = InspectorFileSecurity.resolveExistingSafeFile(relativePath: relativePath, workspace: workspace),
              let read = InspectorFileSecurity.readBoundedData(at: resolved.url, maxBytes: 4 * 1024 * 1024) else {
            errorBanner = preferences.tr("Không thể đọc file notebook.", "Could not read notebook file.")
            return
        }
        do {
            let parsed = try JupyterNotebookCore.parse(data: read.data)
            capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
            selectedRelativePath = resolved.relativePath
            document = parsed
            let maxCount = parsed.cells.compactMap(\.executionCount).max() ?? 0
            nextExecutionCount = maxCount + 1
            hasUnsavedChanges = false
            errorBanner = nil
            statusBanner = preferences.tr("Đã mở \(resolved.relativePath) (\(parsed.cells.count) ô)", "Loaded \(resolved.relativePath) (\(parsed.cells.count) cells)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func createSampleNotebook() {
        guard !isExecutingNotebook else { return }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
            return
        }
        let sample = JupyterNotebookDocument(
            languageName: "python",
            cells: [
                NotebookCell(
                    id: "intro-md",
                    kind: .markdown,
                    source: "# 3012 Notebook Studio\n\nEdit Markdown & Code cells, run Python (SSH / Cloud) or switch kernel to JavaScript (Local QuickJS), and save valid nbformat 4 `.ipynb`."
                ),
                NotebookCell(
                    id: "sample-code-1",
                    kind: .code,
                    source: "nums = [1, 2, 3, 4, 5]\nprint('Squares:', [n * n for n in nums])\nprint('Sum:', sum(nums))"
                )
            ]
        )

        let relPath = InspectorFileSecurity.uniqueExportRelativePath(
            stem: "notebook_demo",
            suffix: "",
            ext: "ipynb",
            directory: "",
            workspaceRoot: workspace.rootURL
        )
        guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: relPath, workspace: workspace) else {
            errorBanner = preferences.tr("Không thể tạo đường dẫn an toàn cho notebook mẫu.", "Could not resolve safe path for sample notebook.")
            return
        }

        do {
            let data = try JupyterNotebookCore.serialize(sample)
            guard let jsonText = String(data: data, encoding: .utf8) else {
                throw JupyterNotebookError.invalidJSON
            }
            try TextFileTransaction.write(jsonText, to: resolved.url)
            capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: resolved.relativePath, content: jsonText))
            }
            workspace.reloadTree()
            workspace.onFileSavedOrChanged?()
            refreshNotebookList()
            selectedRelativePath = resolved.relativePath
            document = sample
            nextExecutionCount = 1
            hasUnsavedChanges = false
            errorBanner = nil
            statusBanner = preferences.tr("Đã tạo \(resolved.relativePath)", "Created \(resolved.relativePath)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func appendCell(kind: NotebookCellKind) {
        guard !isExecutingNotebook else { return }
        let newCell = NotebookCell(
            id: "cell-\(UUID().uuidString.prefix(8))",
            kind: kind,
            source: kind == .markdown ? "## Section Notes" : ""
        )
        document.cells.append(newCell)
        if kind == .markdown {
            editingMarkdownCellIDs.insert(newCell.id)
        }
        hasUnsavedChanges = true
    }

    private func moveCell(from index: Int, offset: Int) {
        guard !isExecutingNotebook else { return }
        let dest = index + offset
        guard document.cells.indices.contains(index), document.cells.indices.contains(dest) else { return }
        document.cells.swapAt(index, dest)
        hasUnsavedChanges = true
    }

    private func deleteCell(at index: Int) {
        guard !isExecutingNotebook else { return }
        guard document.cells.indices.contains(index) else { return }
        let removed = document.cells.remove(at: index)
        editingMarkdownCellIDs.remove(removed.id)
        hasUnsavedChanges = true
    }

    private func startNotebookRunAll() {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !isExecutingNotebook else { return }
        notebookRunTask?.cancel()
        notebookRunTask = Task { @MainActor in
            await runAllCodeCells()
            notebookRunTask = nil
        }
    }

    private func startNotebookCellRun(cellID: String) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !isExecutingNotebook else { return }
        notebookRunTask?.cancel()
        notebookRunTask = Task { @MainActor in
            await runCodeCell(cellID: cellID)
            notebookRunTask = nil
        }
    }

    @MainActor
    private func runAllCodeCells() async {
        guard !BiometricVaultService.shared.isLocked, !Task.isCancelled else { return }
        guard !isExecutingNotebook else { return }
        let capturedRoot = capturedWorkspaceRoot.isEmpty
            ? WorkspaceManager.canonicalPath(workspace.rootURL)
            : capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard !capturedPath.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            return
        }

        isRunningAll = true
        defer { isRunningAll = false }
        let codeCellIDs = document.cells.filter { $0.kind == .code }.map(\.id)
        for cellID in codeCellIDs {
            guard !Task.isCancelled,
                  !BiometricVaultService.shared.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  selectedRelativePath == capturedPath else {
                break
            }
            await runCodeCell(cellID: cellID)
        }
    }

    @MainActor
    private func runCodeCell(cellID: String) async {
        guard !BiometricVaultService.shared.isLocked, !Task.isCancelled else { return }
        guard runningCellID == nil else { return }
        let capturedRoot = capturedWorkspaceRoot.isEmpty
            ? WorkspaceManager.canonicalPath(workspace.rootURL)
            : capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard !capturedPath.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              let startIdx = document.cells.firstIndex(where: { $0.id == cellID }) else {
            return
        }

        let cell = document.cells[startIdx]
        guard cell.kind == .code else { return }
        let trimmed = cell.source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            document.cells[startIdx].outputs = ["(Empty cell)"]
            return
        }

        runningCellID = cell.id
        defer { runningCellID = nil }

        let langLower = document.languageName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isJavaScript = (langLower == "javascript" || langLower == "js" || langLower == "typescript" || langLower == "ts")
        let targetLanguage: CodeLanguage = isJavaScript ? .javascript : .python
        let virtualFileName = isJavaScript ? "notebook_cell.js" : "notebook_cell.py"

        let result = await runner.executeCodeSnapshot(
            code: cell.source,
            language: targetLanguage,
            fileName: virtualFileName,
            stdin: "",
            sshService: isJavaScript ? nil : sshService,
            projectRoot: nil,
            entryPath: nil,
            bypassCache: true
        )

        guard !Task.isCancelled,
              !BiometricVaultService.shared.isLocked,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              selectedRelativePath == capturedPath,
              let currentIdx = document.cells.firstIndex(where: { $0.id == cell.id }) else {
            return
        }
        document.cells[currentIdx].executionCount = nextExecutionCount
        nextExecutionCount += 1
        let footer = "[\(result.backend) • \(result.durationMs) ms]"
        document.cells[currentIdx].outputs = [result.output, footer]
        hasUnsavedChanges = true
    }

    private func saveNotebook() {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !selectedRelativePath.isEmpty, !isExecutingNotebook else { return }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lưu lại sau.", "A checkpoint operation is in progress; please wait before saving.")
            return
        }
        guard !capturedWorkspaceRoot.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedWorkspaceRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Mở lại Notebook Studio để tránh ghi nhầm project.", "Workspace changed. Reopen Notebook Studio before saving.")
            return
        }
        guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: selectedRelativePath, workspace: workspace) else {
            errorBanner = preferences.tr("Đường dẫn notebook không hợp lệ hoặc nhạy cảm.", "Blocked unsafe or sensitive notebook path.")
            return
        }

        let savedCanon = WorkspaceManager.canonicalPath(resolved.url)
        if let existingTab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }),
           (existingTab.isReadOnlyLargeFile || existingTab.requiresDiskReview) {
            errorBanner = preferences.tr(
                "Không thể ghi đè file đang mở ở chế độ chỉ đọc hoặc chờ duyệt xung đột.",
                "Cannot overwrite a notebook open in read-only large-file or disk-review mode."
            )
            return
        }

        do {
            workspace.cancelPendingAutoSaves()
            let data = try JupyterNotebookCore.serialize(document)
            guard let jsonText = String(data: data, encoding: .utf8) else {
                throw JupyterNotebookError.invalidJSON
            }
            try TextFileTransaction.write(jsonText, to: resolved.url)
            if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }) {
                let utf16Length = (jsonText as NSString).length
                workspace.openTabs[tabIdx].content = jsonText
                workspace.openTabs[tabIdx].savedContent = jsonText
                workspace.openTabs[tabIdx].isRecoveredDraft = false
                workspace.openTabs[tabIdx].requiresDiskReview = false
                workspace.openTabs[tabIdx].selectedRangeLocation = min(workspace.openTabs[tabIdx].selectedRangeLocation, utf16Length)
                workspace.openTabs[tabIdx].selectedRangeLength = 0
            }
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: resolved.relativePath, content: jsonText))
            }
            workspace.reloadTree()
            workspace.onFileSavedOrChanged?()
            hasUnsavedChanges = false
            errorBanner = nil
            statusBanner = preferences.tr("Đã lưu nbformat 4: \(resolved.relativePath)", "Saved nbformat 4: \(resolved.relativePath)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }
}

// MARK: - Sandboxed SVG Renderer & Snapshotter (JS Disabled)

@MainActor
private final class SVGWebViewSnapshotBox: ObservableObject {
    weak var webView: WKWebView?

    func capturePNG(completion: @escaping @MainActor (UIImage?) -> Void) {
        guard let webView else {
            completion(nil)
            return
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(max(webView.bounds.width, 320)))
        webView.takeSnapshot(with: config) { image, _ in
            Task { @MainActor in
                completion(image)
            }
        }
    }
}

private struct SandboxedSVGPreviewView: UIViewRepresentable {
    let svgMarkup: String
    let isDark: Bool
    let snapshotBox: SVGWebViewSnapshotBox

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        snapshotBox.webView = webView
        let html = Self.wrapSVG(svgMarkup, isDark: isDark)
        context.coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.navigationDelegate = context.coordinator
        snapshotBox.webView = webView
        let html = Self.wrapSVG(svgMarkup, isDark: isDark)
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let urlString = navigationAction.request.url?.absoluteString
            if navigationAction.navigationType == .other
                && (urlString == nil || urlString == "about:blank") {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }

    private static func wrapSVG(_ svg: String, isDark: Bool) -> String {
        let bgA = isDark ? "#1e293b" : "#f1f5f9"
        let bgB = isDark ? "#0f172a" : "#e2e8f0"
        let svgBase64 = Data(svg.utf8).base64EncodedString()
        return """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none'; form-action 'none'; base-uri 'none';" />
          <style>
            html, body {
              margin: 0;
              padding: 12px;
              width: 100%;
              height: 100%;
              box-sizing: border-box;
              display: flex;
              align-items: center;
              justify-content: center;
              background-color: \(bgA);
              background-image: linear-gradient(45deg, \(bgB) 25%, transparent 25%),
                linear-gradient(-45deg, \(bgB) 25%, transparent 25%),
                linear-gradient(45deg, transparent 75%, \(bgB) 75%),
                linear-gradient(-45deg, transparent 75%, \(bgB) 75%);
              background-size: 20px 20px;
              background-position: 0 0, 0 10px, 10px -10px, -10px 0;
            }
            img {
              max-width: 100%;
              max-height: 100%;
              width: auto;
              height: auto;
              object-fit: contain;
            }
          </style>
        </head>
        <body><img src="data:image/svg+xml;base64,\(svgBase64)" alt="SVG Preview" /></body>
        </html>
        """
    }
}

// MARK: - #14 Hex Dump & Image / SVG Asset Studio Sheet

public struct HexAndAssetStudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    public let initialRelativePath: String?

    private enum FileFilter: Int, CaseIterable {
        case all = 0
        case assets = 1
        case binary = 2
    }

    @State private var allFiles: [String] = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var filter: FileFilter = .all
    @State private var selectedRelativePath: String = ""
    @State private var loadedData: Data = Data()
    @State private var totalFileBytes: Int = 0
    @State private var cachedMagicSignature: String = "Empty"
    @State private var cachedPrintablePercent: Int = 0
    @State private var hexRows: [HexDumpRow] = []
    @State private var hexTruncated: Bool = false
    @State private var hexQuery: String = ""
    @State private var loadedImage: UIImage? = nil
    @State private var cachedJPEGBytes: Int? = nil
    @State private var isEstimatingJPEG: Bool = false
    @State private var isExportingAsset: Bool = false
    @State private var jpegEstimateTask: Task<Void, Never>? = nil
    @State private var assetExportTask: Task<Void, Never>? = nil
    @State private var svgMarkup: String = ""
    @State private var imageZoom: CGFloat = 1.0
    @State private var baseImageZoom: CGFloat = 1.0
    @State private var jpegQuality: Double = 0.82
    @State private var forceHexMode: Bool = false
    @State private var statusBanner: String? = nil
    @State private var errorBanner: String? = nil
    @StateObject private var svgSnapshotBox = SVGWebViewSnapshotBox()

    public init(
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        initialRelativePath: String? = nil
    ) {
        self.workspace = workspace
        self.preferences = preferences
        self.initialRelativePath = initialRelativePath
    }

    private var filteredFiles: [String] {
        switch filter {
        case .all:
            return allFiles
        case .assets:
            return allFiles.filter { path in
                let ext = (path as NSString).pathExtension.lowercased()
                return InspectorFileSecurity.rasterImageExtensions.contains(ext) || ext == "svg"
            }
        case .binary:
            return allFiles.filter { path in
                let ext = (path as NSString).pathExtension.lowercased()
                return InspectorFileSecurity.binaryExtensions.contains(ext)
            }
        }
    }

    private var selectedExtension: String {
        (selectedRelativePath as NSString).pathExtension.lowercased()
    }

    private var isRasterImage: Bool {
        InspectorFileSecurity.rasterImageExtensions.contains(selectedExtension) && loadedImage != nil
    }

    private var isSVGAsset: Bool {
        selectedExtension == "svg" && !svgMarkup.isEmpty
    }

    private var filteredHexRows: [HexDumpRow] {
        let q = hexQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return hexRows }
        return hexRows.filter { row in
            row.offsetHex.lowercased().contains(q)
                || row.hexBytes.lowercased().contains(q)
                || row.asciiPreview.lowercased().contains(q)
        }
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                assetTopBar

                if let banner = statusBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.system(size: 12))
                        Text(banner)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(2)
                        Spacer()
                        Button { statusBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.12))
                }

                if let err = errorBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.system(size: 12))
                        Text(err)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.red)
                            .lineLimit(2)
                        Spacer()
                        Button { errorBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.12))
                }

                Divider()

                if selectedRelativePath.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "photo")
                            .font(.system(size: 36))
                            .foregroundColor(.secondary)
                        Text(preferences.tr("Chọn file ảnh, SVG hoặc nhị phân để kiểm tra.", "Select any image, SVG, or binary file to inspect."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else if isRasterImage && !forceHexMode, let image = loadedImage {
                    rasterImageInspector(image: image)
                } else if isSVGAsset && !forceHexMode {
                    svgInspector(palette: palette)
                } else {
                    hexDumpInspector(palette: palette)
                }
            }
            .navigationTitle(preferences.tr("Hex & Asset Studio", "Hex & Asset Studio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapAssetStudio()
            }
            .onDisappear {
                jpegEstimateTask?.cancel()
                jpegEstimateTask = nil
                assetExportTask?.cancel()
                assetExportTask = nil
            }
        }
    }

    private var assetTopBar: some View {
        VStack(spacing: 8) {
            Picker("Filter", selection: $filter) {
                Text(preferences.tr("Tất cả", "All")).tag(FileFilter.all)
                Text(preferences.tr("Ảnh / SVG", "Images / SVG")).tag(FileFilter.assets)
                Text(preferences.tr("Nhị phân", "Binary")).tag(FileFilter.binary)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Menu {
                    if filteredFiles.isEmpty {
                        Text(preferences.tr("Không có file phù hợp", "No matching files"))
                    } else {
                        ForEach(filteredFiles.prefix(100), id: \.self) { path in
                            Button(path) {
                                loadFile(relativePath: path)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: (isRasterImage || isSVGAsset) ? "photo" : "doc.text")
                            .foregroundColor(.accentColor)
                        Text(selectedRelativePath.isEmpty
                             ? preferences.tr("Chọn file trong workspace...", "Pick workspace file...")
                             : selectedRelativePath)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }

                Spacer()

                if isRasterImage || isSVGAsset {
                    IDEPillButton(prominence: .secondary, tint: .purple) {
                        forceHexMode.toggle()
                    } label: {
                        Text(forceHexMode ? preferences.tr("Xem Ảnh", "Preview") : "Hex")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private func rasterImageInspector(image: UIImage) -> some View {
        let pixelW = Int(image.size.width * image.scale)
        let pixelH = Int(image.size.height * image.scale)
        let jpegBytes = cachedJPEGBytes ?? 0

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    statBadge(title: preferences.tr("Độ phân giải", "Resolution"), value: "\(pixelW) × \(pixelH) px")
                    statBadge(title: preferences.tr("Dung lượng", "File Size"), value: InspectorFileSecurity.humanReadableByteCount(totalFileBytes))
                    statBadge(title: preferences.tr("Định dạng", "Format"), value: selectedExtension.uppercased())
                }

                HStack(spacing: 8) {
                    Button {
                        imageZoom = max(0.5, imageZoom - 0.25)
                        baseImageZoom = imageZoom
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)

                    Text("\(Int(round(imageZoom * 100)))%")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .frame(minWidth: 44)

                    Button {
                        imageZoom = min(4.0, imageZoom + 0.25)
                        baseImageZoom = imageZoom
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)

                    Button("100%") {
                        imageZoom = 1.0
                        baseImageZoom = 1.0
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        UIPasteboard.general.image = image
                        statusBanner = preferences.tr("Đã chép ảnh vào Clipboard.", "Copied image to Clipboard.")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                            Text(preferences.tr("Chép", "Copy"))
                        }
                    }
                }

                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            width: max(220, min(image.size.width, 360)) * imageZoom,
                            height: max(180, min(image.size.height, 300)) * imageZoom
                        )
                        .padding(12)
                }
                .frame(height: 280)
                .frame(maxWidth: .infinity)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            imageZoom = max(0.5, min(4.0, baseImageZoom * scale))
                        }
                        .onEnded { _ in
                            baseImageZoom = imageZoom
                        }
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text(preferences.tr("Xuất lại & Nén Ảnh", "Re-Export & Compress"))
                        .font(.system(size: 13, weight: .bold))

                    HStack {
                        Text(preferences.tr("Chất lượng JPEG: \(Int(round(jpegQuality * 100)))%", "JPEG Quality: \(Int(round(jpegQuality * 100)))%"))
                            .font(.system(size: 11.5, design: .monospaced))
                        Spacer()
                        if isEstimatingJPEG {
                            ProgressView()
                                .scaleEffect(0.65)
                        } else {
                            Text("≈ \(InspectorFileSecurity.humanReadableByteCount(jpegBytes))")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }

                    Slider(value: $jpegQuality, in: 0.30...0.95, step: 0.05)
                        .onChange(of: jpegQuality) { _ in
                            recomputeJPEGByteEstimate(debounced: true)
                        }

                    HStack(spacing: 10) {
                        IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                            exportRasterImage(image: image, asJPEG: true)
                        } label: {
                            Label(preferences.tr("Xuất JPEG nén", "Export Compressed JPEG"), systemImage: "square.and.arrow.down")
                        }
                        .disabled(isExportingAsset)

                        IDEActionButton(prominence: .secondary, tint: .green, compact: true) {
                            exportRasterImage(image: image, asJPEG: false)
                        } label: {
                            Label(preferences.tr("Xuất PNG", "Export PNG"), systemImage: "square.and.arrow.down")
                        }
                        .disabled(isExportingAsset)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func svgInspector(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    statBadge(title: preferences.tr("Định dạng", "Format"), value: "SVG Vector")
                    statBadge(title: preferences.tr("Dung lượng", "File Size"), value: InspectorFileSecurity.humanReadableByteCount(totalFileBytes))
                    statBadge(title: "JS Sandbox", value: "OFF")
                }

                SandboxedSVGPreviewView(
                    svgMarkup: svgMarkup,
                    isDark: palette.isDark,
                    snapshotBox: svgSnapshotBox
                )
                .frame(height: 260)
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                HStack(spacing: 10) {
                    IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                        rasterizeSVGToPNG()
                    } label: {
                        Label(preferences.tr("Kết xuất SVG → PNG", "Rasterize SVG → PNG"), systemImage: "photo")
                    }
                    .disabled(isExportingAsset)

                    IDEActionButton(prominence: .secondary, tint: .purple, compact: true) {
                        UIPasteboard.general.string = svgMarkup
                        statusBanner = preferences.tr("Đã chép mã nguồn SVG.", "Copied SVG source.")
                    } label: {
                        Label(preferences.tr("Chép SVG", "Copy SVG"), systemImage: "doc.on.doc")
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(preferences.tr("Mã nguồn SVG (rút gọn)", "SVG Source Preview"))
                        .font(.system(size: 12, weight: .bold))
                    ScrollView {
                        Text(String(svgMarkup.prefix(4000)))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(8)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func hexDumpInspector(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    statBadge(title: preferences.tr("Kích thước", "Size"), value: InspectorFileSecurity.humanReadableByteCount(totalFileBytes))
                    statBadge(title: "Magic", value: cachedMagicSignature)
                    statBadge(title: "ASCII", value: "\(cachedPrintablePercent)%")
                }

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                            .font(.system(size: 12))
                        TextField(preferences.tr("Lọc offset (00000010), hex (4d 5a) hoặc ASCII...", "Filter offset (00000010), hex (4d 5a) or ASCII..."), text: $hexQuery)
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !hexQuery.isEmpty {
                            Button { hexQuery = "" } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)

                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        let dump = filteredHexRows.prefix(256).map(\.formattedLine).joined(separator: "\n")
                        UIPasteboard.general.string = dump
                        statusBanner = preferences.tr("Đã chép \(min(filteredHexRows.count, 256)) dòng Hex.", "Copied \(min(filteredHexRows.count, 256)) hex rows.")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                            Text("Copy")
                        }
                    }
                }

                if hexTruncated || totalFileBytes > loadedData.count {
                    Text(preferences.tr(
                        "Hiển thị 16 KiB đầu tiên trong tổng số \(InspectorFileSecurity.humanReadableByteCount(totalFileBytes)) để bảo vệ RAM.",
                        "Showing first 16 KiB of \(InspectorFileSecurity.humanReadableByteCount(totalFileBytes)) to protect memory."
                    ))
                    .font(.system(size: 10.5))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(filteredHexRows) { row in
                        HStack(spacing: 10) {
                            Text(row.offsetHex)
                                .foregroundColor(Color(hex: palette.accent))
                            Text(row.hexBytes)
                                .foregroundColor(Color(hex: palette.foreground))
                            Text("|\(row.asciiPreview)|")
                                .foregroundColor(Color(hex: palette.string))
                        }
                        .font(.system(size: 11, design: .monospaced))
                    }
                }
                .padding(10)
            }
            .background(Color(hex: palette.editorBackground))
        }
    }

    private func statBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(8)
    }

    private func bootstrapAssetStudio() {
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        allFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: true)
        if let initial = initialRelativePath,
           !initial.isEmpty {
            loadFile(relativePath: initial)
            return
        }
        if let active = workspace.activeTab,
           let rel = workspace.relativePathIfInsideRoot(active.fileURL),
           allFiles.contains(rel) {
            loadFile(relativePath: rel)
        } else if let first = allFiles.first {
            loadFile(relativePath: first)
        }
    }

    private func loadFile(relativePath: String) {
        guard let resolved = InspectorFileSecurity.resolveExistingSafeFile(relativePath: relativePath, workspace: workspace) else {
            errorBanner = preferences.tr("Không thể mở file (ngoài workspace hoặc file nhạy cảm).", "Blocked: file is outside workspace root or sensitive.")
            return
        }

        let ext = resolved.url.pathExtension.lowercased()
        let readCap = (InspectorFileSecurity.rasterImageExtensions.contains(ext) || ext == "svg")
            ? (12 * 1024 * 1024)
            : (64 * 1024)

        guard let read = InspectorFileSecurity.readBoundedData(at: resolved.url, maxBytes: readCap) else {
            errorBanner = preferences.tr("Không thể đọc dữ liệu file \(resolved.relativePath).", "Could not read file data for \(resolved.relativePath).")
            return
        }

        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        selectedRelativePath = resolved.relativePath
        loadedData = read.data
        totalFileBytes = read.totalBytes
        forceHexMode = false
        imageZoom = 1.0
        baseImageZoom = 1.0
        errorBanner = nil

        let previewData = read.data.count > 16384 ? Data(read.data.prefix(16384)) : read.data
        cachedMagicSignature = InspectorFileSecurity.detectMagicSignature(in: previewData)
        let printableCount = previewData.reduce(0) { count, byte in
            (byte >= 0x20 && byte <= 0x7E) ? (count + 1) : count
        }
        cachedPrintablePercent = previewData.isEmpty
            ? 0
            : Int(round(Double(printableCount) * 100.0 / Double(previewData.count)))

        let formatted = HexDumpCore.format(data: read.data, maxBytes: 16384)
        hexRows = formatted.rows
        hexTruncated = formatted.truncated || read.totalBytes > 16384

        if InspectorFileSecurity.rasterImageExtensions.contains(ext) {
            loadedImage = UIImage(data: read.data)
            svgMarkup = ""
            recomputeJPEGByteEstimate(debounced: false)
        } else if ext == "svg" {
            jpegEstimateTask?.cancel()
            jpegEstimateTask = nil
            isEstimatingJPEG = false
            loadedImage = nil
            cachedJPEGBytes = nil
            svgMarkup = String(data: read.data, encoding: .utf8) ?? ""
        } else {
            jpegEstimateTask?.cancel()
            jpegEstimateTask = nil
            isEstimatingJPEG = false
            loadedImage = nil
            cachedJPEGBytes = nil
            svgMarkup = ""
        }
    }

    private func recomputeJPEGByteEstimate(debounced: Bool = false) {
        jpegEstimateTask?.cancel()
        jpegEstimateTask = nil

        guard let image = loadedImage else {
            cachedJPEGBytes = nil
            isEstimatingJPEG = false
            return
        }

        let targetPath = selectedRelativePath
        let quality = CGFloat(jpegQuality)
        let cgImage = image.cgImage
        let scale = image.scale
        let orientation = image.imageOrientation
        let fallbackData = loadedData
        isEstimatingJPEG = true

        jpegEstimateTask = Task { @MainActor in
            if debounced {
                try? await Task.sleep(nanoseconds: 70_000_000)
            }
            guard !Task.isCancelled else { return }

            let byteCount: Int? = await Task.detached(priority: .utility) { () -> Int? in
                guard !Task.isCancelled else { return nil }
                let img: UIImage?
                if let cgImage {
                    img = UIImage(cgImage: cgImage, scale: scale, orientation: orientation)
                } else {
                    img = UIImage(data: fallbackData)
                }
                return img?.jpegData(compressionQuality: quality)?.count
            }.value

            guard !Task.isCancelled, selectedRelativePath == targetPath else { return }
            cachedJPEGBytes = byteCount
            isEstimatingJPEG = false
        }
    }

    private func exportRasterImage(image: UIImage, asJPEG: Bool) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !selectedRelativePath.isEmpty, !isExportingAsset else { return }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
            return
        }
        let capturedRoot = capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard !capturedRoot.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Mở lại Asset Studio trước khi xuất.", "Workspace changed. Reopen Asset Studio before exporting.")
            return
        }

        let quality = CGFloat(jpegQuality)
        let cgImage = image.cgImage
        let scale = image.scale
        let orientation = image.imageOrientation
        let fallbackData = loadedData
        isExportingAsset = true
        assetExportTask?.cancel()

        assetExportTask = Task { @MainActor in
            defer {
                isExportingAsset = false
                assetExportTask = nil
            }
            let outData: Data? = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                let img: UIImage?
                if let cgImage {
                    img = UIImage(cgImage: cgImage, scale: scale, orientation: orientation)
                } else {
                    img = UIImage(data: fallbackData)
                }
                guard let img else { return nil }
                return asJPEG
                    ? img.jpegData(compressionQuality: quality)
                    : img.pngData()
            }.value

            guard !Task.isCancelled, !BiometricVaultService.shared.isLocked else { return }
            guard !workspace.isApplyingAgentCheckpoint else {
                errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  selectedRelativePath == capturedPath else {
                errorBanner = preferences.tr("Workspace hoặc file đã thay đổi trong lúc xuất ảnh.", "Workspace or selected file changed while exporting image.")
                return
            }
            guard let data = outData else {
                errorBanner = preferences.tr("Không thể mã hóa ảnh.", "Could not encode image.")
                return
            }

            let nsPath = capturedPath as NSString
            let dir = nsPath.deletingLastPathComponent
            let stem = (nsPath.lastPathComponent as NSString).deletingPathExtension
            let outRel = InspectorFileSecurity.uniqueExportRelativePath(
                stem: stem,
                suffix: asJPEG ? "_compressed" : "_export",
                ext: asJPEG ? "jpg" : "png",
                directory: dir,
                workspaceRoot: workspace.rootURL
            )

            guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: outRel, workspace: workspace) else {
                errorBanner = preferences.tr("Đường dẫn xuất không hợp lệ.", "Rejected unsafe export path.")
                return
            }

            do {
                try FileManager.default.createDirectory(at: resolved.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: resolved.url, options: .atomic)
                workspace.reloadTree()
                allFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: true)
                errorBanner = nil
                statusBanner = preferences.tr(
                    "Đã xuất \(resolved.relativePath) (\(InspectorFileSecurity.humanReadableByteCount(data.count)))",
                    "Exported \(resolved.relativePath) (\(InspectorFileSecurity.humanReadableByteCount(data.count)))"
                )
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }

    private func rasterizeSVGToPNG() {
        guard !BiometricVaultService.shared.isLocked,
              !isExportingAsset,
              !workspace.isApplyingAgentCheckpoint else {
            if !BiometricVaultService.shared.isLocked && workspace.isApplyingAgentCheckpoint {
                errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
            }
            return
        }
        guard !selectedRelativePath.isEmpty else { return }
        let capturedRoot = capturedWorkspaceRoot.isEmpty
            ? WorkspaceManager.canonicalPath(workspace.rootURL)
            : capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Mở lại Asset Studio trước khi kết xuất.", "Workspace changed. Reopen Asset Studio before rasterizing.")
            return
        }

        isExportingAsset = true
        svgSnapshotBox.capturePNG { image in
            defer { isExportingAsset = false }
            guard !BiometricVaultService.shared.isLocked else { return }
            guard !workspace.isApplyingAgentCheckpoint else {
                errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  selectedRelativePath == capturedPath else {
                errorBanner = preferences.tr("File hoặc workspace đã thay đổi trong lúc kết xuất SVG.", "Workspace or selected file changed while rasterizing SVG.")
                return
            }
            guard let image, let pngData = image.pngData() else {
                errorBanner = preferences.tr("Chưa thể kết xuất SVG sang PNG.", "Could not rasterize SVG to PNG.")
                return
            }

            let nsPath = capturedPath as NSString
            let dir = nsPath.deletingLastPathComponent
            let stem = (nsPath.lastPathComponent as NSString).deletingPathExtension
            let outRel = InspectorFileSecurity.uniqueExportRelativePath(
                stem: stem,
                suffix: "_raster",
                ext: "png",
                directory: dir,
                workspaceRoot: workspace.rootURL
            )

            guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: outRel, workspace: workspace) else {
                errorBanner = preferences.tr("Đường dẫn PNG không hợp lệ.", "Rejected unsafe PNG output path.")
                return
            }

            do {
                try FileManager.default.createDirectory(at: resolved.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try pngData.write(to: resolved.url, options: .atomic)
                workspace.reloadTree()
                allFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: true)
                errorBanner = nil
                statusBanner = preferences.tr(
                    "Đã kết xuất SVG → \(resolved.relativePath) (\(InspectorFileSecurity.humanReadableByteCount(pngData.count)))",
                    "Rasterized SVG → \(resolved.relativePath) (\(InspectorFileSecurity.humanReadableByteCount(pngData.count)))"
                )
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }
}
