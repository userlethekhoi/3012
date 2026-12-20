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

    func emptyEditorPlaceholder(palette: IDEColorPalette) -> some View {
        let ink = Color(hex: palette.foreground)
        let tint = Color(hex: palette.accent)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    IDECodeMarkVector(size: 46, showTileBackground: false)
                    Brand3012WordmarkView(height: 24, inkColor: ink)
                    Spacer()
                    Menu {
                        ForEach(AppLanguage.allCases) { lang in
                            Button {
                                preferences.appLanguage = lang
                            } label: {
                                if preferences.appLanguage == lang {
                                    Label(lang.nativeName, systemImage: "checkmark")
                                } else {
                                    Text(lang.nativeName)
                                }
                            }
                        }
                    } label: {
                        Label(preferences.appLanguage.shortBadge, systemImage: "globe")
                            .font(.callout).frame(minHeight: 44)
                    }
                    .accessibilityLabel(preferences.appLanguage.nativeName)
                }
                VStack(spacing: 0) {
                    if workspace.canReopenClosedTab {
                        startRow("arrow.uturn.left", preferences.tr("Mở lại thẻ vừa đóng", "Reopen closed tab"), tint) {
                            workspace.reopenLastClosedTab()
                        }
                    }
                    startRow("folder", preferences.tr("Mở thư mục", "Open folder"), tint) {
                        presentRootSheet(.openFolderHub)
                    }
                    startRow("doc", preferences.tr("Mở tệp", "Open file"), tint) {
                        presentWorkspaceDocumentPicker(.singleFile)
                    }
                    startRow("doc.zipper", preferences.tr("Nhập và giải nén ZIP", "Import ZIP"), tint) {
                        presentWorkspaceDocumentPicker(.zip)
                    }
                    startRow("arrow.triangle.branch", githubAuth.activeAccount.map { "GitHub · @\($0.login)" }
                        ?? preferences.tr("Kết nối GitHub và sao chép kho", "Connect GitHub and clone"), tint) {
                        presentRootSheet(.github(initialTab: githubAuth.isSignedIn ? 1 : 0))
                    }
                }
                .background(ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
                VStack(spacing: 0) {
                    startRow("sidebar.left", preferences.tr("Mở thanh bên", "Open sidebar"), tint) { showLeftExplorer = true }
                    startRow("command", preferences.tr("Bảng lệnh", "Command palette"), tint) { presentRootSheet(.commandPalette) }
                    startRow("desktopcomputer", preferences.tr("Đồng bộ với máy tính", "Sync with PC"), tint) { presentRootSheet(.pcSync) }
                    startRow("wrench.and.screwdriver", preferences.tr("Công cụ lập trình", "Developer tools"), tint) { presentRootSheet(.powerTools) }
                    startRow("slider.horizontal.3", preferences.tr("Cài đặt và thông tin", "Settings and info"), tint) { presentRootSheet(.settings) }
                }
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(ink.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
                    Text(preferences.tr(
                        "Vuốt mép trái: Explorer • Git • SSH SFTP • OpenVSX\nVuốt mép phải: Coding Agent   |   Cmd+P: Command Palette",
                        "Swipe left edge: Explorer • Git • SSH SFTP • OpenVSX\nSwipe right edge: Coding Agent   |   Cmd+P: Command Palette",
                        zh: "左边缘右滑：Explorer • Git • SSH SFTP • OpenVSX\n右边缘左滑：Coding Agent   |   Cmd+P：命令面板",
                        ja: "左端スワイプ：Explorer • Git • SSH SFTP • OpenVSX\n右端スワイプ：Coding Agent   |   Cmd+P：コマンドパレット",
                        ko: "왼쪽 스와이프: Explorer • Git • SSH SFTP • OpenVSX\n오른쪽 스와이프: Coding Agent   |   Cmd+P: 명령 팔레트",
                        ru: "Свайп слева: Explorer • Git • SSH SFTP • OpenVSX\nСвайп справа: Coding Agent   |   Cmd+P: Палитра команд",
                        es: "Deslizar izq.: Explorer • Git • SSH SFTP • OpenVSX\nDeslizar der.: Coding Agent   |   Cmd+P: Paleta de comandos"
                    ))
                    .font(.footnote)
                    .foregroundColor(ink.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(ink)
            .frame(maxWidth: 490)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }

    private func startRow(_ icon: String, _ title: String, _ tint: Color,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundColor(tint).frame(width: 22)
                Text(title).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).opacity(0.5)
            }
            .font(.body)
            .padding(.vertical, 8).padding(.horizontal, 14)
            .frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
