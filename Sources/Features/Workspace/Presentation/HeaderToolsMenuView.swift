import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

struct HeaderToolsMenuView: View, Equatable {
    let appLanguage: AppLanguage
    let hasActiveFile: Bool
    let activeLanguageBadge: String
    let enableCodeCompletion: Bool
    let enableLiveDiagnostics: Bool
    let formatOnSave: Bool
    let liveServerRunning: Bool
    let liveServerPort: UInt16
    let isShareLinkEnabled: Bool
    let sharedViewerCount: Int
    let sshConnected: Bool
    let pcSyncConnected: Bool
    let pcSyncTransportLabel: String
    let githubLogin: String
    let isFullScreenZen: Bool
    let foregroundHex: String
    let accentHex: String

    let onOpenConnectionsHub: () -> Void
    let onCommandPalette: () -> Void
    let onSaveSnapshot: () -> Void
    let onSymbolOutline: () -> Void
    let onTimeline: () -> Void
    let onOpenCodeSnap: () -> Void
    let onOpenInlineAIEdit: () -> Void
    let onOpenServerKiosk: () -> Void
    let onOpenAIAgentChat: () -> Void
    let onOpenLocalAIAccountHub: () -> Void
    let onOpenAIArena: () -> Void
    let onOpenSkillHub: () -> Void
    let onOpenGitHubPRs: () -> Void
    let onSetCodeCompletion: (Bool) -> Void
    let onSetLiveDiagnostics: (Bool) -> Void
    let onSetFormatOnSave: (Bool) -> Void
    let onLanguagePicker: () -> Void
    let onFormatDocument: () -> Void
    let onToggleFullScreenZen: () -> Void
    let onOpenSafari: () -> Void
    let onOpenLiveShare: () -> Void
    let onOpenSplitPreview: () -> Void
    let onToggleTerminal: () -> Void
    let onOpenFindBar: () -> Void
    let onOpenPCSync: () -> Void
    let onOpenGitHub: () -> Void
    let onOpenPowerTools: () -> Void
    let onScaffoldStarter: (ProjectStarterKind) -> Void
    let onOpenDaemonManager: () -> Void
    let onOpenTheos: () -> Void
    let onOpenXtool: () -> Void
    let onPickFile: () -> Void
    let onPickFolder: () -> Void
    let onPickZip: () -> Void
    let onExportZip: () -> Void
    let onOpenThemeStudio: () -> Void
    let onSelectLanguage: (AppLanguage) -> Void
    let onOpenSettings: () -> Void
    let onOpenV7Studio: (V7StudioSheetRoute) -> Void
    let tr: (String, String, String?, String?, String?, String?, String?) -> String
    let langDisplayName: (AppLanguage) -> String

    static func == (lhs: HeaderToolsMenuView, rhs: HeaderToolsMenuView) -> Bool {
        lhs.appLanguage == rhs.appLanguage &&
        lhs.hasActiveFile == rhs.hasActiveFile &&
        lhs.activeLanguageBadge == rhs.activeLanguageBadge &&
        lhs.enableCodeCompletion == rhs.enableCodeCompletion &&
        lhs.enableLiveDiagnostics == rhs.enableLiveDiagnostics &&
        lhs.formatOnSave == rhs.formatOnSave &&
        lhs.liveServerRunning == rhs.liveServerRunning &&
        lhs.liveServerPort == rhs.liveServerPort &&
        lhs.isShareLinkEnabled == rhs.isShareLinkEnabled &&
        lhs.sharedViewerCount == rhs.sharedViewerCount &&
        lhs.sshConnected == rhs.sshConnected &&
        lhs.pcSyncConnected == rhs.pcSyncConnected &&
        lhs.pcSyncTransportLabel == rhs.pcSyncTransportLabel &&
        lhs.githubLogin == rhs.githubLogin &&
        lhs.isFullScreenZen == rhs.isFullScreenZen &&
        lhs.foregroundHex == rhs.foregroundHex &&
        lhs.accentHex == rhs.accentHex
    }

