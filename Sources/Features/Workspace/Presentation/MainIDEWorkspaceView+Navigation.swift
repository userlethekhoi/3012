import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    private func scheduleRootSheetDismissWatchdog(_ token: UInt64?) {
        guard let token else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 550_000_000)
            sheets.finish(locked: vaultService.isLocked, watchdog: token)
        }
    }

    func presentRootSheet(_ target: ActiveRootSheet) {
        let token = sheets.present(target, locked: vaultService.isLocked)
        scheduleRootSheetDismissWatchdog(token)
    }

    func presentQueuedRootSheetIfAny() {
        sheets.finish(locked: vaultService.isLocked)
    }

    func dismissRootSheetProgrammatically() {
        let token = sheets.dismiss()
        scheduleRootSheetDismissWatchdog(token)
    }

    func applyRootPresentation<Content: View>(to content: Content, palette: IDEColorPalette) -> some View {
        content
            .sheet(item: $sheets.active, onDismiss: presentQueuedRootSheetIfAny) { sheet in
                rootSheetContent(for: sheet, palette: palette)
                    .onAppear {
                        sheets.appeared()
                    }
                    .onDisappear {
                        sheets.disappeared(sheet)
                    }
            }
            .compatibleTextInputAlert(
                preferences.tr("Tạo File Mới", "New File"),
                isPresented: $showQuickNewFileAlert,
                text: $quickNewFileName,
                placeholder: preferences.tr("Tên file (vd: script.py)", "File name (e.g. script.py)"),
                confirmTitle: preferences.tr("Tạo", "Create"),
                cancelTitle: preferences.tr("Hủy", "Cancel"),
                onConfirm: {
                    let name = quickNewFileName
                    quickNewFileName = ""
                    workspace.afterBaseline {
                        guard !vaultService.isLocked else { return }
                        if let created = workspace.createFile(named: name) { workspace.openFile(at: created) }
                    }
                }
            )
            .compatibleTextInputAlert(
                preferences.tr("Đi tới dòng (Go to Line)", "Go to Line"),
                isPresented: $showGoToLineAlert,
                text: $goToLineInput,
                placeholder: preferences.tr("Số dòng (vd: 42)", "Line number (e.g. 42)"),
                message: workspace.activeTab != nil
                    ? preferences.tr("File hiện có \(metrics.value.lineCount) dòng.", "File has {0} lines.", values: ["\(metrics.value.lineCount)"])
                    : nil,
                confirmTitle: preferences.tr("Đi tới", "Go"),
                cancelTitle: preferences.tr("Hủy", "Cancel"),
                keyboardType: .numberPad,
                onConfirm: {
                    if let lineNum = Int(goToLineInput.trimmingCharacters(in: .whitespacesAndNewlines)), lineNum > 0 {
                        triggerJumpToLine(lineNum)
                    }
                    goToLineInput = ""
                }
            )
    }

    @ViewBuilder
    private func rootSheetContent(for sheet: ActiveRootSheet, palette: IDEColorPalette) -> some View {
        switch sheet {
        case .syncReview, .filesSync, .settings, .daemonManager, .themeStudio,
             .commandPalette, .openFolderHub, .connectionsHub, .powerTools:
            coreWorkspaceSheetContent(for: sheet, palette: palette)
        case .symbolOutline, .languagePicker, .timeline, .codeSnap, .inlineAIEdit,
             .mergeConflict, .theosBuilder, .xtoolBuilder, .serverKiosk:
            editorAndBuildSheetContent(for: sheet, palette: palette)
        case .aiArena, .skillHub, .pcSync, .cloudHub, .liveShare, .github,
             .sshQuick, .projectAgentTools, .aiConfig, .v7Studio:
            aiGitAndSyncSheetContent(for: sheet)
        }
    }
}
