import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ImportFolderHereKey: EnvironmentKey {
    static let defaultValue: ((String)->Void)? = nil
}
private struct WorkspaceDropPathKey: EnvironmentKey {
    static let defaultValue: String? = nil
}
extension EnvironmentValues {
    var importFolderHere: ((String)->Void)? {
        get { self[ImportFolderHereKey.self] }
        set { self[ImportFolderHereKey.self] = newValue }
    }
    var workspaceDropPath: String? {
        get { self[WorkspaceDropPathKey.self] }
        set { self[WorkspaceDropPathKey.self] = newValue }
    }
}

private struct FolderDropTarget: ViewModifier {
    let folder: String?
    let accent: Color
    @Environment(\.workspaceDropPath) var hovered
    @ViewBuilder func body(content: Content) -> some View {
        if let folder {
            content
                .background(FolderDropMarker(path:folder))
                .background(hovered == folder ? accent.opacity(0.22) : Color.clear)
                .overlay(RoundedRectangle(cornerRadius:7).stroke(hovered == folder ? accent : .clear,lineWidth:1.5).allowsHitTesting(false))
        } else { content }
    }
}

struct FileNodeRow: View {
    let node: FileNode
    let depth: Int
    @ObservedObject var workspace: WorkspaceManager
    let activeURL: URL?
    let palette: IDEColorPalette
    let onSelectFile: (URL) -> Void
    let onExtractZip: (URL) -> Void
    let onNewFileInDir: (URL) -> Void
    let onNewFolderInDir: (URL) -> Void
    let onRename: (URL) -> Void
    let onDelete: (URL) -> Void
    let onRestoreDeleted: (URL) -> Void
    let onDismissDeleted: (URL) -> Void

    @State private var isExpanded: Bool = true
    @Environment(\.workspaceDropPath) var dropPath
    @Environment(\.importFolderHere) var importFolder

    private var itemDiffStatus: WorkspaceFileDiffStatus {
        if node.isDirectory {
            return workspace.folderDiffStatus(for: node)
        }
        return workspace.diffStatus(for: node.url, isDeletedGhost: node.isDeletedGhost)
    }

    private var itemTitleColor: Color {
        if let hex = itemDiffStatus.colorHex(isDark: palette.isDark) {
            return Color(hex: hex)
        }
        return Color(hex: palette.foreground)
    }

    var body: some View {
        let isSelected = activeURL.map {
            WorkspaceManager.canonicalPath($0) == WorkspaceManager.canonicalPath(node.url)
        } ?? false
        VStack(alignment: .leading, spacing: 1) {
            Button {
                if node.isDirectory {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } else if node.isDeletedGhost {
                    onRestoreDeleted(node.url)
                } else {
                    onSelectFile(node.url)
                }
            } label: {
                HStack(spacing: 6) {
                    if node.isDirectory {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .frame(width: 12)
                        Image(systemName: "folder")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(Color(hex: palette.accent))
                    } else {
                        Spacer().frame(width: 12)
                        FileLanguageIconView(language: node.language, fileName: node.name, size: 15)
                            .opacity(node.isDeletedGhost ? 0.55 : 1.0)
                    }

                    Text(node.name)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundColor(itemTitleColor)
                        .strikethrough(itemDiffStatus.isStrikethrough, color: itemTitleColor)
                        .truncationMode(.middle)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if node.isDirectory {
                        if let hex = itemDiffStatus.colorHex(isDark: palette.isDark) {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 6, height: 6)
                                .padding(.trailing, 2)
                        }
                    } else {
                        if node.isDeletedGhost {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(itemTitleColor)
                        }

                        if let badge = itemDiffStatus.badgeText {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(itemTitleColor)
                                .frame(minWidth: 12, alignment: .trailing)
                        }
                    }
                }
                .padding(.leading, CGFloat(min(depth, 6) * 12))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
                .background(isSelected ? Color(hex: palette.currentLineBackground) : Color.clear)
                .cornerRadius(6)
            }
            .background {
                if !node.isDirectory, !node.isDeletedGhost,
                   let parent = workspace.relativePathIfInsideRoot(node.url.deletingLastPathComponent()) {
                    FolderDropMarker(path: parent).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .modifier(FolderDropTarget(folder: node.isDirectory && !node.isDeletedGhost ? workspace.relativePathIfInsideRoot(node.url) : nil,
                                       accent: Color(hex: palette.accent)))
            .task(id:dropPath) {
                guard node.isDirectory, !isExpanded, !node.isDeletedGhost,
                      let dropPath, dropPath == workspace.relativePathIfInsideRoot(node.url) else { return }
                try? await Task.sleep(nanoseconds:550_000_000)
                if !Task.isCancelled { isExpanded = true }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .contextMenu {
                if node.isDeletedGhost {
                    Button { onRestoreDeleted(node.url) } label: {
                        Label(L10n.tr("Khôi phục File vừa xóa", "Restore deleted file"), systemImage: "arrow.uturn.backward")
                    }
                    Button { onDismissDeleted(node.url) } label: {
                        Label(L10n.tr("Ẩn khỏi danh sách xóa", "Hide from deleted files"), systemImage: "eye.slash")
                    }
                } else {
                    if node.isDirectory {
                        if let importFolder, let path = workspace.relativePathIfInsideRoot(node.url) {
                            Button { importFolder(path) } label: {
                                Label(L10n.tr("Nhập thư mục vào đây","Import folder here"),systemImage:"folder.badge.plus")
                            }
                        }
                        Button { onNewFileInDir(node.url) } label: { Label(L10n.tr("Tạo File trong này", "Create file here"), systemImage: "doc.badge.plus") }
                        Button { onNewFolderInDir(node.url) } label: { Label(L10n.tr("Tạo Thư mục con", "New subfolder"), systemImage: "folder.badge.plus") }
                    } else if node.url.pathExtension.lowercased() == "zip" {
                        Button { onExtractZip(node.url) } label: { Label(L10n.tr("Giải nén .zip tại đây", "Extract ZIP here"), systemImage: "archivebox.fill") }
                    }
                    Button { onRename(node.url) } label: { Label(L10n.tr("Đổi tên", "Rename"), systemImage: "pencil") }
                    Button(role: .destructive) { onDelete(node.url) } label: { Label(L10n.tr("Xóa", "Delete"), systemImage: "trash") }
                }
            }

            if node.isDirectory, isExpanded, let children = node.children {
                ForEach(children) { child in
                    FileNodeRow(
                        node: child,
                        depth: depth + 1,
                        workspace: workspace,
                        activeURL: activeURL,
                        palette: palette,
                        onSelectFile: onSelectFile,
                        onExtractZip: onExtractZip,
                        onNewFileInDir: onNewFileInDir,
                        onNewFolderInDir: onNewFolderInDir,
                        onRename: onRename,
                        onDelete: onDelete,
                        onRestoreDeleted: onRestoreDeleted,
                        onDismissDeleted: onDismissDeleted
                    )
                }
            }
        }
    }
}
