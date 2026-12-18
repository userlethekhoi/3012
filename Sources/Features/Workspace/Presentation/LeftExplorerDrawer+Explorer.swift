import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 1. Explorer Section
    @ViewBuilder
    func explorerSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            // Project Switcher + Quick File/Folder Actions
            HStack(spacing: 6) {
                Menu {
                    if !workspace.availableWorkspaces.isEmpty {
                        Section(preferences.tr("Dự án trên máy", "Device Projects")) {
                            ForEach(workspace.availableWorkspaces, id: \.self) { folderURL in
                                Button {
                                    workspace.switchWorkspaceFolder(to: folderURL)
                                    liveServer.updateRootDirectory(workspace.rootURL)
                                } label: {
                                    if WorkspaceManager.canonicalPath(folderURL) == WorkspaceManager.canonicalPath(workspace.rootURL) {
                                        Label(folderURL.lastPathComponent, systemImage: "checkmark")
                                    } else {
                                        Label(folderURL.lastPathComponent, systemImage: "folder")
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                    Button {
                        triggerOpenSingleFile()
                    } label: {
                        Label(preferences.tr("Mở File lẻ trên máy (File)...", "Open File on Device (File)..."), systemImage: "arrow.up.doc")
                    }
                    Button {
                        triggerOpenFolder()
                    } label: {
                        Label(preferences.tr("Mở Thư mục trên máy (Folder)...", "Open Folder on Device (Folder)..."), systemImage: "folder.badge.plus")
                    }
                    Button {
                        triggerImportZip()
                    } label: {
                        Label(preferences.tr("Nhập & Tự giải nén .zip...", "Import & Auto-Extract .zip..."), systemImage: "doc.zipper")
                    }
                    Button {
                        newProjectName = ""
                        showNewProjectAlert = true
                    } label: {
                        Label(preferences.tr("Tạo Project Mới...", "Create New Project..."), systemImage: "plus.rectangle.on.folder")
                    }
                    starterTemplatesSubmenu()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Color(hex: palette.accent))
                        Text(workspace.workspaceDisplayName.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.accent))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(5)
                }

                Spacer()

                if workspace.totalDecoratedFilesCount > 0 {
                    Button {
                        workspace.resetDiffBaselineToCurrentDisk()
                    } label: {
                        Image(systemName: "checkmark.seal")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .help("Đặt trạng thái hiện tại làm mốc chuẩn (Xóa dấu U/A/M/D)")
                }
                Button {
                    targetParentDir = workspace.rootURL
                    newItemName = ""
                    showNewFileAlert = true
                } label: {
                    Image(systemName: "doc.badge.plus").font(.system(size: 12.5)).foregroundColor(Color(hex: palette.foreground))
                }
                Button {
                    targetParentDir = workspace.rootURL
                    newItemName = ""
                    showNewFolderAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 12.5)).foregroundColor(Color(hex: palette.foreground))
                }
                Button {
                    workspace.reloadTree()
                    workspace.refreshAvailableWorkspaces()
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11.5)).foregroundColor(Color(hex: palette.gutterForeground))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            // Prominent 1-Tap Open File / Open Folder / Import Zip Strip
            HStack(spacing: 5) {
                Button {
                    triggerOpenSingleFile()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(preferences.tr("Mở File", "Open File"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.accent).opacity(0.16))
                    .foregroundColor(Color(hex: palette.accent))
                    .cornerRadius(6)
                }

                Button {
                    triggerOpenFolder()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .semibold))
                        Text(preferences.tr("Folder", "Folder"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(6)
                }

                Button {
                    triggerImportZip()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.zipper")
                            .font(.system(size: 10, weight: .semibold))
                        Text(preferences.tr(".zip", ".zip"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 5)

            // Quick Strip: PC Sync (Wi-Fi/4G) + Share :5500 + Developer Power Tools
            HStack(spacing: 5) {
                Button {
                    onCloseDrawer()
                    onOpenPCSyncSheet()
                } label: {
                    HStack(spacing: 4) {
                        if pcSync?.isConnected == true {
                            Circle().fill(Color.green).frame(width: 5.5, height: 5.5)
                        } else {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        Text(pcSync?.isConnected == true
                             ? (pcSync?.transportMode == .wifiLAN ? "Wi-Fi" : "4G/5G")
                             : "PC Sync")
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background((pcSync?.isConnected == true) ? Color.green.opacity(0.18) : Color(hex: palette.currentLineBackground))
                    .foregroundColor((pcSync?.isConnected == true) ? .green : Color(hex: palette.foreground))
                    .cornerRadius(6)
                }

                Button {
                    onCloseDrawer()
                    onOpenLiveShareSheet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(liveServer.isShareLinkEnabled ? "Share (\(liveServer.sharedViewerCount))" : "Share :\(liveServer.port)")
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background(liveServer.isShareLinkEnabled ? Color.green.opacity(0.18) : Color(hex: palette.currentLineBackground))
                    .foregroundColor(liveServer.isShareLinkEnabled ? .green : Color(hex: palette.foreground))
                    .cornerRadius(6)
                }

                Button {
                    onCloseDrawer()
                    onOpenPowerToolsSheet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Tools")
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.accent))
                    .cornerRadius(6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            if let banner = workspace.statusBannerMessage, !banner.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundColor(.green)
                    Text(banner)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        workspace.statusBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.14))
                .cornerRadius(6)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(workspace.fileTree) { node in
                        FileNodeRow(
                            node: node,
                            depth: 0,
                            workspace: workspace,
                            activeURL: workspace.activeTabID,
                            palette: palette,
                            onSelectFile: { url in
                                if url.pathExtension.lowercased() == "zip" {
                                    extractZipAsync(at: url)
                                } else {
                                    workspace.openFile(at: url)
                                    onCloseDrawer()
                                }
                            },
                            onExtractZip: { url in
                                extractZipAsync(at: url)
                            },
                            onNewFileInDir: { dir in
                                targetParentDir = dir
                                newItemName = ""
                                showNewFileAlert = true
                            },
                            onNewFolderInDir: { dir in
                                targetParentDir = dir
                                newItemName = ""
                                showNewFolderAlert = true
                            },
                            onRename: { url in
                                renameText = url.lastPathComponent
                                renameTargetURL = url
                                showRenameAlert = true
                            },
                            onDelete: { url in
                                workspace.deleteItem(at: url)
                            },
                            onRestoreDeleted: { url in
                                workspace.restoreDeletedFile(at: url)
                            },
                            onDismissDeleted: { url in
                                workspace.dismissDeletedGhost(at: url)
                            }
                        )
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 12)
            }
        }
    }
}
