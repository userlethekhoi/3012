import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - Dedicated VS Code Open File Tab Strip (Newest Left -> Older pushed Right)
    @ViewBuilder
    func openFilesTabStrip(palette: IDEColorPalette) -> some View {
        HStack(spacing: 4) {
            // Quick '+' New File Button
            Button {
                quickNewFileName = ""
                showQuickNewFileAlert = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("Tệp mới", "New file", zh: "新建文件", ja: "新規ファイル", ko: "새 파일", ru: "Новый файл", es: "Archivo nuevo"))

            // Quick 1-Tap Open Standalone File(s) from Files.app
            Button {
                presentWorkspaceDocumentPicker(.singleFile)
            } label: {
                Image(systemName: "arrow.up.doc")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preferences.tr("Mở tệp", "Open file"))

            // 1-Tap Reopen Last Closed Tab Button
            if workspace.canReopenClosedTab {
                Button {
                    workspace.reopenLastClosedTab()
                } label: {
                    Image(systemName: "arrow.uturn.left.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preferences.tr("Mở lại Tab vừa đóng", "Reopen Closed Tab"))
            }

            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(workspace.openTabs) { tab in
                            let isSelected = (workspace.activeTabID == tab.id)
                            let isRemoteSFTP = (sshService.remotePathBound(to: tab.fileURL) != nil)
                            let tabDiffStatus = workspace.diffStatus(for: tab.fileURL)
                            let tabStatusColor: Color = {
                                if let hex = tabDiffStatus.colorHex(isDark: palette.isDark) {
                                    return Color(hex: hex)
                                }
                                return Color(hex: isSelected ? palette.foreground : palette.gutterForeground)
                            }()

                            VStack(spacing: 0) {
                                // Top VS Code active tab accent bar
                                Rectangle()
                                    .fill(isSelected ? Color(hex: palette.accent) : Color.clear)
                                    .frame(height: 2.5)

                                HStack(spacing: 5) {
                                    if tab.isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(Color(hex: palette.accent))
                                    }
                                    if isRemoteSFTP {
                                        Image(systemName: "icloud")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(.cyan)
                                    } else {
                                        FileLanguageIconView(language: tab.language, fileName: tab.title, size: 11)
                                    }

                                    Text(tab.title)
                                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                        .foregroundColor(tabStatusColor)
                                        .strikethrough(tabDiffStatus.isStrikethrough, color: tabStatusColor)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: 180)

                                    if let badge = tabDiffStatus.badgeText {
                                        Text(badge)
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(tabStatusColor)
                                    }
                                    if tab.isDirty || tab.requiresDiskReview {
                                        Image(systemName: tab.requiresDiskReview ? "exclamationmark.triangle" : "circle.fill")
                                            .font(.system(size: tab.requiresDiskReview ? 11 : 7))
                                            .foregroundColor(.orange)
                                            .accessibilityLabel(preferences.tr("Chưa lưu", "Unsaved"))
                                    } else if isSelected && !tab.isReadOnlyLargeFile && !isRemoteSFTP {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundColor(.secondary)
                                            .accessibilityLabel(preferences.tr("Đã lưu", "Saved"))
                                    }

                                    Button {
                                        workspace.closeTab(tab.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                            .frame(width: 38, height: 40)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(preferences.tr("Đóng Tab này", "Close Tab"))
                                    .accessibilityValue(tab.title)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 0)
                            }
                            .background(isSelected ? Color(hex: palette.editorBackground) : Color(hex: palette.sidebarBackground).opacity(0.65))
                            .opacity(isSelected ? 1.0 : 0.76)
                            .background {
                                if !isRemoteSFTP, let rel = workspace.relativePathIfInsideRoot(tab.fileURL) {
                                    FolderDropMarker(path:(rel as NSString).deletingLastPathComponent)
                                }
                            }
                            .id(tab.id)
                            .onTapGesture {
                                workspace.activeTabID = tab.id
                            }
                            .contextMenu {
                                Button {
                                    workspace.togglePinTab(tab.id)
                                } label: {
                                    Label(
                                        tab.isPinned
                                            ? preferences.tr("Bỏ ghim Tab", "Unpin Tab")
                                            : preferences.tr("Ghim Tab bên trái", "Pin Tab"),
                                        systemImage: tab.isPinned ? "pin.slash" : "pin"
                                    )
                                }
                                Button {
                                    workspace.moveTabToFront(tab.id)
                                } label: {
                                    Label(preferences.tr("Đưa sang trái (Đầu danh sách)", "Move Tab to Leftmost"), systemImage: "arrow.left.to.line")
                                }
                                Button {
                                    UIPasteboard.general.string = workspace.relativePath(for: tab.fileURL)
                                } label: {
                                    Label(preferences.tr("Sao chép đường dẫn", "Copy Relative Path"), systemImage: "doc.on.doc")
                                }
                                if workspace.canReopenClosedTab {
                                    Button {
                                        workspace.reopenLastClosedTab()
                                    } label: {
                                        Label(preferences.tr("Mở lại Tab vừa đóng", "Reopen Closed Tab"), systemImage: "arrow.uturn.left.circle")
                                    }
                                }
                                Divider()
                                Button {
                                    workspace.closeTab(tab.id)
                                } label: {
                                    Label(preferences.tr("Đóng Tab này", "Close Tab"), systemImage: "xmark")
                                }
                                Button {
                                    workspace.closeOtherTabs(keeping: tab.id)
                                } label: {
                                    Label(preferences.tr("Đóng các Tab khác", "Close Other Tabs"), systemImage: "xmark.square")
                                }
                                Button(role: .destructive) {
                                    workspace.closeAllTabs()
                                } label: {
                                    Label(preferences.tr("Đóng tất cả Tab", "Close All Tabs"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .onAppear {
                    if let current = workspace.activeTabID {
                        scrollProxy.scrollTo(current, anchor: .center)
                    }
                }
                .onChange(of: workspace.activeTabID) { newID in
                    if let newID {
                        withAnimation(reduceWorkspaceMotion ? nil : .easeInOut(duration: 0.18)) {
                            scrollProxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(Color(hex: palette.headerBackground).opacity(0.92))
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }
}
