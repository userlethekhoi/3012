import SwiftUI

public struct CommandPaletteSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    var commands: [(title: String, icon: String, action: () -> Void)]
    @Environment(\.dismiss) private var dismiss

    private enum Scope { case all, commands, files }
    @State private var scope: Scope = .all
    @State private var query: String = ""
    @State private var pendingDismissAction: (() -> Void)? = nil

    public init(
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        commands: [(title: String, icon: String, action: () -> Void)]
    ) {
        self.workspace = workspace
        self.preferences = preferences
        self.commands = commands
    }

    public var body: some View {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches: (String) -> Bool = { text in
            terms.allSatisfy { text.localizedStandardContains($0) }
        }
        let filteredCommands = commands.filter { scope != .files && matches($0.title) }
        let filteredFiles: [URL] = scope == .commands ? [] :
            workspace.flattenFiles(in: workspace.fileTree).filter {
                terms.isEmpty || matches(workspace.relativePath(for: $0))
            }

        CompatibleNavigationContainer {
            List {
                IDESectionTabs(selection: $scope, items: [
                    (Scope.all, "square.grid.2x2", preferences.tr("Tất cả", "All")),
                    (Scope.commands, "command", preferences.tr("Lệnh", "Commands")),
                    (Scope.files, "doc", preferences.tr("Tệp", "Files")),
                ])
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                if filteredCommands.isEmpty && filteredFiles.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.title2).foregroundColor(.secondary)
                        Text(preferences.tr("Không có kết quả", "No results"))
                        Button(preferences.tr("Đặt lại", "Reset")) {
                            query = ""
                            scope = .all
                        }.buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity).padding()
                }
                if !filteredCommands.isEmpty {
                    Section(preferences.tr("Lệnh IDE", "IDE Commands", zh: "IDE 命令", ja: "IDE コマンド", ko: "IDE 명령", ru: "Команды IDE", es: "Comandos del IDE")) {
                        ForEach(Array(filteredCommands.enumerated()), id: \.offset) { _, cmd in
                            Button {
                                pendingDismissAction = cmd.action
                                dismiss()
                            } label: {
                                Label(cmd.title, systemImage: cmd.icon)
                            }
                        }
                    }
                }

                if !filteredFiles.isEmpty {
                    Section(preferences.tr("Mở nhanh", "Quick Open Files", zh: "快速打开文件", ja: "クイックオープン", ko: "빠른 파일 열기", ru: "Быстрое открытие", es: "Apertura Rápida")) {
                        ForEach(filteredFiles, id: \.path) { url in
                            Button {
                                let target = url
                                pendingDismissAction = { workspace.openFile(at: target) }
                                dismiss()
                            } label: {
                                let parent = (workspace.relativePath(for: url) as NSString).deletingLastPathComponent
                                Label {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(url.lastPathComponent).foregroundColor(.primary)
                                        if !parent.isEmpty {
                                            Text(parent).font(.caption).foregroundColor(.secondary)
                                        }
                                    }
                                    .lineLimit(1).truncationMode(.middle)
                                } icon: {
                                    Image(systemName: CodeLanguage.detect(from: url).systemIcon)
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: preferences.tr("Gõ tên lệnh hoặc tên file...", "Type a command or file name..."))
            .navigationTitle(preferences.tr("Bảng lệnh", "Command palette"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(preferences.tr("Đóng", "Close", zh: "关闭", ja: "閉じる", ko: "닫기", ru: "Закрыть", es: "Cerrar")) { dismiss() }
                }
            }
            .onDisappear {
                guard let action = pendingDismissAction else { return }
                pendingDismissAction = nil
                guard !appInteractions.isLocked() else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    guard !appInteractions.isLocked() else { return }
                    action()
                }
            }
        }
    }
}
