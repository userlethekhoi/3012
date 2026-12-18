import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Actions: Tab 3 Showcase & Changelog (#42)

    func triggerWorkspaceShowcaseScan() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let projectName = workspace.workspaceDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? capturedRoot.lastPathComponent
            : workspace.workspaceDisplayName

        showcaseScanTask?.cancel()
        showcaseScanRunID &+= 1
        let runID = showcaseScanRunID
        isScanningShowcase = true
        errorNotice = nil

        showcaseScanTask = Task { @MainActor in
            defer {
                if showcaseScanRunID == runID {
                    isScanningShowcase = false
                    showcaseScanTask = nil
                }
            }

            let detached = Task.detached(priority: .utility) { () -> (ProjectShowcaseStats, String, Bool) in
                let scan = EcosystemWorkspaceHelper.scanWorkspaceForShowcase(root: capturedRoot, rootCanon: capturedRootCanon)
                let stats = ShowcaseCardCore.analyzeWorkspaceFiles(scan.files, projectName: projectName)
                let mermaid = ShowcaseCardCore.generateMermaidArchitecture(
                    projectName: stats.projectName,
                    relativePaths: scan.files.map(\.relativePath),
                    maxNodes: 24
                )
                return (stats, mermaid, scan.truncated)
            }

            let (stats, mermaid, truncated) = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  showcaseScanRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            showcaseStats = stats
            showcaseMermaid = mermaid
            showcaseTruncated = truncated
            hasScannedShowcase = true
            refreshCachedShowcaseCardImage()
        }
    }

    func refreshCachedShowcaseCardImage() {
        renderedShowcaseImage = ShowcaseCardImageRenderer.renderCardImage(
            stats: showcaseStats,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            accentHex: activeAccentHex
        )
    }

    func copyShowcasePNG() {
        let fresh = ShowcaseCardImageRenderer.renderCardImage(
            stats: showcaseStats,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            accentHex: activeAccentHex
        )
        renderedShowcaseImage = fresh
        if let png = fresh.pngData() {
            UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        } else {
            UIPasteboard.general.image = fresh
        }
        errorNotice = nil
        actionNotice = L10n.tr("Đã sao chép ảnh Showcase PNG 1200×630!", "Copied 1200×630 Showcase PNG to clipboard!")
    }

    func saveShowcasePNGToPhotos() {
        let fresh = ShowcaseCardImageRenderer.renderCardImage(
            stats: showcaseStats,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            accentHex: activeAccentHex
        )
        renderedShowcaseImage = fresh
        guard let pngData = fresh.pngData() else {
            errorNotice = L10n.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    errorNotice = L10n.tr(
                        "Chưa có quyền lưu Ảnh. Hãy cấp quyền trong Cài đặt iOS.",
                        "Photo Library add permission denied in iOS Settings."
                    )
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: pngData, options: nil)
            }) { success, error in
                Task { @MainActor in
                    if success {
                        errorNotice = nil
                        actionNotice = L10n.tr("Đã lưu ảnh Showcase PNG 1200×630 vào Thư viện Ảnh!", "Saved lossless 1200×630 Showcase PNG to Photos!")
                    } else {
                        errorNotice = L10n.tr("Không thể lưu Ảnh: ", "Failed saving to Photos: ") + (error?.localizedDescription ?? "Unknown error")
                    }
                }
            }
        }
    }

    // MARK: - Lifecycle & Shared UI Components

    func handleWorkspaceChanged() {
        marketplaceInstallTask?.cancel()
        marketplaceInstallTask = nil
        marketplaceInstallRunID &+= 1
        isInstallingItem = false
        if case .overwriteMarketplaceFiles = activeAlert {
            activeAlert = nil
        }

        showcaseScanTask?.cancel()
        showcaseScanTask = nil
        showcaseScanRunID &+= 1
        isScanningShowcase = false
        hasScannedShowcase = false
        renderedShowcaseImage = nil

        if selectedTab == .showcase {
            triggerWorkspaceShowcaseScan()
        }
    }

    func cancelAllBackgroundTasks() {
        gatewayFetchTask?.cancel()
        gatewayFetchTask = nil
        gatewayFetchRunID &+= 1
        isCheckingGateway = false

        sandboxOpTask?.cancel()
        sandboxOpTask = nil
        sandboxOpRunID &+= 1
        isRunningSandboxOp = false

        marketplaceFetchTask?.cancel()
        marketplaceFetchTask = nil
        marketplaceFetchRunID &+= 1
        isFetchingCatalog = false

        marketplaceInstallTask?.cancel()
        marketplaceInstallTask = nil
        marketplaceInstallRunID &+= 1
        isInstallingItem = false

        showcaseScanTask?.cancel()
        showcaseScanTask = nil
        showcaseScanRunID &+= 1
        isScanningShowcase = false
    }

    @ViewBuilder
    func openCoreInfoCard(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.accentColor)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08))
        .cornerRadius(12)
    }

    @ViewBuilder
    func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(.accentColor)
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
        }
    }

    @ViewBuilder
    func labeledTextField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isMonospaced: Bool = false,
        keyboardType: UIKeyboardType = .default
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
            TextField(placeholder, text: text)
                .font(isMonospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 13))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(keyboardType)
                .padding(9)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
        }
    }

    @ViewBuilder
    func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16))
            .foregroundColor(color)
            .cornerRadius(6)
    }

    @ViewBuilder
    func metricMiniPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(8)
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
