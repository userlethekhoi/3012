import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 1. Explorer Section
    @ViewBuilder
    func explorerSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            Button { showProjectFiles = true } label: {
                HStack {
                    Image(systemName: "folder").foregroundColor(Color(hex: palette.foreground))
                    Text(preferences.tr("Quản lý tệp", "File manager", zh:"文件管理", ja:"ファイル管理", ko:"파일 관리", ru:"Файлы", es:"Gestor de archivos"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption)
                }.foregroundColor(Color(hex: palette.foreground)).frame(minHeight:44)
                    .padding(.horizontal,12)
                    .background(Color(hex: palette.foreground).opacity(0.055), in: RoundedRectangle(cornerRadius:12, style:.continuous))
                    .padding(.horizontal,10).padding(.vertical,8).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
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
                    HStack(spacing: 5) {
                        Text(workspace.workspaceDisplayName)
                            .font(.headline).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2.weight(.medium))
                    }
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }

                Menu {
                    Button {
                        targetParentDir = workspace.rootURL
                        newItemName = ""
                        showNewFileAlert = true
                    } label: {
                        Label(L10n.tr("Tệp mới", "New file", zh: "新建文件", ja: "新規ファイル", ko: "새 파일", ru: "Новый файл", es: "Archivo nuevo"), systemImage: "doc.badge.plus")
                    }
                    Button {
                        targetParentDir = workspace.rootURL
                        newItemName = ""
                        showNewFolderAlert = true
                    } label: {
                        Label(L10n.tr("Thư mục mới", "New folder", zh: "新建文件夹", ja: "新規フォルダ", ko: "새 폴더", ru: "Новая папка", es: "Nueva carpeta"), systemImage: "folder.badge.plus")
                    }
                    Divider()
                    Button { triggerOpenSingleFile() } label: {
                        Label(preferences.tr("Mở tệp", "Open file"), systemImage: "arrow.up.doc")
                    }
                    Button { triggerOpenFolder() } label: {
                        Label(preferences.tr("Mở Thư mục trên máy (Folder)...", "Open Folder on Device (Folder)..."), systemImage: "folder")
                    }
                    Button { triggerImportZip() } label: {
                        Label(preferences.tr("Nhập & Tự giải nén .zip...", "Import & Auto-Extract .zip..."), systemImage: "doc.zipper")
                    }
                } label: {
                    Image(systemName: "plus").font(.body.weight(.medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.tr("Tạo hoặc mở tệp", "Create or open files", zh: "创建或打开文件", ja: "作成または開く", ko: "파일 만들기 또는 열기", ru: "Создать или открыть файл", es: "Crear o abrir archivos"))

                Menu {
                    Button {
                        workspace.reloadTree()
                        workspace.refreshAvailableWorkspaces()
                    } label: {
                        Label(L10n.tr("Làm mới", "Refresh", zh: "刷新", ja: "更新", ko: "새로 고침", ru: "Обновить", es: "Actualizar"), systemImage: "arrow.clockwise")
                    }
                    Button {
                        onCloseDrawer()
                        onOpenPCSyncSheet()
                    } label: {
                        Label(pcSync?.isConnected == true ? (pcSync?.transportMode == .wifiLAN ? "PC Sync · Wi-Fi" : "PC Sync · 4G/5G") : "PC Sync", systemImage: "desktopcomputer")
                    }
                    Button {
                        onCloseDrawer()
                        onOpenLiveShareSheet()
                    } label: {
                        Label(liveServer.isShareLinkEnabled ? "Live Share · \(liveServer.sharedViewerCount)" : "Live Share · :\(liveServer.port)", systemImage: "dot.radiowaves.left.and.right")
                    }
                    Button {
                        onCloseDrawer()
                        onOpenPowerToolsSheet()
                    } label: {
                        Label(L10n.tr("Công cụ", "Tools"), systemImage: "wrench.and.screwdriver")
                    }
                    if workspace.totalDecoratedFilesCount > 0 {
                        Divider()
                        Button { workspace.resetDiffBaselineToCurrentDisk() } label: {
                            Label(L10n.tr("Đặt trạng thái hiện tại làm mốc chuẩn (Xóa dấu U/A/M/D)", "Set current state as baseline and clear U/A/M/D markers"), systemImage: "checkmark.seal")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.tr("Công cụ", "Tools"))
            }
            .foregroundColor(Color(hex: palette.foreground))
            .padding(.leading, 12)
            Divider()

            if let banner = workspace.statusBannerMessage, !banner.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(hex: palette.foreground))
                    Text(banner)
                        .font(.caption)
                        .foregroundColor(Color(hex: palette.foreground))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                    Button {
                        workspace.statusBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.medium))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(width: 36, height: 44).contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(6)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if workspace.isPreparingFolder || (workspace.isScanningTree && workspace.fileTree.isEmpty) {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 28)
                    } else if workspace.fileTree.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "folder").font(.title)
                            Text(L10n.tr("Thư mục trống", "Empty folder", zh: "空文件夹", ja: "空のフォルダ", ko: "빈 폴더", ru: "Пустая папка", es: "Carpeta vacía")).font(.subheadline)
                            Button { triggerOpenFolder() } label: {
                                Label(preferences.tr("Mở Thư mục trên máy (Folder)...", "Open Folder on Device (Folder)..."), systemImage: "folder.badge.plus")
                                    .font(.callout).multilineTextAlignment(.center).frame(minHeight: 44)
                            }
                        }.foregroundColor(Color(hex: palette.foreground)).frame(maxWidth: .infinity).padding(.vertical, 28)
                    }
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
                                workspace.afterBaseline {
                                    guard !vaultService.isLocked else { return }
                                    workspace.deleteItem(at: url)
                                }
                            },
                            onRestoreDeleted: { url in
                                workspace.afterBaseline {
                                    guard !vaultService.isLocked else { return }
                                    workspace.restoreDeletedFile(at: url)
                                }
                            },
                            onDismissDeleted: { url in
                                workspace.afterBaseline {
                                    guard !vaultService.isLocked else { return }
                                    workspace.dismissDeletedGhost(at: url)
                                }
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
