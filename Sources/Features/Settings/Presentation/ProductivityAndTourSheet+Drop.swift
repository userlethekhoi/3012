import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ProductivityAndTourSheet {
    // MARK: - Tab 3: iPadOS Desktop Pro & Drop Zone (#35)

    var iPadProTab: some View {
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        let supportsMultipleScenes = currentMultipleScenesEnabled()
        let categories = ["All", "Navigation", "Editor", "Run & Debug", "AI & Git"]
        let filteredShortcuts = filteredKeyboardShortcuts()

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Device & iPadOS Pro Readiness Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: isIPad ? "ipad.landscape" : "iphone")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(.accentColor)
                            .frame(width: 42, height: 42)
                            .background(Color.accentColor.opacity(0.14))
                            .cornerRadius(10)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(isIPad
                                 ? L10n.tr("iPadOS Desktop Pro đang hoạt động", "iPadOS Desktop Pro Active")
                                 : L10n.tr("Chế độ iPhone (Hỗ trợ bàn phím & Kéo thả)", "iPhone Mode (Keyboard & Drop Ready)"))
                                .font(.system(size: 13.5, weight: .bold))
                            Text(supportsMultipleScenes
                                 ? L10n.tr("Đa cửa sổ (Multiple Scenes): Đã bật", "Multiple Scenes: Enabled")
                                 : L10n.tr("Đa cửa sổ (Multiple Scenes): Chế độ đơn cửa sổ tối ưu RAM", "Multiple Scenes: Single-scene memory-safe mode"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            readinessBadge(icon: "rectangle.on.rectangle", title: L10n.tr("Chia màn hình", "Split View"), active: true)
                            readinessBadge(icon: "keyboard", title: "Magic Keyboard", active: true)
                            readinessBadge(icon: "tray.and.arrow.down.fill", title: L10n.tr("Kéo và thả", "Drag & Drop"), active: true)
                            readinessBadge(icon: "airplayvideo", title: "AirPlay", active: true)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Interactive Drag & Drop Import Zone
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Kéo & Thả tệp vào Workspace", "Drag & Drop File Import Zone"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text(L10n.tr("≤ 2 MiB • Tối đa \(WorkspaceDropImportPolicy.maxBatchDropFiles)", "≤ 2 MiB • Max {0}", values: ["\(WorkspaceDropImportPolicy.maxBatchDropFiles)"]))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    TextField(
                        L10n.tr("Thư mục đích tuỳ chọn (để trống = thư mục gốc)", "Optional target subfolder (blank = workspace root)"),
                        text: $dropTargetSubfolder
                    )
                    .font(.system(size: 12, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                    VStack(spacing: 8) {
                        if isImportingDrop {
                            ProgressView()
                            Text(L10n.tr("Đang kiểm tra bảo mật & ghi checkpoint...", "Validating files & writing atomic checkpoint..."))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)
                        } else {
                            Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "doc.badge.plus")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundColor(isDropTargeted ? .accentColor : .secondary)
                            Text(isDropTargeted
                                 ? L10n.tr("Thả tệp ngay để nhập an toàn!", "Release to import safely into Workspace!")
                                 : L10n.tr("Kéo tệp từ ứng dụng Tệp (Files) thả vào khung này", "Drag UTF-8 code or text files from iPadOS Files and drop here"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .multilineTextAlignment(.center)
                            Text(L10n.tr(
                                "Tự động chặn symlink, file nhị phân, file bí mật (.env/.pem/.key) và tự đổi tên tránh trùng APFS.",
                                "Blocks symlinks, binaries, and sensitive files (.env/.pem/.key) with APFS case-safe auto-renaming."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.14) : Color(uiColor: .tertiarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [6, 4])
                            )
                    )
                    .hoverEffect(.highlight)
                    .onDrop(of: [UTType.fileURL, UTType.item], isTargeted: $isDropTargeted) { providers in
                        guard !isImportingDrop, !providers.isEmpty else { return false }
                        handleDroppedProviders(providers)
                        return true
                    }

                    if !lastImportedPaths.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("Đã nhập thành công (\(lastImportedPaths.count)):", "Imported ({0}):", values: ["\(lastImportedPaths.count)"]))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.green)
                            ForEach(lastImportedPaths, id: \.self) { relPath in
                                HStack {
                                    Text(relPath)
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                        _ = safeOpenWorkspaceFile(relativePath: relPath, line: 1)
                                    } label: {
                                        Text(L10n.tr("Mở", "Open"))
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.green.opacity(0.08))
                        .cornerRadius(8)
                    }

                    if !lastSkippedReasons.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Bỏ qua / Chặn (\(lastSkippedReasons.count)):", "Skipped / Blocked ({0}):", values: ["\(lastSkippedReasons.count)"]))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.orange)
                            ForEach(Array(lastSkippedReasons.enumerated()), id: \.offset) { _, reason in
                                Text("• \(reason)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.08))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Searchable Magic Keyboard Shortcuts Cheatsheet
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "keyboard")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Phím tắt Magic Keyboard", "Magic Keyboard Shortcuts Cheatsheet"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("\(filteredShortcuts.count)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        TextField(
                            L10n.tr("Tìm phím tắt (vd: ⌘P, AI, Run, Git)...", "Search shortcuts (e.g. ⌘P, AI, Run, Git)..."),
                            text: $shortcutSearchQuery
                        )
                        .font(.system(size: 12.5))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        if !shortcutSearchQuery.isEmpty {
                            Button {
                                shortcutSearchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(categories, id: \.self) { category in
                                let isSelected = selectedShortcutCategory == category
                                Button {
                                    selectedShortcutCategory = category
                                } label: {
                                    Text(category)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .cornerRadius(999)
                                }
                                .buttonStyle(.plain)
                                .hoverEffect(.highlight)
                            }
                        }
                    }

                    if filteredShortcuts.isEmpty {
                        Text(L10n.tr("Không tìm thấy phím tắt phù hợp.", "No matching keyboard shortcuts."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(filteredShortcuts) { shortcut in
                            HStack(alignment: .center, spacing: 10) {
                                Text(shortcut.keys)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(minWidth: 68)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                                    )
                                    .cornerRadius(6)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(shortcut.title)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .lineLimit(1)
                                        Text(shortcut.category)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.12))
                                            .foregroundColor(.accentColor)
                                            .cornerRadius(4)
                                    }
                                    Text(shortcut.description)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func readinessBadge(icon: String, title: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background((active ? Color.green : Color.secondary).opacity(0.14))
        .foregroundColor(active ? .green : .secondary)
        .cornerRadius(999)
    }
}
