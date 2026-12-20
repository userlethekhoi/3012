import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 2. Search & Replace Section
    @ViewBuilder
    func searchSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(Color(hex: palette.gutterForeground))
                TextField(preferences.tr("Tìm nội dung toàn dự án...", "Search across workspace..."), text: $workspace.searchQuery)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(hex: palette.foreground))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: workspace.searchQuery) { q in
                        workspace.performWorkspaceSearch(q, caseSensitive: searchCaseSensitive)
                    }

                Button {
                    searchCaseSensitive.toggle()
                    workspace.performWorkspaceSearch(workspace.searchQuery, caseSensitive: searchCaseSensitive)
                } label: {
                    Text("Aa")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(searchCaseSensitive ? Color(hex: palette.accent) : Color(hex: palette.currentLineBackground))
                        .foregroundColor(searchCaseSensitive ? .white : Color(hex: palette.gutterForeground))
                        .cornerRadius(4)
                }

                Button {
                    showSearchReplaceInput.toggle()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 4)
                        .background(showSearchReplaceInput ? Color(hex: palette.accent).opacity(0.22) : Color(hex: palette.currentLineBackground))
                        .foregroundColor(showSearchReplaceInput ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                        .cornerRadius(4)
                }
            }
            .padding(7)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(7)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            if showSearchReplaceInput {
                VStack(spacing: 6) {
                    TextField(preferences.tr("Thay thế bằng...", "Replace with..."), text: $workspaceReplaceText)
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: palette.foreground))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(7)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(7)

                    Button {
                        let query = workspace.searchQuery
                        let replacement = workspaceReplaceText
                        let sensitive = searchCaseSensitive
                        let epoch = workspace.projectEpoch
                        Task { @MainActor in
                            guard workspace.projectEpoch == epoch else { return }
                            let res = await workspace.performWorkspaceReplace(
                                query: query, replacement: replacement, caseSensitive: sensitive
                            )
                            guard workspace.projectEpoch == epoch else { return }
                            workspace.statusBannerMessage = preferences.tr(
                                "Đã thay thế \(res.replacements) vị trí trong \(res.filesUpdated) file",
                                "Replaced {0} occurrences in {1} file(s)", values: ["\(res.replacements)", "\(res.filesUpdated)"])
                        }
                    } label: {
                        Label(preferences.tr("Thay thế toàn dự án", "Replace All in Workspace"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.accent))
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    }
                    .disabled(workspace.isReplacingFiles || workspace.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 10)
            }

            if workspace.isSearchingFiles || workspace.isReplacingFiles { ProgressView() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(workspace.searchResults.enumerated()), id: \.offset) { _, hit in
                        Button {
                            if let onJumpToSearchHit {
                                onJumpToSearchHit(hit.url, hit.line)
                            } else {
                                workspace.openFile(at: hit.url)
                                onCloseDrawer()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(workspace.relativePath(for: hit.url)):\(hit.line)")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.accent))
                                Text(hit.preview)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(6)
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .studioTapToDismissKeyboard()
        }
    }
}
