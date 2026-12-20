import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Tab 3: Cross-Device Settings Sync (#34)

    var settingsSyncTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Zero-Secret Guarantee Notice
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundColor(.green)
                        .font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Cam kết Không đồng bộ Bí mật (Zero-Secret Sync)", "Zero-Secret Sync Guarantee"))
                            .font(.system(size: 12.5, weight: .bold))
                        Text(L10n.tr(
                            "Chỉ xuất/nhập danh sách cho phép (theme, font, tùy chọn editor). API key, token, Keychain, khóa sinh trắc học và quyền thực thi luôn bị loại trừ cục bộ.",
                            "Only allowlisted UI & editor preferences are synced. API keys, tokens, Keychain items, vault lock settings & agent permission policies stay strictly device-local."
                        ))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    }
                }
                .padding(10)
                .background(Color.green.opacity(0.1))
                .cornerRadius(10)

                // Export Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.doc")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Xuất gói cài đặt (Export Bundle)", "Export Settings Bundle"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            generateSyncBundleExport()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(L10n.tr("Tạo gói Sync", "Generate Sync Bundle"))
                        }

                        IDEPillButton(prominence: .secondary, tint: .green) {
                            UIPasteboard.general.string = exportedJSON
                            actionNotice = L10n.tr("Đã sao chép JSON đồng bộ vào Clipboard.", "Copied Sync Bundle JSON to clipboard.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                            Text(L10n.tr("Chép JSON", "Copy JSON"))
                        }
                        .disabled(exportedJSON.isEmpty)

                        Spacer()
                    }

                    if !exportedJSON.isEmpty {
                        HStack(spacing: 8) {
                            Text(L10n.tr("Đã xuất: \(exportedKeyCount) khóa", "Exported: {0} keys", values: ["\(exportedKeyCount)"]))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                            Text(L10n.tr("Đã lọc bỏ: \(exportedScrubbedCount)", "Scrubbed: {0}", values: ["\(exportedScrubbedCount)"]))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.orange)
                        }

                        ScrollView(.vertical, showsIndicators: true) {
                            Text(exportedJSON)
                                .font(.system(size: 10.5, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 120)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Import Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc")
                            .foregroundColor(.orange)
                        Text(L10n.tr("Nhập & Xem trước Diff (Import Bundle)", "Import & Preview Diff"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    TextEditor(text: $importJSONInput)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 120)
                        .padding(4)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                        )

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            validateAndPreviewImportBundle()
                        } label: {
                            Image(systemName: "magnifyingglass")
                            Text(L10n.tr("Kiểm tra & Xem Diff", "Validate & Preview Diff"))
                        }
                        .disabled(importJSONInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.tr("Dán", "Paste")) {
                            if let clip = UIPasteboard.general.string {
                                importJSONInput = clip
                            }
                        }
                        .font(.system(size: 11.5, weight: .semibold))

                        Button(L10n.tr("Xóa", "Clear")) {
                            importJSONInput = ""
                            pendingImportBundle = nil
                            pendingImportMerge = nil
                            pendingImportRejectedKeys = []
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.secondary)

                        Spacer()
                    }

                    if let merge = pendingImportMerge, let bundle = pendingImportBundle {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.tr(
                                "Gói hợp lệ (schema v\(bundle.schemaVersion) • app \(bundle.appVersion))",
                                "Valid Bundle (schema v{0} • app {1})", values: ["\(bundle.schemaVersion)", "\(bundle.appVersion)"]))
                            .font(.system(size: 11.5, weight: .bold))

                            HStack(spacing: 8) {
                                severitySummaryPill(title: L10n.tr("THÊM", "ADD"), count: merge.addedKeys.count, color: .green)
                                severitySummaryPill(title: L10n.tr("SỬA", "UPD"), count: merge.updatedKeys.count, color: .orange)
                                severitySummaryPill(title: L10n.tr("GIỮ", "SAME"), count: merge.unchangedKeys.count, color: .secondary)
                                severitySummaryPill(title: L10n.tr("TỪ CHỐI", "REJ"), count: pendingImportRejectedKeys.count, color: .red)
                            }

                            if !merge.addedKeys.isEmpty {
                                syncDiffGroup(title: L10n.tr("Thêm mới", "Added Keys"), keys: merge.addedKeys, values: merge.mergedValues, color: .green)
                            }
                            if !merge.updatedKeys.isEmpty {
                                syncDiffGroup(title: L10n.tr("Cập nhật", "Updated Keys"), keys: merge.updatedKeys, values: merge.mergedValues, color: .orange)
                            }
                            if !pendingImportRejectedKeys.isEmpty {
                                syncDiffGroup(title: L10n.tr("Bị từ chối (không hợp lệ / bí mật)", "Rejected (Disallowed / Secret)"), keys: pendingImportRejectedKeys, values: [:], color: .red)
                            }

                            IDEActionButton(prominence: .prominent, tint: .green) {
                                showApplySyncConfirmAlert = true
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                Text(L10n.tr("Áp dụng gói Sync", "Apply Sync Bundle"))
                            }
                            .disabled(merge.addedKeys.isEmpty && merge.updatedKeys.isEmpty)
                        }
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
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
    private func syncDiffGroup(
        title: String,
        keys: [String],
        values: [String: String],
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title) (\(keys.count))")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(color)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(keys, id: \.self) { key in
                        if let val = values[key] {
                            Text("• \(key) = \(val)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                        } else {
                            Text("• \(key)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxHeight: keys.count > 6 ? 150 : nil)
        }
    }
}
