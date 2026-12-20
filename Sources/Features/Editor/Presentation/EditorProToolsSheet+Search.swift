import Darwin
import Foundation
import SwiftUI
import UIKit

extension EditorProToolsSheet {
    // MARK: - Tab 0: Project-Wide Search & Replace (#10)

    @ViewBuilder
    func searchReplaceTab(palette: IDEColorPalette) -> some View {
        let groupedMatches = Dictionary(grouping: projectSearch.searchMatches, by: \.filePath)
        let previewMap = Dictionary(projectSearch.replacePreviews.map { ($0.filePath, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedPaths = Array(Set(groupedMatches.keys).union(previewMap.keys))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let selectedPreviews = projectSearch.replacePreviews.filter { projectSearch.selectedReplacePaths.contains($0.filePath) }
        let totalSelectedMatches = selectedPreviews.reduce(0) { $0 + $1.matchCount }

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Tìm & Thay thế toàn Project (Regex + Glob)", "Project-Wide Search & Replace (Regex + Glob)"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    TextField(preferences.tr("Từ khóa hoặc biểu thức Regex...", "Search query or regex pattern..."), text: $projectSearch.searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { updateProjectSearch(preview: false) }

                    TextField(preferences.tr("Chuỗi thay thế (tùy chọn)...", "Replacement text (optional)..."), text: $projectSearch.replaceQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    TextField(preferences.tr("Bộ lọc Glob (vd: *.swift, !Tests/*, !node_modules/*)", "File glob (e.g. *.swift, !Tests/*, !node_modules/*)"), text: $projectSearch.globPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            globChip(label: preferences.tr("Tất cả", "All"), pattern: "")
                            globChip(label: "*.swift, !Tests/*", pattern: "*.swift, !Tests/*")
                            globChip(label: "*.ts, *.js, !node_modules/*", pattern: "*.ts, *.js, !node_modules/*")
                            globChip(label: "*.py", pattern: "*.py")
                        }
                    }

                    HStack(spacing: 12) {
                        Toggle(L10n.tr("Biểu thức chính quy", "Regex"), isOn: $projectSearch.isRegexSearch)
                            .toggleStyle(.switch)
                            .labelsHidden()
                        Text(L10n.tr("Biểu thức chính quy", "Regex"))
                            .font(.system(size: 11.5, weight: .semibold))

                        Spacer().frame(width: 8)

                        Toggle(L10n.tr("Phân biệt hoa thường", "Case"), isOn: $projectSearch.isCaseSensitive)
                            .toggleStyle(.switch)
                            .labelsHidden()
                        Text(preferences.tr("Phân biệt HOA/thường", "Case Sensitive"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            updateProjectSearch(preview: false)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "magnifyingglass")
                                Text(preferences.tr("Tìm kiếm", "Search"))
                            }
                        }
                        .disabled(projectSearch.searchQuery.isEmpty || isApplyingReplace)

                        IDEPillButton(prominence: .secondary, tint: .orange) {
                            updateProjectSearch(preview: true)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.arrow.right")
                                Text(preferences.tr("Xem trước Diff", "Preview Replace"))
                            }
                        }
                        .disabled(projectSearch.searchQuery.isEmpty || isApplyingReplace)

                        if projectSearch.isSearching {
                            ProgressView().accessibilityLabel(preferences.tr("Đang tìm kiếm", "Searching"))
                        }
                        Spacer()
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if !projectSearch.replacePreviews.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(preferences.tr(
                                "Đã chọn \(selectedPreviews.count)/\(projectSearch.replacePreviews.count) file (\(totalSelectedMatches) vị trí)",
                                "Selected {0}/{1} files ({2} matches)", values: ["\(selectedPreviews.count)", "\(projectSearch.replacePreviews.count)", "\(totalSelectedMatches)"]))
                            .font(.system(size: 12, weight: .bold))
                            Spacer()
                            Button(projectSearch.selectedReplacePaths.count == projectSearch.replacePreviews.count
                                   ? preferences.tr("Bỏ chọn hết", "Deselect All")
                                   : preferences.tr("Chọn tất cả", "Select All")) {
                                if projectSearch.selectedReplacePaths.count == projectSearch.replacePreviews.count {
                                    projectSearch.selectedReplacePaths.removeAll()
                                } else {
                                    projectSearch.selectedReplacePaths = Set(projectSearch.replacePreviews.map(\.filePath))
                                }
                            }
                            .font(.system(size: 11, weight: .semibold))
                        }

                        if selectedPreviews.count > 100 {
                            Text(preferences.tr(
                                "Checkpoint nguyên tử hỗ trợ tối đa 100 file mỗi lần áp dụng. Hãy thu hẹp Glob hoặc bỏ bớt file.",
                                "Atomic checkpoints support up to 100 files per batch. Refine your glob or deselect files."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.orange)
                        }

                        IDEActionButton(prominence: .prominent, tint: .green, compact: true) {
                            Task {
                                await applySelectedReplacementsWithCheckpoint()
                            }
                        } label: {
                            if isApplyingReplace {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "checkmark.shield")
                            }
                            Text(preferences.tr(
                                "Áp dụng \(selectedPreviews.count) file kèm Checkpoint",
                                "Apply Selected with Checkpoint ({0})", values: ["\(selectedPreviews.count)"]))
                        }
                        .disabled(selectedPreviews.isEmpty || selectedPreviews.count > 100 || isApplyingReplace)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                if orderedPaths.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(preferences.tr(
                            "Nhập từ khóa và bấm Tìm kiếm hoặc Xem trước Diff.\nFile bí mật (.env, key, cert) luôn được tự động loại trừ.",
                            "Enter a query and tap Search or Preview Replace.\nSensitive files (.env, keys, certs) are always excluded automatically."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ForEach(orderedPaths, id: \.self) { filePath in
                        let fileMatches = groupedMatches[filePath] ?? []
                        let preview = previewMap[filePath]
                        let isSelected = projectSearch.selectedReplacePaths.contains(filePath)
                        let isExpanded = projectSearch.expandedPreviewPaths.contains(filePath)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if preview != nil {
                                    Button {
                                        if isSelected {
                                            projectSearch.selectedReplacePaths.remove(filePath)
                                        } else {
                                            projectSearch.selectedReplacePaths.insert(filePath)
                                        }
                                    } label: {
                                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 16))
                                            .foregroundColor(isSelected ? .accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Image(systemName: "doc.text")
                                    .font(.system(size: 12))
                                    .foregroundColor(.accentColor)

                                Text(filePath)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                if let cachedDiff = projectSearch.cachedReplaceDiffs[filePath] {
                                    Text("+\(cachedDiff.addedCount)/-\(cachedDiff.removedCount)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }

                                let count = preview?.matchCount ?? fileMatches.reduce(0) { $0 + $1.matchCount }
                                Text("\(count)")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(5)
                            }

                            if preview != nil {
                                Button {
                                    if isExpanded {
                                        projectSearch.expandedPreviewPaths.remove(filePath)
                                    } else {
                                        projectSearch.expandedPreviewPaths.insert(filePath)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9.5, weight: .bold))
                                        Text(isExpanded ? preferences.tr("Ẩn diff", "Hide diff") : preferences.tr("Xem diff trước/sau", "Show before/after diff"))
                                            .font(.system(size: 10.5, weight: .semibold))
                                    }
                                    .foregroundColor(.orange)
                                }
                                .buttonStyle(.plain)

                                if isExpanded, let cachedDiff = projectSearch.cachedReplaceDiffs[filePath] {
                                    VStack(alignment: .leading, spacing: 2) {
                                        ForEach(Array(cachedDiff.lines.prefix(24).enumerated()), id: \.offset) { _, dLine in
                                            Text(dLine)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(dLine.hasPrefix("+") ? Color.green : (dLine.hasPrefix("-") ? Color.red : Color(hex: palette.foreground)))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(8)
                                    .background(Color(hex: palette.editorBackground))
                                    .cornerRadius(7)
                                }
                            }

                            ForEach(fileMatches.prefix(15)) { match in
                                Button {
                                    openWorkspaceFileAndJump(relativePath: match.filePath, line: match.lineNumber)
                                } label: {
                                    HStack(alignment: .top, spacing: 6) {
                                        Text(":\(match.lineNumber)")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .frame(minWidth: 34, alignment: .trailing)
                                        Text(match.lineText.trimmingCharacters(in: .whitespaces))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.vertical, 3)
                                    .padding(.horizontal, 6)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(10)
                    }
                }
            }
            .padding(12)
        }
    }

    private func globChip(label: String, pattern: String) -> some View {
        let active = projectSearch.globPattern == pattern
        return Button {
            projectSearch.globPattern = pattern
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                .foregroundColor(active ? .white : .primary)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
}
