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

    var body: some View {
        Menu {
            // Top 4 high-frequency quick actions
            Button(action: onOpenConnectionsHub) {
                Label(tr("Trung tâm Kết nối", "Connections Hub", nil, nil, nil, nil, nil), systemImage: "network")
            }

            Button(action: onCommandPalette) {
                Label(tr("Command Palette", "Command Palette", nil, nil, nil, nil, nil), systemImage: "command")
            }

            Button(action: onOpenCodeSnap) {
                Label(tr("SnapCode — Chụp ảnh Code", "SnapCode — Code Screenshot", nil, nil, nil, nil, nil), systemImage: "camera.viewfinder")
            }

            Button(action: onToggleFullScreenZen) {
                Label(
                    isFullScreenZen
                        ? tr("Thoát Toàn Màn Hình", "Exit Full-Screen Zen", nil, nil, nil, nil, nil)
                        : tr("Toàn Màn Hình (Zen)", "Full-Screen Zen Mode", nil, nil, nil, nil, nil),
                    systemImage: "arrow.up.left.and.arrow.down.right"
                )
            }

            Divider()

            // Pro Studios (All 8 Studios & File Inspectors — Zero Toolbar Bloat)
            Menu {
                Menu {
                    Button { onOpenV7Studio(.aiProIntelligence) } label: {
                        Label(tr("AI Pro (Swarm, Queue, Index, Usage)", "AI Pro (Swarm, Queue, Index, Usage)", nil, nil, nil, nil, nil), systemImage: "square.stack.3d.up")
                    }
                    Button { onOpenV7Studio(.editorProTools(initialTab: 0)) } label: {
                        Label(tr("Editor Pro (Tìm/Thay, Marks, Fold, Vim)", "Editor Pro (Search, Marks, Fold, Vim)", nil, nil, nil, nil, nil), systemImage: "text.magnifyingglass")
                    }
                    Button { onOpenV7Studio(.editorProTools(initialTab: 2)) } label: {
                        Label(tr("Fold, Sticky Scroll, Colors & Vim", "Fold, Sticky Scroll, Colors & Vim", nil, nil, nil, nil, nil), systemImage: "paintpalette")
                    }
                    Divider()
                    Button { onOpenV7Studio(.dualSplitEditor) } label: {
                        Label(tr("Dual-File Split Editor", "Dual-File Split Editor", nil, nil, nil, nil, nil), systemImage: "rectangle.split.2x1")
                    }
                    Button { onOpenV7Studio(.jupyterNotebook) } label: {
                        Label(tr("Jupyter Notebook (.ipynb)", "Jupyter Notebook (.ipynb)", nil, nil, nil, nil, nil), systemImage: "book.closed")
                    }
                    Button { onOpenV7Studio(.hexAssetStudio) } label: {
                        Label(tr("Hex & Asset Studio (PNG/SVG/Bin)", "Hex & Asset Studio (PNG/SVG/Bin)", nil, nil, nil, nil, nil), systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Label(tr("AI & Editor Pro", "AI & Editor Pro", nil, nil, nil, nil, nil), systemImage: "slider.horizontal.3")
                }

                Menu {
                    Button { onOpenV7Studio(.gitProStudio(initialTab: 0)) } label: {
                        Label(tr("Git Pro (Graph, Blame, Stash, Pair, Gist)", "Git Pro (Graph, Blame, Stash, Pair, Gist)", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.branch")
                    }
                    Button { onOpenV7Studio(.gitProStudio(initialTab: 3)) } label: {
                        Label(tr("LAN Live Pair Coding & Gist", "LAN Live Pair Coding & Gist", nil, nil, nil, nil, nil), systemImage: "person.2")
                    }
                    Divider()
                    Button { onOpenV7Studio(.debugTestOps(initialTab: 0)) } label: {
                        Label(tr("Debug & Test (DAP, Tests, Logs, CP)", "Debug & Test (DAP, Tests, Logs, CP)", nil, nil, nil, nil, nil), systemImage: "ant")
                    }
                    Button { onOpenV7Studio(.debugTestOps(initialTab: 2)) } label: {
                        Label(tr("Live Log Tail & CP Stress Tester", "Live Log Tail & CP Stress Tester", nil, nil, nil, nil, nil), systemImage: "doc.text.magnifyingglass")
                    }
                } label: {
                    Label(tr("Git & Debug Pro", "Git & Debug Pro", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.branch")
                }

                Menu {
                    Button { onOpenV7Studio(.devOpsCloudStudio(initialTab: 0)) } label: {
                        Label(tr("DevOps & Cloud (Docker, VPS, DB, SFTP)", "DevOps & Cloud (Docker, VPS, DB, SFTP)", nil, nil, nil, nil, nil), systemImage: "shippingbox")
                    }
                    Button { onOpenV7Studio(.devOpsCloudStudio(initialTab: 5)) } label: {
                        Label(tr("Net Probe, JWT, Cron & Crypto Belt", "Net Probe, JWT, Cron & Crypto Belt", nil, nil, nil, nil, nil), systemImage: "network")
                    }
                    Divider()
                    Button { onOpenV7Studio(.securityVaultSync(initialTab: 0)) } label: {
                        Label(tr("Security Vault (Face ID, Blur & Sync)", "Security Vault (Face ID, Blur & Sync)", nil, nil, nil, nil, nil), systemImage: "lock.shield")
                    }
                    Button { onOpenV7Studio(.securityVaultSync(initialTab: 1)) } label: {
                        Label(tr("Secret Scanner & OSV.dev CVE Audit", "Secret Scanner & OSV.dev CVE Audit", nil, nil, nil, nil, nil), systemImage: "exclamationmark.shield")
                    }
                } label: {
                    Label(tr("DevOps & Security", "DevOps & Security", nil, nil, nil, nil, nil), systemImage: "server.rack")
                }

                Menu {
                    Button { onOpenV7Studio(.productivityTour(initialTab: 0)) } label: {
                        Label(tr("Walkthrough, Pomodoro & Tour 30s", "Walkthrough, Pomodoro & 30s Tour", nil, nil, nil, nil, nil), systemImage: "play.rectangle")
                    }
                    Button { onOpenV7Studio(.productivityTour(initialTab: 3)) } label: {
                        Label(tr("iPadOS Pro, Drag & Drop & Shortcuts", "iPadOS Pro, Drag & Drop & Shortcuts", nil, nil, nil, nil, nil), systemImage: "keyboard")
                    }
                    Divider()
                    Button { onOpenV7Studio(.ecosystemMarketplace(initialTab: 0)) } label: {
                        Label(tr("Marketplace, AI Gateway & Cloud Linux", "Marketplace, AI Gateway & Cloud Linux", nil, nil, nil, nil, nil), systemImage: "bag")
                    }
                    Button { onOpenV7Studio(.ecosystemMarketplace(initialTab: 3)) } label: {
                        Label(tr("Project Showcase Card (PNG)", "Project Showcase Card (PNG)", nil, nil, nil, nil, nil), systemImage: "photo")
                    }
                } label: {
                    Label(tr("Năng suất & Hệ sinh thái", "Productivity & Ecosystem", nil, nil, nil, nil, nil), systemImage: "rectangle.stack")
                }
            } label: {
                Label(tr("Pro Studios", "Pro Studios", nil, nil, nil, nil, nil), systemImage: "square.grid.2x2.fill")
            }

            Divider()

            // 1. Editor & Code Intelligence Submenu
            Menu {
                Button(action: onOpenInlineAIEdit) {
                    Label(tr("Sửa nhanh AI tại chỗ (⌘K)", "Inline AI Edit (Cmd+K)", nil, nil, nil, nil, nil), systemImage: "square.and.pencil")
                }
                Button(action: onSaveSnapshot) {
                    Label(tr("Lưu File & Tạo Mốc Lịch Sử", "Save & Record Snapshot", nil, nil, nil, nil, nil), systemImage: "externaldrive.badge.checkmark")
                }
                Button(action: onOpenFindBar) {
                    Label(tr("Tìm kiếm & Thay thế", "Find & Replace", nil, nil, nil, nil, nil), systemImage: "magnifyingglass")
                }
                Button(action: onFormatDocument) {
                    Label(tr("Format Document", "Format Document", nil, nil, nil, nil, nil), systemImage: "text.alignleft")
                }
                Button(action: onSymbolOutline) {
                    Label(tr("Danh sách Hàm / Class", "Symbol Outline", nil, nil, nil, nil, nil), systemImage: "list.bullet.indent")
                }
                Button(action: onTimeline) {
                    Label(tr("Lịch sử Phiên bản (Timeline)", "File Version Timeline", nil, nil, nil, nil, nil), systemImage: "clock.arrow.circlepath")
                }
                Button(action: onLanguagePicker) {
                    Label(tr("Ngôn ngữ Code", "Language Mode", nil, nil, nil, nil, nil) + " (\(activeLanguageBadge))", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Divider()
                Toggle(isOn: Binding(get: { enableCodeCompletion }, set: onSetCodeCompletion)) {
                    Label(tr("Gợi ý Code (IntelliSense)", "Smart IntelliSense", nil, nil, nil, nil, nil), systemImage: "text.cursor")
                }
                Toggle(isOn: Binding(get: { enableLiveDiagnostics }, set: onSetLiveDiagnostics)) {
                    Label(tr("Báo lỗi trực tiếp", "Inline Diagnostics", nil, nil, nil, nil, nil), systemImage: "exclamationmark.triangle")
                }
                Toggle(isOn: Binding(get: { formatOnSave }, set: onSetFormatOnSave)) {
                    Label(tr("Tự Format khi Lưu/Chạy", "Auto-Format on Save", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.2.circlepath")
                }
            } label: {
                Label(tr("Soạn thảo & Mã nguồn", "Editor & Code", nil, nil, nil, nil, nil), systemImage: "chevron.left.forwardslash.chevron.right")
            }

            // 2. Live Preview, Terminal & Kiosk Server Submenu
            Menu {
                Button(action: onOpenSplitPreview) {
                    Label(tr("Split Preview & Web F12 Pro", "Split Preview & Web F12 Pro", nil, nil, nil, nil, nil), systemImage: "rectangle.split.1x2")
                }
                Button(action: onOpenSafari) {
                    Label(tr("Mở localhost:\(liveServerPort) trên Safari", "Open localhost:\(liveServerPort) in Safari", nil, nil, nil, nil, nil), systemImage: "safari")
                }
                Button(action: onOpenLiveShare) {
                    Label(
                        isShareLinkEnabled
                            ? tr("Chia sẻ Live (BẬT • \(sharedViewerCount))", "Share Live (ON • \(sharedViewerCount))", nil, nil, nil, nil, nil)
                            : tr("Chia sẻ Link Live (:\(liveServerPort))", "Share Live Link (:\(liveServerPort))", nil, nil, nil, nil, nil),
                        systemImage: "dot.radiowaves.left.and.right"
                    )
                }
                Button(action: onOpenServerKiosk) {
                    Label(tr("iPhone Server Kiosk & Webhook Inspector", "iPhone Server Kiosk & Webhook Inspector", nil, nil, nil, nil, nil), systemImage: "server.rack")
                }
                Button(action: onToggleTerminal) {
                    Label(
                        sshConnected
                            ? tr("Mở SSH PTY Terminal", "Open SSH PTY Terminal", nil, nil, nil, nil, nil)
                            : tr("Mở Terminal (SwiftTerm)", "Open Terminal (SwiftTerm)", nil, nil, nil, nil, nil),
                        systemImage: "terminal"
                    )
                }
                Button(action: onOpenDaemonManager) {
                    Label(
                        tr(
                            "Tác vụ JS Cục bộ & Bot Telegram",
                            "Local JS Jobs & Telegram Bots",
                            "本机 JS 任务与 Bot",
                            "端末内 JS ジョブ＆Bot",
                            "기기 내 JS 작업 & 봇",
                            "Локальные JS-задачи и боты",
                            "Tareas JS y Bots (Local)"
                        ),
                        systemImage: "waveform.path.ecg"
                    )
                }
            } label: {
                Label(tr("Chạy, Live & Server Kiosk", "Run, Live & Server Kiosk", nil, nil, nil, nil, nil), systemImage: "play.rectangle.on.rectangle")
            }

            // 3. GitHub, PC Sync & AI Pro Submenu
            Menu {
                Button(action: onOpenGitHub) {
                    Label(
                        githubLogin.isEmpty
                            ? tr("GitHub: Đăng nhập & Kho Repo", "GitHub: Sign In & Repos", nil, nil, nil, nil, nil)
                            : tr("GitHub (@\(githubLogin)) • Repos & CI", "GitHub (@\(githubLogin)) • Repos & CI", nil, nil, nil, nil, nil),
                        systemImage: "arrow.triangle.branch"
                    )
                }
                Button(action: onOpenGitHubPRs) {
                    Label(tr("GitHub PR Review & Issues", "GitHub PR Review & Issues", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.pull")
                }
                Button(action: onOpenPCSync) {
                    Label(
                        pcSyncConnected
                            ? tr("Đồng bộ PC <-> Mobile (\(pcSyncTransportLabel))", "PC <-> Mobile Sync (\(pcSyncTransportLabel))", nil, nil, nil, nil, nil)
                            : tr("Đồng bộ 2 chiều PC <-> Mobile", "2-Way PC <-> Mobile Sync", nil, nil, nil, nil, nil),
                        systemImage: "desktopcomputer"
                    )
                }
                Divider()
                Button(action: onOpenAIAgentChat) {
                    Label(tr("AI Agent Chat (Ask / Plan / Agent)", "AI Agent Chat (Ask / Plan / Agent)", nil, nil, nil, nil, nil), systemImage: "bubble.left.and.bubble.right")
                }
                Button(action: onOpenLocalAIAccountHub) {
                    Label(tr("Cấu hình tài khoản AI Local", "Local AI Account Hub", nil, nil, nil, nil, nil), systemImage: "person.crop.circle.badge.checkmark")
                }
                Button(action: onOpenAIArena) {
                    Label(tr("AI Model Arena (So sánh 2 Model)", "AI Model Arena (Compare 2 Models)", nil, nil, nil, nil, nil), systemImage: "square.split.2x1")
                }
                Button(action: onOpenSkillHub) {
                    Label(tr("Skill Hub (.3012/skills & Thư viện)", "Skill Hub (Catalog & Workspace)", nil, nil, nil, nil, nil), systemImage: "square.stack.3d.up")
                }
                Button(action: onOpenPowerTools) {
                    Label(tr("Bộ Công Cụ Dev (CP / API / .env)", "Developer Power Tools", nil, nil, nil, nil, nil), systemImage: "wrench.and.screwdriver.fill")
                }
            } label: {
                Label(tr("GitHub, Đồng bộ & AI Pro", "GitHub, Sync & AI Pro", nil, nil, nil, nil, nil), systemImage: "square.grid.2x2")
            }

            // 4. Build, Workspace & Files Submenu
            Menu {
                Button(action: onPickFile) {
                    Label(tr("Mở File lẻ (Files)...", "Open File...", nil, nil, nil, nil, nil), systemImage: "arrow.up.doc")
                }
                Button(action: onPickFolder) {
                    Label(tr("Mở Thư mục (Folder)...", "Open Folder...", nil, nil, nil, nil, nil), systemImage: "folder.badge.plus")
                }
                Button(action: onPickZip) {
                    Label(tr("Nhập & Giải nén .zip...", "Import .zip...", nil, nil, nil, nil, nil), systemImage: "doc.zipper")
                }
                Button(action: onExportZip) {
                    Label(tr("Xuất Dự án .zip", "Export Workspace .zip", nil, nil, nil, nil, nil), systemImage: "square.and.arrow.up")
                }
                Divider()
                Menu {
                    Button { onScaffoldStarter(.modernWebLanding) } label: {
                        Label("Web HTML/CSS/JS Live", systemImage: "globe")
                    }
                    Button { onScaffoldStarter(.cppCompetitive) } label: {
                        Label("C++20 Competitive", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Button { onScaffoldStarter(.pythonAutomation) } label: {
                        Label("Python 3.12 Automation", systemImage: "terminal")
                    }
                    Button { onScaffoldStarter(.markdownDocs) } label: {
                        Label("Markdown + Mermaid Docs", systemImage: "doc.richtext")
                    }
                } label: {
                    Label(tr("Tạo Dự Án Mẫu", "Starter Templates", nil, nil, nil, nil, nil), systemImage: "rectangle.stack.badge.plus")
                }
                Divider()
                Button(action: onOpenTheos) {
                    Label(tr("Theos Tweak (.deb / .dylib)", "Theos Tweak Builder", nil, nil, nil, nil, nil), systemImage: "hammer.fill")
                }
                Button(action: onOpenXtool) {
                    Label(tr("xtool Studio (.ipa / .dylib)", "xtool Studio", nil, nil, nil, nil, nil), systemImage: "cube.transparent.fill")
                }
            } label: {
                Label(tr("Tệp, Dự án & Build", "Files, Projects & Build", nil, nil, nil, nil, nil), systemImage: "folder.badge.gearshape")
            }

            Divider()

            Button(action: onOpenThemeStudio) {
                Label(tr("Theme Studio", "Theme Studio", nil, nil, nil, nil, nil), systemImage: "paintpalette")
            }

            Menu {
                ForEach(AppLanguage.allCases) { lang in
                    Button {
                        onSelectLanguage(lang)
                    } label: {
                        if appLanguage == lang {
                            Label("\(lang.shortBadge) — \(langDisplayName(lang))", systemImage: "checkmark")
                        } else {
                            Text("\(lang.shortBadge) — \(langDisplayName(lang))")
                        }
                    }
                }
            } label: {
                Label(
                    tr("Ngôn ngữ App", "App Language", "应用语言", "アプリ言語", "앱 언어", "Язык приложения", "Idioma de la app") + " (\(appLanguage.shortBadge))",
                    systemImage: "globe"
                )
            }

            Button(action: onOpenSettings) {
                Label(tr("Theme, Font & Cài đặt", "Themes, Fonts & Settings", nil, nil, nil, nil, nil), systemImage: "slider.horizontal.3")
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis.circle")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(hex: foregroundHex))
                    .frame(width: 28, height: 30)
                if liveServerRunning || isShareLinkEnabled {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                        .offset(x: -3, y: 5)
                }
            }
        }
    }
}