    @State private var presented = false
    @State private var pending: (() -> Void)?

    var body: some View {
        Button { presented = true } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis.circle")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(Color(hex: foregroundHex))
                    .frame(width: 44, height: 44)
                if liveServerRunning || isShareLinkEnabled {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                        .offset(x: -7, y: 9)
                }
            }
        }
        .accessibilityLabel(toolsTitle)
        .sheet(isPresented: $presented, onDismiss: {
            // Finish dismissing before callbacks present the IDE's next sheet.
            let run = pending
            pending = nil
            run?()
        }) {
            WorkspaceToolBrowser(
                commands: commands, hasActiveFile: hasActiveFile, title: toolsTitle,
                recentTitle: tr("Gần đây", "Recent", "最近", "最近", "최근", "Недавние", "Recientes")
            ) { command in
                pending = command.run
                presented = false
            }
        }
    }

    private var toolsTitle: String {
        tr("Công cụ", "Tools", "工具", "ツール", "도구", "Инструменты", "Herramientas")
    }

    private var commands: [WorkspaceTool] {
        var list: [WorkspaceTool] = []
        var category = ToolGroup(id: "quick", title: toolsTitle, icon: "command")
        func add(_ id: String, _ name: String, _ icon: String, enabled: Bool? = nil, _ run: @escaping () -> Void) {
            list.append(WorkspaceTool(id: id, group: category, name: name, icon: icon, enabled: enabled, run: run))
        }
        add("onCommandPalette", tr("Command Palette", "Command Palette", nil, nil, nil, nil, nil), "command", onCommandPalette)
        category = ToolGroup(id: "editor", title: tr("Soạn thảo", "Editor", "编辑器", "エディタ", "편집기", "Редактор", "Editor"), icon: "text.cursor")
        add("onOpenV7StudioeditorProToolsinitialTab0", tr("Editor Pro (Tìm/Thay, Marks, Fold, Vim)", "Editor Pro (Search, Marks, Fold, Vim)", nil, nil, nil, nil, nil), "text.magnifyingglass") { [self] in onOpenV7Studio(.editorProTools(initialTab: 0)) }
        add("onOpenV7StudioeditorProToolsinitialTab2", tr("Fold, Sticky Scroll, Colors & Vim", "Fold, Sticky Scroll, Colors & Vim", nil, nil, nil, nil, nil), "paintpalette") { [self] in onOpenV7Studio(.editorProTools(initialTab: 2)) }
        add("onOpenV7StudiodualSplitEditor", tr("Dual-File Split Editor", "Dual-File Split Editor", nil, nil, nil, nil, nil), "rectangle.split.2x1") { [self] in onOpenV7Studio(.dualSplitEditor) }
        add("onOpenFindBar", tr("Tìm kiếm & Thay thế", "Find & Replace", nil, nil, nil, nil, nil), "magnifyingglass", onOpenFindBar)
        add("onFormatDocument", tr("Format Document", "Format Document", nil, nil, nil, nil, nil), "text.alignleft", onFormatDocument)
        add("onSymbolOutline", tr("Danh sách Hàm / Class", "Symbol Outline", nil, nil, nil, nil, nil), "list.bullet.indent", onSymbolOutline)
        add("onTimeline", tr("Lịch sử Phiên bản (Timeline)", "File Version Timeline", nil, nil, nil, nil, nil), "clock.arrow.circlepath", onTimeline)
        add("onLanguagePicker", tr("Ngôn ngữ Code", "Language Mode", nil, nil, nil, nil, nil) + " (\(activeLanguageBadge))", "chevron.left.forwardslash.chevron.right", onLanguagePicker)
        add("onSetCodeCompletion", tr("Gợi ý Code (IntelliSense)", "Smart IntelliSense", nil, nil, nil, nil, nil), "text.cursor", enabled: enableCodeCompletion) { [self] in onSetCodeCompletion(!enableCodeCompletion) }
        add("onSetLiveDiagnostics", tr("Báo lỗi trực tiếp", "Inline Diagnostics", nil, nil, nil, nil, nil), "exclamationmark.triangle", enabled: enableLiveDiagnostics) { [self] in onSetLiveDiagnostics(!enableLiveDiagnostics) }
        add("onSetFormatOnSave", tr("Tự Format khi Lưu/Chạy", "Auto-Format on Save", nil, nil, nil, nil, nil), "arrow.triangle.2.circlepath", enabled: formatOnSave) { [self] in onSetFormatOnSave(!formatOnSave) }
        category = ToolGroup(id: "project", title: tr("Dự án", "Project", "项目", "プロジェクト", "프로젝트", "Проект", "Proyecto"), icon: "folder")
        add("onPickFile", tr("Mở File lẻ (Files)...", "Open File...", nil, nil, nil, nil, nil), "arrow.up.doc", onPickFile)
        add("onPickFolder", tr("Mở Thư mục (Folder)...", "Open Folder...", nil, nil, nil, nil, nil), "folder.badge.plus", onPickFolder)
        add("onPickZip", tr("Nhập & Giải nén .zip...", "Import .zip...", nil, nil, nil, nil, nil), "doc.zipper", onPickZip)
        add("onExportZip", tr("Xuất Dự án .zip", "Export Workspace .zip", nil, nil, nil, nil, nil), "square.and.arrow.up", onExportZip)
        add("onSaveSnapshot", tr("Lưu File & Tạo Mốc Lịch Sử", "Save & Record Snapshot", nil, nil, nil, nil, nil), "externaldrive.badge.checkmark", onSaveSnapshot)
        add("onScaffoldStartermodernWebLanding", L10n.tr("Web trực tiếp HTML/CSS/JS", "Web HTML/CSS/JS Live"), "globe") { [self] in onScaffoldStarter(.modernWebLanding) }
        add("onScaffoldStartercppCompetitive", L10n.tr("Thi đấu C++20", "C++20 Competitive"), "chevron.left.forwardslash.chevron.right") { [self] in onScaffoldStarter(.cppCompetitive) }
        add("onScaffoldStarterpythonAutomation", L10n.tr("Tự động hóa Python 3.12", "Python 3.12 Automation"), "terminal") { [self] in onScaffoldStarter(.pythonAutomation) }
        add("onScaffoldStartermarkdownDocs", L10n.tr("Tài liệu Markdown + Mermaid", "Markdown + Mermaid Docs"), "doc.richtext") { [self] in onScaffoldStarter(.markdownDocs) }
        category = ToolGroup(id: "run", title: tr("Chạy và kiểm thử", "Run & Test", "运行与测试", "実行とテスト", "실행 및 테스트", "Запуск и тесты", "Ejecución y pruebas"), icon: "play")
        add("onToggleTerminal", sshConnected ? tr("Mở SSH PTY Terminal", "Open SSH PTY Terminal", nil, nil, nil, nil, nil) : tr("Mở Terminal (SwiftTerm)", "Open Terminal (SwiftTerm)", nil, nil, nil, nil, nil), "terminal", onToggleTerminal)
        add("onOpenV7StudiodebugTestOpsinitialTab0", tr("Debug & Test (DAP, Tests, Logs, CP)", "Debug & Test (DAP, Tests, Logs, CP)", nil, nil, nil, nil, nil), "ant") { [self] in onOpenV7Studio(.debugTestOps(initialTab: 0)) }
        add("onOpenV7StudiodebugTestOpsinitialTab2", tr("Live Log Tail & CP Stress Tester", "Live Log Tail & CP Stress Tester", nil, nil, nil, nil, nil), "doc.text.magnifyingglass") { [self] in onOpenV7Studio(.debugTestOps(initialTab: 2)) }
        add("onOpenTheos", tr("Theos Tweak (.deb / .dylib)", "Theos Tweak Builder", nil, nil, nil, nil, nil), "hammer.fill", onOpenTheos)
        add("onOpenXtool", tr("xtool Studio (.ipa / .dylib)", "xtool Studio", nil, nil, nil, nil, nil), "cube.transparent.fill", onOpenXtool)
        add("onOpenServerKiosk", tr("iPhone Server Kiosk & Webhook Inspector", "iPhone Server Kiosk & Webhook Inspector", nil, nil, nil, nil, nil), "server.rack", onOpenServerKiosk)
        add("onOpenDaemonManager", tr( "Tác vụ JS Cục bộ & Bot Telegram", "Local JS Jobs & Telegram Bots", "本机 JS 任务与 Bot", "端末内 JS ジョブ＆Bot", "기기 내 JS 작업 & 봇", "Локальные JS-задачи и боты", "Tareas JS y Bots (Local)" ), "waveform.path.ecg", onOpenDaemonManager)
        category = ToolGroup(id: "preview", title: tr("Xem trước", "Preview", "预览", "プレビュー", "미리보기", "Просмотр", "Vista previa"), icon: "rectangle.on.rectangle")
        add("onOpenSplitPreview", tr("Split Preview & Web F12 Pro", "Split Preview & Web F12 Pro", nil, nil, nil, nil, nil), "rectangle.split.1x2", onOpenSplitPreview)
        add("onOpenSafari", tr("Mở localhost:\(liveServerPort) trên Safari", "Open localhost:\(liveServerPort) in Safari", nil, nil, nil, nil, nil), "safari", onOpenSafari)
        add("onOpenLiveShare", isShareLinkEnabled ? tr("Chia sẻ Live (BẬT • \(sharedViewerCount))", "Share Live (ON • \(sharedViewerCount))", nil, nil, nil, nil, nil) : tr("Chia sẻ Link Live (:\(liveServerPort))", "Share Live Link (:\(liveServerPort))", nil, nil, nil, nil, nil), "dot.radiowaves.left.and.right", onOpenLiveShare)
        add("onOpenCodeSnap", tr("SnapCode — Chụp ảnh Code", "SnapCode — Code Screenshot", nil, nil, nil, nil, nil), "camera.viewfinder", onOpenCodeSnap)
        category = ToolGroup(id: "git", title: tr("Git", "Git", "Git", "Git", "Git", "Git", "Git"), icon: "arrow.triangle.branch")
        add("onOpenGitHub", githubLogin.isEmpty ? tr("GitHub: Đăng nhập & Kho Repo", "GitHub: Sign In & Repos", nil, nil, nil, nil, nil) : tr("GitHub (@\(githubLogin)) • Repos & CI", "GitHub (@\(githubLogin)) • Repos & CI", nil, nil, nil, nil, nil), "arrow.triangle.branch", onOpenGitHub)
        add("onOpenGitHubPRs", tr("GitHub PR Review & Issues", "GitHub PR Review & Issues", nil, nil, nil, nil, nil), "arrow.triangle.pull", onOpenGitHubPRs)
        add("onOpenV7StudiogitProStudioinitialTab0", tr("Git Pro (Graph, Blame, Stash, Pair, Gist)", "Git Pro (Graph, Blame, Stash, Pair, Gist)", nil, nil, nil, nil, nil), "arrow.triangle.branch") { [self] in onOpenV7Studio(.gitProStudio(initialTab: 0)) }
        add("onOpenV7StudiogitProStudioinitialTab3", tr("LAN Live Pair Coding & Gist", "LAN Live Pair Coding & Gist", nil, nil, nil, nil, nil), "person.2") { [self] in onOpenV7Studio(.gitProStudio(initialTab: 3)) }
        category = ToolGroup(id: "remote", title: tr("Kết nối", "Connections", "连接", "接続", "연결", "Подключения", "Conexiones"), icon: "network")
        add("onOpenConnectionsHub", tr("Trung tâm Kết nối", "Connections Hub", nil, nil, nil, nil, nil), "network", onOpenConnectionsHub)
        add("onOpenPCSync", pcSyncConnected ? tr("Đồng bộ PC <-> Mobile (\(pcSyncTransportLabel))", "PC <-> Mobile Sync (\(pcSyncTransportLabel))", nil, nil, nil, nil, nil) : tr("Đồng bộ 2 chiều PC <-> Mobile", "2-Way PC <-> Mobile Sync", nil, nil, nil, nil, nil), "desktopcomputer", onOpenPCSync)
        add("onOpenV7StudiodevOpsCloudStudioinitialTab0", tr("DevOps & Cloud (Docker, VPS, DB, SFTP)", "DevOps & Cloud (Docker, VPS, DB, SFTP)", nil, nil, nil, nil, nil), "shippingbox") { [self] in onOpenV7Studio(.devOpsCloudStudio(initialTab: 0)) }
        add("onOpenV7StudiodevOpsCloudStudioinitialTab5", tr("Net Probe, JWT, Cron & Crypto Belt", "Net Probe, JWT, Cron & Crypto Belt", nil, nil, nil, nil, nil), "network") { [self] in onOpenV7Studio(.devOpsCloudStudio(initialTab: 5)) }
        add("onOpenV7StudiosecurityVaultSyncinitialTab0", tr("Security Vault (Face ID, Blur & Sync)", "Security Vault (Face ID, Blur & Sync)", nil, nil, nil, nil, nil), "lock.shield") { [self] in onOpenV7Studio(.securityVaultSync(initialTab: 0)) }
        add("onOpenV7StudiosecurityVaultSyncinitialTab1", tr("Secret Scanner & OSV.dev CVE Audit", "Secret Scanner & OSV.dev CVE Audit", nil, nil, nil, nil, nil), "exclamationmark.shield") { [self] in onOpenV7Studio(.securityVaultSync(initialTab: 1)) }
        category = ToolGroup(id: "agent", title: tr("AI Agent", "AI Agent", "AI 助手", "AI エージェント", "AI 에이전트", "ИИ-агент", "Agente IA"), icon: "bubble.left.and.bubble.right")
        add("onOpenAIAgentChat", tr("AI Agent Chat (Ask / Plan / Agent)", "AI Agent Chat (Ask / Plan / Agent)", nil, nil, nil, nil, nil), "bubble.left.and.bubble.right", onOpenAIAgentChat)
        add("onOpenInlineAIEdit", tr("Sửa nhanh AI tại chỗ (⌘K)", "Inline AI Edit (Cmd+K)", nil, nil, nil, nil, nil), "square.and.pencil", onOpenInlineAIEdit)
        add("onOpenV7StudioaiProIntelligence", tr("AI Pro (Swarm, Queue, Index, Usage)", "AI Pro (Swarm, Queue, Index, Usage)", nil, nil, nil, nil, nil), "square.stack.3d.up") { [self] in onOpenV7Studio(.aiProIntelligence) }
        add("onOpenLocalAIAccountHub", tr("Cấu hình tài khoản AI Local", "Local AI Account Hub", nil, nil, nil, nil, nil), "person.crop.circle.badge.checkmark", onOpenLocalAIAccountHub)
        add("onOpenAIArena", tr("AI Model Arena (So sánh 2 Model)", "AI Model Arena (Compare 2 Models)", nil, nil, nil, nil, nil), "square.split.2x1", onOpenAIArena)
        add("onOpenSkillHub", tr("Skill Hub (.3012/skills & Thư viện)", "Skill Hub (Catalog & Workspace)", nil, nil, nil, nil, nil), "square.stack.3d.up", onOpenSkillHub)
        category = ToolGroup(id: "tools", title: tr("Tiện ích", "Utilities", "实用工具", "ユーティリティ", "유틸리티", "Утилиты", "Utilidades"), icon: "wrench.and.screwdriver")
        add("onOpenV7StudiojupyterNotebook", tr("Jupyter Notebook (.ipynb)", "Jupyter Notebook (.ipynb)", nil, nil, nil, nil, nil), "book.closed") { [self] in onOpenV7Studio(.jupyterNotebook) }
        add("onOpenV7StudiohexAssetStudio", tr("Hex & Asset Studio (PNG/SVG/Bin)", "Hex & Asset Studio (PNG/SVG/Bin)", nil, nil, nil, nil, nil), "photo.on.rectangle") { [self] in onOpenV7Studio(.hexAssetStudio) }
        add("onOpenPowerTools", tr("Bộ Công Cụ Dev (CP / API / .env)", "Developer Power Tools", nil, nil, nil, nil, nil), "wrench.and.screwdriver.fill", onOpenPowerTools)
        add("onOpenV7StudioecosystemMarketplaceinitialTab0", tr("Marketplace, AI Gateway & Cloud Linux", "Marketplace, AI Gateway & Cloud Linux", nil, nil, nil, nil, nil), "bag") { [self] in onOpenV7Studio(.ecosystemMarketplace(initialTab: 0)) }
        add("onOpenV7StudioecosystemMarketplaceinitialTab3", tr("Project Showcase Card (PNG)", "Project Showcase Card (PNG)", nil, nil, nil, nil, nil), "photo") { [self] in onOpenV7Studio(.ecosystemMarketplace(initialTab: 3)) }
        category = ToolGroup(id: "settings", title: tr("Giao diện và cài đặt", "Appearance & Settings", "外观与设置", "外観と設定", "모양 및 설정", "Вид и настройки", "Aspecto y ajustes"), icon: "slider.horizontal.3")
        add("onToggleFullScreenZen", isFullScreenZen ? tr("Thoát Toàn Màn Hình", "Exit Full-Screen Zen", nil, nil, nil, nil, nil) : tr("Toàn Màn Hình (Zen)", "Full-Screen Zen Mode", nil, nil, nil, nil, nil), "arrow.up.left.and.arrow.down.right", onToggleFullScreenZen)
        add("onOpenThemeStudio", tr("Theme Studio", "Theme Studio", nil, nil, nil, nil, nil), "paintpalette", onOpenThemeStudio)
        add("onOpenV7StudioproductivityTourinitialTab0", tr("Walkthrough, Pomodoro & Tour 30s", "Walkthrough, Pomodoro & 30s Tour", nil, nil, nil, nil, nil), "play.rectangle") { [self] in onOpenV7Studio(.productivityTour(initialTab: 0)) }
        add("onOpenV7StudioproductivityTourinitialTab3", tr("iPadOS Pro, Drag & Drop & Shortcuts", "iPadOS Pro, Drag & Drop & Shortcuts", nil, nil, nil, nil, nil), "keyboard") { [self] in onOpenV7Studio(.productivityTour(initialTab: 3)) }
        add("onOpenSettings", tr("Theme, Font & Cài đặt", "Themes, Fonts & Settings", nil, nil, nil, nil, nil), "slider.horizontal.3", onOpenSettings)
        let language = tr("Ngôn ngữ App", "App Language", "应用语言", "アプリ言語", "앱 언어", "Язык приложения", "Idioma de la app")
        for lang in AppLanguage.allCases {
            add("language-\(lang.shortBadge)", "\(language) · \(langDisplayName(lang))", appLanguage == lang ? "checkmark" : "globe") { [self] in
                onSelectLanguage(lang)
            }
        }
        return list
    }
}

