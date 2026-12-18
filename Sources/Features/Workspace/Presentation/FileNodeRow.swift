import SwiftUI
import UIKit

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
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Color(hex: palette.accent))
                    } else {
                        Spacer().frame(width: 12)
                        FileLanguageIconView(language: node.language, fileName: node.name, size: 12.5)
                            .opacity(node.isDeletedGhost ? 0.55 : 1.0)
                    }

                    Text(node.name)
                        .font(.system(size: 12.5, weight: isSelected ? .bold : .regular))
                        .foregroundColor(itemTitleColor)
                        .strikethrough(itemDiffStatus.isStrikethrough, color: itemTitleColor)
                        .lineLimit(1)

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
                .padding(.leading, CGFloat(depth * 13))
                .padding(.vertical, 5)
                .padding(.horizontal, 5)
                .background(isSelected ? Color(hex: palette.currentLineBackground) : Color.clear)
                .cornerRadius(6)
            }
            .contextMenu {
                if node.isDeletedGhost {
                    Button { onRestoreDeleted(node.url) } label: {
                        Label("Khôi phục File vừa xóa", systemImage: "arrow.uturn.backward")
                    }
                    Button { onDismissDeleted(node.url) } label: {
                        Label("Ẩn khỏi danh sách xóa", systemImage: "eye.slash")
                    }
                } else {
                    if node.isDirectory {
                        Button { onNewFileInDir(node.url) } label: { Label("Tạo File trong này", systemImage: "doc.badge.plus") }
                        Button { onNewFolderInDir(node.url) } label: { Label("Tạo Thư mục con", systemImage: "folder.badge.plus") }
                    } else if node.url.pathExtension.lowercased() == "zip" {
                        Button { onExtractZip(node.url) } label: { Label("Giải nén .zip tại đây", systemImage: "archivebox.fill") }
                    }
                    Button { onRename(node.url) } label: { Label("Đổi tên", systemImage: "pencil") }
                    Button(role: .destructive) { onDelete(node.url) } label: { Label("Xóa", systemImage: "trash") }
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
