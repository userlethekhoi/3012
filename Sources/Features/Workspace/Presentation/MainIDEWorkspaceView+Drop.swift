import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    func importFolderHere(_ result:Result<URL,Error>) {
        defer { folderPickerTarget = nil }
        guard let parent = folderPickerTarget, !vaultService.isLocked, rootDropImportTask == nil,
              workspace.projectEpoch == folderPickerEpoch, !workspace.isApplyingAgentCheckpoint else { return }
        guard case .success(let source) = result else { return }
        let epoch = workspace.projectEpoch
        let root = workspace.rootURL
        let scoped = source.startAccessingSecurityScopedResource()
        rootDropRunID &+= 1
        let ticket = rootDropRunID
        rootDropImportTask = Task { @MainActor in
            defer {
                if scoped { source.stopAccessingSecurityScopedResource() }
                if ticket == rootDropRunID { rootDropImportTask = nil }
            }
            do {
                let stage = try await Task.detached(priority:.userInitiated) {
                    try ProjectImport.stage([source],folderOnly:true)
                }.value
                defer { Task.detached { try? FileManager.default.removeItem(at:stage) } }
                guard await workspace.awaitBaseline(epoch), ticket == rootDropRunID, !Task.isCancelled,
                      !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint, workspace.rootURL == root else { return }
                let path = try ProjectImport.availablePath(source.lastPathComponent,parent:parent,root:root,folder:true)
                let target = try ProjectFileCatalog.resolve(path,root:root)
                try TextFileTransaction.moveWithoutReplacing(from:stage.appendingPathComponent(source.lastPathComponent),to:target)
                workspace.reloadTree()
                workspace.onFileSavedOrChanged?()
                showRootDropToast("✓ " + path)
            } catch {
                if !vaultService.isLocked, ticket == rootDropRunID, workspace.projectEpoch == epoch {
                    showRootDropToast(error.localizedDescription)
                }
            }
        }
    }

    func handleRootFileDrop(_ providers: [NSItemProvider], destination: String? = nil) -> Bool {
        guard !vaultService.isLocked,
              rootDropImportTask == nil,
              !workspace.isApplyingAgentCheckpoint,
              !providers.isEmpty else {
            return false
        }
        let offers = providers.prefix(WorkspaceDropImportPolicy.maxBatchDropFiles).map(DropOffer.init)
        let epoch = workspace.projectEpoch
        rootDropRunID &+= 1
        let runID = rootDropRunID
        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        rootDropImportTask = Task { @MainActor () -> Void in
            defer {
                if rootDropRunID == runID {
                    rootDropImportTask = nil
                }
            }
            let outcome = await WorkspaceFileDropImporter.importPreparedProviders(
                providers, offers:offers,
                into: workspace,
                projectAgent: projectAgent,
                targetSubfolder: destination,
                canImport: { !vaultService.isLocked && rootDropRunID == runID && workspace.projectEpoch == epoch }
            )
            guard !Task.isCancelled,
                  rootDropRunID == runID, workspace.projectEpoch == epoch,
                  !vaultService.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else { return }
            if !outcome.importedPaths.isEmpty {
                let count = outcome.importedPaths.count
                let first = outcome.importedPaths[0]
                if count == 1, (first.lowercased().hasSuffix(".3105") || !WorkspaceManager.isArchiveOrBinaryExtension((first as NSString).pathExtension.lowercased())),
                   let target = try? ProjectFileCatalog.resolve(first, root: workspace.rootURL),
                   (try? ProjectFileCatalog.entry(target,path:first).folder) == false {
                    workspace.statusBannerMessage = nil
                    workspace.openFile(at: target)
                }
                let msg = count == 1
                    ? preferences.tr("Đã nhập tệp kéo thả: \(first)", "Imported dropped file: {0}", values: ["\(first)"])
                    : preferences.tr("Đã nhập \(count) tệp kéo thả vào Workspace", "Imported {0} dropped files into Workspace", values: ["\(count)"])
                showRootDropToast([msg, outcome.skippedReasons.first].compactMap { $0 }.joined(separator: " · "))
            } else if let firstSkip = outcome.skippedReasons.first {
                if offers.count == 1, offers[0].folderOnly, !workspace.isApplyingAgentCheckpoint {
                    folderPickerTarget = destination ?? ""
                    folderPickerEpoch = epoch
                    dropFolderPicker = true
                    showRootDropToast(L10n.tr("Chọn thư mục","Choose folder"))
                    return
                }
                if offers.contains(where: { $0.folderOnly }), destination?.isEmpty == false {
                    showRootDropToast(firstSkip + " · " + L10n.tr("Giữ thư mục đích → Nhập thư mục vào đây","Hold the destination folder → Import folder here"))
                    return
                }
                showRootDropToast(preferences.tr("Bỏ qua kéo thả: \(firstSkip)", "Drop skipped: {0}", values: ["\(firstSkip)"]))
            }
        }
        return true
    }

    private func showRootDropToast(_ message: String) {
        rootDropToastID &+= 1
        let toastID = rootDropToastID
        rootDropToastDismissTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            rootDropStatusToast = message
        }
        rootDropToastDismissTask = Task { @MainActor () -> Void in
            defer {
                if rootDropToastID == toastID {
                    rootDropToastDismissTask = nil
                }
            }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, rootDropToastID == toastID else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                rootDropStatusToast = nil
            }
        }
    }

    @ViewBuilder
    func rootDropFeedbackOverlays(palette: IDEColorPalette) -> some View {
        if let path = rootDropPath, !vaultService.isLocked {
            ProjectDropCurtain(project:workspace.rootURL.lastPathComponent,path:path).zIndex(20)
        } else if rootDropImportTask != nil && !vaultService.isLocked {
            ProgressView(L10n.tr("Đang nhập tệp…","Importing files…"))
                .padding(18).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
                .frame(maxWidth:.infinity,maxHeight:.infinity).allowsHitTesting(false).zIndex(20)
        }

        if let toast = rootDropStatusToast, !vaultService.isLocked {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.accent))
                    Text(toast)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        rootDropToastDismissTask?.cancel()
                        withAnimation(.easeInOut(duration: 0.15)) {
                            rootDropStatusToast = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(hex: palette.headerBackground).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(hex: palette.accent).opacity(0.45), lineWidth: 1)
                )
                .cornerRadius(10)
                .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3)
                .padding(.horizontal, 14)
                .padding(.top, 46)

                Spacer(minLength: 0)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(16)
        }
    }

    @ViewBuilder
    func cloudUpdateAndAnnouncementOverlays(palette: IDEColorPalette) -> some View {
        let isVI = (preferences.appLanguage == .vietnamese)
        if !vaultService.isLocked {
            if aiService.cloudUpdateRequired, let update = aiService.cloudAppUpdate {
                ZStack {
                    Color.black.opacity(0.62)
                        .ignoresSafeArea()
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(Color(hex: palette.accent))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preferences.tr("Cần cập nhật 3012", "Update Required for 3012"))
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(L10n.tr("v\(update.version) • Bản dựng \(update.buildNumber)", "v{0} • Build {1}", values: ["\(update.version)", "\(update.buildNumber)"]))
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            Spacer(minLength: 0)
                        }

                        let changelog = update.localizedChangelog(isVietnamese: isVI)
                        if !changelog.isEmpty {
                            ScrollView {
                                Text(changelog)
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(hex: palette.foreground).opacity(0.9))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 160)
                        }

                        if let actionURL = update.primaryActionURL {
                            Button {
                                guard !vaultService.isLocked else { return }
                                UIApplication.shared.open(actionURL)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.down.to.line")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(preferences.tr("Tải phiên bản mới", "Download Update"))
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color(hex: palette.accent))
                                .foregroundColor(.white)
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: 360)
                    .background(Color(hex: palette.headerBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color(hex: palette.accent).opacity(0.55), lineWidth: 1)
                    )
                    .cornerRadius(14)
                    .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
                    .padding(.horizontal, 24)
                }
                .zIndex(22)
            } else if releaseBanner, let update = aiService.cloudAppUpdate, !showRightAIPanel, !showLeftExplorer, !isFullScreenZenMode {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preferences.tr(
                                "Có bản mới 3012 v\(update.version) (Build \(update.buildNumber))",
                                "3012 v{0} (Build {1}) available", values: ["\(update.version)", "\(update.buildNumber)"]))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)
                            let changelog = update.localizedChangelog(isVietnamese: isVI)
                            if !changelog.isEmpty {
                                Text(changelog)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 4)
                        if let actionURL = update.primaryActionURL {
                            Button {
                                guard !vaultService.isLocked else { return }
                                UIApplication.shared.open(actionURL)
                            } label: {
                                Text(preferences.tr("Tải", "Get"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255))
                                    .foregroundColor(.white)
                                    .cornerRadius(7)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                aiService.dismissOptionalCloudUpdate()
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(hex: palette.headerBackground).opacity(0.97))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .stroke(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255).opacity(0.45), lineWidth: 1)
                    )
                    .cornerRadius(11)
                    .shadow(color: .black.opacity(0.26), radius: 8, x: 0, y: 3)
                    .padding(.horizontal, 14)
                    .padding(.top, rootDropStatusToast == nil ? 46 : 96)

                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(17)
            } else if let notice = aiService.cloudAnnouncement, !showRightAIPanel, !showLeftExplorer, !isFullScreenZenMode {
                let tint: Color = notice.level == "critical"
                    ? .red
                    : (notice.level == "warning"
                        ? .orange
                        : (notice.level == "update"
                            ? Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255)
                            : Color(hex: palette.accent)))
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: notice.level == "critical" ? "exclamationmark.triangle.fill" : (notice.level == "update" ? "arrow.down.circle" : "megaphone"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(Color(hex: palette.foreground))
                                .lineLimit(1)
                            if !notice.body.isEmpty {
                                Text(notice.body)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 4)
                        if let actionURL = notice.primaryActionURL {
                            Button {
                                guard !vaultService.isLocked else { return }
                                UIApplication.shared.open(actionURL)
                            } label: {
                                Text(notice.actionLabel.isEmpty ? preferences.tr("Xem", "Open") : notice.actionLabel)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(tint.opacity(0.18))
                                    .foregroundColor(tint)
                                    .cornerRadius(7)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                aiService.dismissCloudAnnouncement()
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(hex: palette.headerBackground).opacity(0.97))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .stroke(tint.opacity(0.45), lineWidth: 1)
                    )
                    .task(id: notice.id) {
                        guard notice.id.hasPrefix("maintenance-"),
                              let end = Double(notice.id.split(separator: "-").last ?? "") else { return }
                        let seconds = max(0, min(604800, end - Date().timeIntervalSince1970))
                        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                        if !Task.isCancelled && aiService.cloudAnnouncement?.id == notice.id {
                            aiService.dismissCloudAnnouncement()
                        }
                    }
                    .cornerRadius(11)
                    .shadow(color: .black.opacity(0.24), radius: 8, x: 0, y: 3)
                    .padding(.horizontal, 14)
                    .padding(.top, rootDropStatusToast == nil ? 46 : 96)

                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(17)
            }
        }
    }

    @ViewBuilder
    func missingActiveFileSheetFallback(palette: IDEColorPalette, onDismiss: @escaping () -> Void) -> some View {
        CompatibleNavigationContainer {
            VStack(spacing: 14) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Text(preferences.tr("Không có tệp nào đang mở.", "No active file open."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: false, compact: true, action: onDismiss) {
                    Text(preferences.tr("Đóng", "Done"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: palette.editorBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done"), action: onDismiss)
                }
            }
        }
    }
}
