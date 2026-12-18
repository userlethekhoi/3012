import Darwin
import Foundation
import SwiftUI
import UIKit

extension EditorProToolsSheet {
    // MARK: - Tab 1: Bookmarks & TODO/FIXME Explorer (#11)

    var bookmarksAndTodosTab: some View {
        let activeSafeRel: String? = {
            guard let tab = workspace.activeTab,
                  !isSensitiveTab(tab),
                  let rel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
                return nil
            }
            return rel
        }()
        let activeCursorLine = cachedCurrentLine
        let todoTags = ["ALL", "TODO", "FIXME", "HACK", "BUG", "NOTE"]
        let filteredTodos = selectedTodoTag == "ALL"
            ? todoItems
            : todoItems.filter { $0.tag == selectedTodoTag }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Bookmarks Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "bookmark.fill")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Dấu trang Mã nguồn (Bookmarks)", "Code Bookmarks"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("\(bookmarks.count)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if let rel = activeSafeRel {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(rel):\(activeCursorLine)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.accentColor)

                            HStack(spacing: 8) {
                                TextField(preferences.tr("Ghi chú dấu trang (tùy chọn)...", "Bookmark label (optional)..."), text: $newBookmarkLabel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12))

                                IDEPillButton(prominence: .prominent, tint: .accentColor) {
                                    addBookmark(filePath: rel, line: activeCursorLine)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "bookmark")
                                        Text(preferences.tr("Ghim", "Pin"))
                                    }
                                }
                            }
                        }
                    } else {
                        Text(preferences.tr(
                            "Mở một file không nhạy cảm trong workspace để ghim dấu trang.",
                            "Open a non-sensitive workspace file to pin a bookmark at the cursor line."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }

                    if bookmarks.isEmpty {
                        Text(preferences.tr("Chưa có dấu trang nào cho project này.", "No bookmarks saved for this workspace yet."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(bookmarks) { mark in
                            HStack(spacing: 8) {
                                Button {
                                    openWorkspaceFileAndJump(relativePath: mark.filePath, line: mark.lineNumber)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "bookmark.fill")
                                            .font(.system(size: 12))
                                            .foregroundColor(.orange)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(mark.label.isEmpty ? "\(mark.filePath):\(mark.lineNumber)" : mark.label)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            Text("\(mark.filePath):\(mark.lineNumber)")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)

                                Button(role: .destructive) {
                                    removeBookmark(id: mark.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(8)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // TODO / FIXME Explorer Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "checklist")
                            .foregroundColor(.green)
                        Text(preferences.tr("Trình duyệt TODO / FIXME / HACK", "TODO / FIXME / HACK Explorer"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            refreshTodos()
                            actionNotice = preferences.tr("Đã quét lại \(todoItems.count) mục TODO/FIXME.", "Rescanned \(todoItems.count) annotations.")
                        } label: {
                            Text(preferences.tr("Quét lại", "Scan"))
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(todoTags, id: \.self) { tag in
                                let count = tag == "ALL" ? todoItems.count : todoItems.filter { $0.tag == tag }.count
                                let active = selectedTodoTag == tag
                                Button {
                                    selectedTodoTag = tag
                                } label: {
                                    Text("\(tag) (\(count))")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(active ? todoTagColor(tag) : Color(uiColor: .tertiarySystemGroupedBackground))
                                        .foregroundColor(active ? .white : .primary)
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if filteredTodos.isEmpty {
                        Text(preferences.tr("Không tìm thấy ghi chú TODO/FIXME nào khớp bộ lọc.", "No TODO/FIXME annotations match the active filter."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(filteredTodos) { item in
                            Button {
                                openWorkspaceFileAndJump(relativePath: item.filePath, line: item.lineNumber)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(item.tag)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(todoTagColor(item.tag).opacity(0.18))
                                        .foregroundColor(todoTagColor(item.tag))
                                        .cornerRadius(4)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.message.isEmpty ? "(No description)" : item.message)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(.primary)
                                            .lineLimit(2)
                                        Text("\(item.filePath):\(item.lineNumber)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.secondary)
                                }
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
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
}
