import Photos
import SwiftUI
import UIKit

extension CodeSnapPreviewSheet {
    // MARK: - Off-Main-Thread `@3x PNG` Export Actions

    private func renderExportPNGAsync(
        excerpt: CodeSnapExcerpt,
        palette: IDEColorPalette,
        tokenizedLines: [[CodeSnapToken]]
    ) async -> ExportPNGResult {
        let renderPalette = CodeSnapRenderPalette(from: palette)
        let snapshotConfig = config
        let badge = language.shortBadgeName
        return await Task.detached(priority: .userInitiated) { () -> ExportPNGResult in
            let image = CodeSnapImageRenderer.renderPNGImage(
                excerpt: excerpt,
                tokenizedLines: tokenizedLines,
                languageBadge: badge,
                palette: renderPalette,
                config: snapshotConfig
            )
            let png = image.pngData()
            let pw = Int(round(image.size.width * image.scale))
            let ph = Int(round(image.size.height * image.scale))
            return ExportPNGResult(pngData: png, pixelWidth: pw, pixelHeight: ph)
        }.value
    }

    func copySnapshotToClipboard(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        guard !isExporting else { return }
        isExporting = true
        activeExportAction = .copy
        let tokens = cachedTokenizedLines

        Task { @MainActor in
            let result = await renderExportPNGAsync(excerpt: excerpt, palette: palette, tokenizedLines: tokens)
            isExporting = false
            activeExportAction = nil
            if let png = result.pngData {
                UIPasteboard.general.setData(png, forPasteboardType: "public.png")
                exportIsError = false
                exportNotice = preferences.tr(
                    "Đã sao chép ảnh SnapCode PNG @3x (\(result.pixelWidth)×\(result.pixelHeight)px)!",
                    "Copied @3x Retina PNG (\(result.pixelWidth)×\(result.pixelHeight)px) to clipboard!"
                )
            } else {
                exportIsError = true
                exportNotice = preferences.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
            }
        }
    }

    func saveSnapshotToPhotos(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        guard !isExporting else { return }
        isExporting = true
        activeExportAction = .savePhotos
        let tokens = cachedTokenizedLines

        Task { @MainActor in
            let result = await renderExportPNGAsync(excerpt: excerpt, palette: palette, tokenizedLines: tokens)
            guard let pngData = result.pngData else {
                isExporting = false
                activeExportAction = nil
                exportIsError = true
                exportNotice = preferences.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
                return
            }

            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    Task { @MainActor in
                        isExporting = false
                        activeExportAction = nil
                        exportIsError = true
                        exportNotice = preferences.tr(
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
                        isExporting = false
                        activeExportAction = nil
                        if success {
                            exportIsError = false
                            exportNotice = preferences.tr(
                                "Đã lưu ảnh SnapCode (\(result.pixelWidth)×\(result.pixelHeight)px) vào Thư viện Ảnh!",
                                "Saved SnapCode PNG (\(result.pixelWidth)×\(result.pixelHeight)px) to Photos!"
                            )
                        } else {
                            exportIsError = true
                            exportNotice = preferences.tr("Lỗi lưu Ảnh: ", "Save failed: ") + (error?.localizedDescription ?? "Unknown error")
                        }
                    }
                }
            }
        }
    }

    func shareSnapshotPNG(excerpt: CodeSnapExcerpt, palette: IDEColorPalette) {
        guard !isExporting else { return }
        isExporting = true
        activeExportAction = .share
        let tokens = cachedTokenizedLines
        let currentFileName = fileName

        Task { @MainActor in
            let result = await renderExportPNGAsync(excerpt: excerpt, palette: palette, tokenizedLines: tokens)
            isExporting = false
            activeExportAction = nil

            guard let pngData = result.pngData else {
                exportIsError = true
                exportNotice = preferences.tr("Không thể tạo file PNG.", "Could not encode PNG.")
                return
            }

            let stem = (currentFileName as NSString).deletingPathExtension
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: " ", with: "_")
            let safeStem = stem.isEmpty ? "code" : stem
            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeStem)-snapcode.png")
            do {
                try pngData.write(to: outURL, options: .atomic)
                exportIsError = false
                exportNotice = preferences.tr("Đang mở bảng chia sẻ PNG...", "Opening PNG Share Sheet...")
                NativeDocumentPickerPresenter.shared.presentShareSheet(for: outURL)
            } catch {
                exportIsError = true
                exportNotice = preferences.tr("Lỗi xuất file: ", "Export error: ") + error.localizedDescription
            }
        }
    }
}
