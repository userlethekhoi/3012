import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - Hidden Bluetooth / Magic Keyboard Shortcuts Responder
    @ViewBuilder
    var hardwareKeyboardShortcutsHost: some View {
        ZStack {
            Button("") { presentWorkspaceDocumentPicker(.singleFile) }
                .keyboardShortcut("o", modifiers: .command)
            Button("") { saveActiveTabWithCheckpoint() }
                .keyboardShortcut("s", modifiers: .command)
            Button("") { triggerSmartRun() }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { presentRootSheet(.commandPalette) }
                .keyboardShortcut("p", modifiers: .command)
            Button("") { triggerToggleComment() }
                .keyboardShortcut("/", modifiers: .command)
            Button("") { openInlineFindBar() }
                .keyboardShortcut("f", modifiers: .command)
            Button("") {
                if showInlineFindBar {
                    stepFindMatch(forward: true)
                } else if workspace.activeTab != nil {
                    goToLineInput = ""
                    showGoToLineAlert = true
                }
            }
            .keyboardShortcut("g", modifiers: .command)
            Button("") {
                if workspace.activeTab != nil {
                    goToLineInput = ""
                    showGoToLineAlert = true
                }
            }
            .keyboardShortcut("g", modifiers: .control)
            Button("") {
                if let activeID = workspace.activeTabID {
                    workspace.closeTab(activeID)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
            Button("") { workspace.reopenLastClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("") {
                quickNewFileName = ""
                showQuickNewFileAlert = true
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("") { triggerQuickAction(.moveLineUp) }
                .keyboardShortcut(.upArrow, modifiers: .option)
            Button("") { triggerQuickAction(.moveLineDown) }
                .keyboardShortcut(.downArrow, modifiers: .option)
            if showInlineFindBar {
                Button("") {
                    showInlineFindBar = false
                    findMatchRanges = []
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
            Button("") {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showLeftExplorer.toggle()
                }
            }
            .keyboardShortcut("b", modifiers: .command)
            Button("") {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel.toggle()
                    if showRightAIPanel {
                        isFullScreenZenMode = false
                    }
                }
            }
            .keyboardShortcut("i", modifiers: .command)
            Button("") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showBottomPanel.toggle()
                }
            }
            .keyboardShortcut("j", modifiers: .command)
            Button("") { formatActiveFile() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("") {
                openInlineAIEditIfAllowed()
            }
            .keyboardShortcut("k", modifiers: .command)
            Button("") { cycleOpenTab(step: -1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("") { cycleOpenTab(step: 1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    func emptyEditorPlaceholder(palette: IDEColorPalette) -> some View {
        GeometryReader { placeholderGeo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 16) {
                    IDECodeMarkVector(size: 76)
                        .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 6)

                    VStack(spacing: 8) {
                        Brand3012WordmarkView(
                            height: 28,
                            inkColor: Color(hex: palette.foreground)
                        )

                        Text("NATIVE CODE EDITOR & REMOTE WORKSTATION")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .tracking(1.3)
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }

                    Text(preferences.tr(
                        "Vuốt mép trái: Explorer • Git • SSH SFTP • OpenVSX\nVuốt mép phải: Coding Agent   |   Cmd+P: Command Palette",
                        "Swipe left edge: Explorer • Git • SSH SFTP • OpenVSX\nSwipe right edge: Coding Agent   |   Cmd+P: Command Palette",
                        zh: "左边缘右滑：Explorer • Git • SSH SFTP • OpenVSX\n右边缘左滑：Coding Agent   |   Cmd+P：命令面板",
                        ja: "左端スワイプ：Explorer • Git • SSH SFTP • OpenVSX\n右端スワイプ：Coding Agent   |   Cmd+P：コマンドパレット",
                        ko: "왼쪽 스와이프: Explorer • Git • SSH SFTP • OpenVSX\n오른쪽 스와이프: Coding Agent   |   Cmd+P: 명령 팔레트",
                        ru: "Свайп слева: Explorer • Git • SSH SFTP • OpenVSX\nСвайп справа: Coding Agent   |   Cmd+P: Палитра команд",
                        es: "Deslizar izq.: Explorer • Git • SSH SFTP • OpenVSX\nDeslizar der.: Coding Agent   |   Cmd+P: Paleta de comandos"
                    ))
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                    HStack(spacing: 12) {
                        Button {
                            showLeftExplorer = true
                        } label: {
                            Label(preferences.tr("Mở Sidebar", "Open Sidebar", zh: "打开侧边栏", ja: "サイドバー", ko: "사이드바 열기", ru: "Открыть панель", es: "Abrir barra"), systemImage: "sidebar.left")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(8)
                        }

                        Button {
                            presentRootSheet(.commandPalette)
                        } label: {
                            Label("Command Palette", systemImage: "command")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(hex: palette.accent))
                                .foregroundColor(.white)
                                .cornerRadius(8)
                        }
                    }

                    VStack(spacing: 9) {
                        Button {
                            presentWorkspaceDocumentPicker(.singleFile)
                        } label: {
                            Label(preferences.tr("Mở File lẻ (File)", "Open Standalone File (File)"), systemImage: "arrow.up.doc")
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(hex: palette.accent).opacity(0.18))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(7)
                        }

                        HStack(spacing: 10) {
                            Button {
                                presentRootSheet(.openFolderHub)
                            } label: {
                                Label(preferences.tr("Mở Thư mục (Folder)", "Open Folder (Folder)"), systemImage: "folder")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(7)
                            }

                            Button {
                                presentWorkspaceDocumentPicker(.zip)
                            } label: {
                                Label(preferences.tr("Nhập & Giải nén .zip", "Import & Extract .zip"), systemImage: "doc.zipper")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(7)
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                presentRootSheet(.pcSync)
                            } label: {
                                Label(preferences.tr("Đồng bộ PC (Wi-Fi / 4G)", "PC Sync (Wi-Fi / 4G)"), systemImage: "desktopcomputer")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color.green.opacity(0.16))
                                    .foregroundColor(.green)
                                    .cornerRadius(7)
                            }

                            Button {
                                presentRootSheet(.powerTools)
                            } label: {
                                Label(preferences.tr("Công cụ Dev", "Dev Tools"), systemImage: "wrench.and.screwdriver")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .cornerRadius(7)
                            }
                        }

                        Button {
                            presentRootSheet(.github(initialTab: githubAuth.isSignedIn ? 1 : 0))
                        } label: {
                            Label(
                                githubAuth.activeAccount.map { acc in
                                    preferences.tr("GitHub: @\(acc.login) (Kho Repo)", "GitHub: @\(acc.login) (Repos)")
                                } ?? preferences.tr("Kết nối GitHub & Clone Private Repo", "Connect GitHub & Clone Private Repos"),
                                systemImage: "arrow.triangle.branch"
                            )
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.purple.opacity(0.18))
                            .foregroundColor(.purple)
                            .cornerRadius(7)
                        }
                    }

                    if workspace.canReopenClosedTab {
                        Button {
                            workspace.reopenLastClosedTab()
                        } label: {
                            Label(preferences.tr("Mở lại Tab vừa đóng (Cmd+Shift+T)", "Reopen Last Closed Tab (Cmd+Shift+T)"), systemImage: "arrow.uturn.left.circle")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(7)
                        }
                    }

                    HStack(spacing: 10) {
                        Menu {
                            ForEach(AppLanguage.allCases) { lang in
                                Button {
                                    preferences.appLanguage = lang
                                } label: {
                                    if preferences.appLanguage == lang {
                                        Label("\(lang.shortBadge) — \(lang.displayName(in: preferences.appLanguage))", systemImage: "checkmark")
                                    } else {
                                        Text("\(lang.shortBadge) — \(lang.displayName(in: preferences.appLanguage))")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("\(preferences.appLanguage.shortBadge) • \(preferences.appLanguage.displayName(in: preferences.appLanguage))")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(7)
                        }

                        Button {
                            presentRootSheet(.settings)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(preferences.tr("Cài đặt & Thông tin", "Settings & Info", zh: "设置与信息", ja: "設定と情報", ko: "설정 및 정보", ru: "Настройки", es: "Ajustes"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.accent))
                            .cornerRadius(7)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 20)
                .frame(minWidth: placeholderGeo.size.width, minHeight: placeholderGeo.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