private struct ToolGroup: Identifiable {
    let id, title, icon: String
}

private struct WorkspaceTool: Identifiable {
    let id: String
    let group: ToolGroup
    let name, icon: String
    let enabled: Bool?
    let run: () -> Void

    var needsFile: Bool {
        switch id {
        case "onLanguagePicker", "onOpenCodeSnap", "onSymbolOutline", "onTimeline",
             "onSaveSnapshot", "onOpenFindBar", "onFormatDocument", "onOpenInlineAIEdit":
            return true
        default: return false
        }
    }

    var isStarter: Bool { id.hasPrefix("onScaffoldStarter") }
    var isLanguage: Bool { id.hasPrefix("language-") }

    func matches(_ query: String) -> Bool {
        let text = group.title + " " + name + " " + id
        return query.split(whereSeparator: { $0.isWhitespace }).allSatisfy { text.localizedStandardContains(String($0)) }
    }
}

private struct WorkspaceToolBrowser: View {
    let commands: [WorkspaceTool]
    let hasActiveFile: Bool
    let title, recentTitle: String
    let select: (WorkspaceTool) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("3012.tools.recent.v1") private var recentIDs = ""
    @State private var filter = ""
    private var search: String { filter.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var templatesTitle: String {
        L10n.tr("Tạo từ mẫu", "Create from template", zh: "从模板创建", ja: "テンプレートから作成", ko: "템플릿에서 만들기", ru: "Создать из шаблона", es: "Crear desde plantilla")
    }

    private var groups: [ToolGroup] {
        var seen = Set<String>()
        return commands.compactMap { item in
            guard item.group.id != "quick", seen.insert(item.group.id).inserted else { return nil }
            return item.group
        }
    }

    private var recent: [WorkspaceTool] {
        recentIDs.split(separator: ",").compactMap { key in commands.first { $0.id == key } }
    }

    var body: some View {
        NavigationView {
            List {
                if !search.isEmpty {
                    let matches = commands.filter { $0.matches(search) }
                    if matches.isEmpty {
                        Label(L10n.tr("Không có kết quả", "No results"), systemImage: "magnifyingglass")
                            .foregroundColor(.secondary)
                    }
                    ForEach(matches) { row($0, showGroup: true) }
                } else {
                    Section {
                        ForEach(commands.filter { $0.group.id == "quick" }) { row($0) }
                    }
                    if !recent.isEmpty {
                        Section(recentTitle) { ForEach(recent) { row($0, showGroup: true) } }
                    }
                    Section {
                        ForEach(groups) { group in
                            NavigationLink {
                                groupPage(group)
                            } label: {
                                Label(group.title, systemImage: group.icon)
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(title))
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: { Label(L10n.tr("Đóng", "Close"), systemImage: "xmark") }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func groupPage(_ group: ToolGroup) -> some View {
        let items = commands.filter { $0.group.id == group.id }
        let starters = items.filter(\.isStarter)
        let languages = items.filter(\.isLanguage)
        return List {
            Section {
                ForEach(items.filter { !$0.isStarter && !$0.isLanguage }) { row($0) }
            }
            if !starters.isEmpty {
                Section(templatesTitle) { ForEach(starters) { row($0) } }
            }
            if !languages.isEmpty {
                Section(L10n.tr("Ngôn ngữ App", "App Language", zh: "应用语言", ja: "アプリ言語", ko: "앱 언어", ru: "Язык приложения", es: "Idioma de la app")) {
                    ForEach(languages) { row($0) }
                }
            }
        }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { dismiss() } label: { Label(L10n.tr("Đóng", "Close"), systemImage: "xmark") }
            }
        }
    }

    private func row(_ item: WorkspaceTool, showGroup: Bool = false) -> some View {
        let unavailable = item.needsFile && !hasActiveFile
        return Button {
            if item.group.id != "quick", !item.id.hasPrefix("language-") {
                recentIDs = ([item.id] + recent.map(\.id).filter { $0 != item.id }).prefix(3).joined(separator: ",")
            }
            select(item)
        } label: {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).fixedSize(horizontal: false, vertical: true)
                        if unavailable {
                            Text(L10n.tr("Mở tệp trước", "Open a file first", zh: "请先打开文件", ja: "先にファイルを開いてください", ko: "먼저 파일을 여세요", ru: "Сначала откройте файл", es: "Abre un archivo primero"))
                                .font(.caption).foregroundColor(.secondary)
                        } else if showGroup {
                            Text(item.isStarter ? templatesTitle : item.group.title)
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                } icon: { Image(systemName: item.icon) }
                .multilineTextAlignment(.leading)
                Spacer()
                if let enabled = item.enabled {
                    Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(enabled ? .accentColor : .secondary)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .accessibilityAddTraits(item.enabled == true ? .isSelected : [])
    }
}
