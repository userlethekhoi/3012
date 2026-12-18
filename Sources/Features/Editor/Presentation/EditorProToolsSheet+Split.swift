import Darwin
import Foundation
import SwiftUI
import UIKit

extension EditorProToolsSheet {
    // MARK: - Tab 3: Split Editor & File Viewers (#12, #13, #14)

    var splitAndViewersTab: some View {
        let allSafeFiles = cachedSafeRelativePaths
        let notebookFiles = allSafeFiles.filter { $0.lowercased().hasSuffix(".ipynb") }
        let assetFiles = allSafeFiles.filter { path in
            let ext = (path as NSString).pathExtension.lowercased()
            return Self.imageExtensions.contains(ext) || WorkspaceSearchSource.binaryExtensions.contains(ext)
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                viewerLauncherCard(
                    icon: "rectangle.split.2x1",
                    tint: .blue,
                    title: preferences.tr("Dual-File Split Editor", "Dual-File Split Editor"),
                    subtitle: preferences.tr(
                        "Mở và chỉnh sửa đồng thời 2 file bất kỳ cạnh nhau (hoặc xếp dọc trên iPhone), đổi khung nhanh và lưu an toàn qua TextFileTransaction.",
                        "Open and edit any 2 workspace files side-by-side (or stacked on narrow iPhone), swap panes, and save atomically via TextFileTransaction."
                    ),
                    badge: "\(allSafeFiles.count) files",
                    buttonTitle: preferences.tr("Mở Split Editor", "Open Split Editor")
                ) {
                    activeViewerSheet = .dualSplit
                }

                viewerLauncherCard(
                    icon: "doc.text",
                    tint: .orange,
                    title: preferences.tr("Jupyter Notebook Studio (.ipynb)", "Jupyter Notebook Studio (.ipynb)"),
                    subtitle: preferences.tr(
                        "Đọc, chỉnh sửa ô Markdown & Code, chạy trực tiếp JS cục bộ (QuickJS) hoặc Python (SSH / Cloud) và lưu chuẩn nbformat 4.",
                        "Open, edit Markdown & Code cells, run JS locally (QuickJS) or Python (SSH / Cloud), and save valid nbformat 4 JSON."
                    ),
                    badge: "\(notebookFiles.count) .ipynb",
                    buttonTitle: preferences.tr("Mở Notebook Studio", "Open Notebook Studio")
                ) {
                    activeViewerSheet = .notebook(initialPath: notebookFiles.first)
                }

                if !notebookFiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(notebookFiles.prefix(8), id: \.self) { path in
                                IDEPillButton(prominence: .secondary, tint: .orange) {
                                    activeViewerSheet = .notebook(initialPath: path)
                                } label: {
                                    Text(path)
                                }
                            }
                        }
                    }
                }

                viewerLauncherCard(
                    icon: "photo",
                    tint: .purple,
                    title: preferences.tr("Hex Dump & Image / SVG Studio", "Hex Dump & Image / SVG Studio"),
                    subtitle: preferences.tr(
                        "Zoom ảnh PNG/JPG/WebP/GIF, nén lại JPEG/PNG, kết xuất SVG → PNG trong WKWebView tắt JS, và soi mã Hex + ASCII 16 byte/dòng cho mọi file nhị phân.",
                        "Inspect & zoom PNG/JPG/WebP/GIF, compress/re-export JPEG/PNG, sandboxed SVG → PNG rasterizer, and 16-byte Hex + ASCII dump for binaries."
                    ),
                    badge: "\(assetFiles.count) assets",
                    buttonTitle: preferences.tr("Mở Hex & Asset Studio", "Open Hex & Asset Studio")
                ) {
                    activeViewerSheet = .hexAsset(initialPath: assetFiles.first)
                }

                if !assetFiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(assetFiles.prefix(10), id: \.self) { path in
                                IDEPillButton(prominence: .secondary, tint: .purple) {
                                    activeViewerSheet = .hexAsset(initialPath: path)
                                } label: {
                                    Text((path as NSString).lastPathComponent)
                                }
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func viewerLauncherCard(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        badge: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Text(badge)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.16))
                    .foregroundColor(tint)
                    .cornerRadius(5)
            }

            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

            IDEActionButton(prominence: .prominent, tint: tint, compact: true, action: action) {
                Label(buttonTitle, systemImage: icon)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }
}
