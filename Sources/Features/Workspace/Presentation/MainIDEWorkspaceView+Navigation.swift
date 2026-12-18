import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    private func scheduleRootSheetDismissWatchdog() {
        rootSheetDismissGeneration &+= 1
        let capturedGen = rootSheetDismissGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard rootSheetDismissGeneration == capturedGen,
                  activeRootSheet == nil,
                  isRootSheetDismissing else {
                return
            }
            presentQueuedRootSheetIfAny()
        }
    }

    func presentRootSheet(_ target: ActiveRootSheet) {
        guard !vaultService.isLocked else { return }
        if activeRootSheet == target && !isRootSheetDismissing {
            return
        }
        if activeRootSheet != nil {
            if !isRootSheetCurrentlyPresented {
                pendingRootSheet = nil
                isRootSheetDismissing = false
                rootSheetDismissGeneration &+= 1
                activeRootSheet = target
            } else {
                pendingRootSheet = target
                isRootSheetDismissing = true
                activeRootSheet = nil
                scheduleRootSheetDismissWatchdog()
            }
        } else if isRootSheetDismissing {
            pendingRootSheet = target
            scheduleRootSheetDismissWatchdog()
        } else {
            pendingRootSheet = nil
            activeRootSheet = target
        }
    }

    private func presentQueuedRootSheetIfAny() {
        rootSheetDismissGeneration &+= 1
        isRootSheetDismissing = false
        if activeRootSheet == nil {
            isRootSheetCurrentlyPresented = false
        }
        guard !vaultService.isLocked, activeRootSheet == nil, let next = pendingRootSheet else {
            pendingRootSheet = nil
            return
        }
        pendingRootSheet = nil
        activeRootSheet = next
    }

    func dismissRootSheetProgrammatically() {
        pendingRootSheet = nil
        if activeRootSheet != nil {
            if !isRootSheetCurrentlyPresented {
                isRootSheetDismissing = false
                rootSheetDismissGeneration &+= 1
                activeRootSheet = nil
            } else {
                isRootSheetDismissing = true
                activeRootSheet = nil
                scheduleRootSheetDismissWatchdog()
            }
        }
    }

    func applyRootPresentation<Content: View>(to content: Content, palette: IDEColorPalette) -> some View {
        content
            .sheet(item: $activeRootSheet, onDismiss: presentQueuedRootSheetIfAny) { sheet in
                rootSheetContent(for: sheet, palette: palette)
                    .onAppear {
                        isRootSheetCurrentlyPresented = true
                    }
                    .onDisappear {
                        if activeRootSheet == nil || activeRootSheet == sheet {
                            isRootSheetCurrentlyPresented = false
                        }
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
                    if let created = workspace.createFile(named: name) {
                        workspace.openFile(at: created)
                    }
                }
            )
            .compatibleTextInputAlert(
                preferences.tr("Đi tới dòng (Go to Line)", "Go to Line"),
                isPresented: $showGoToLineAlert,
                text: $goToLineInput,
                placeholder: preferences.tr("Số dòng (vd: 42)", "Line number (e.g. 42)"),
                message: workspace.activeTab != nil
                    ? preferences.tr("File hiện có \(cachedActiveLineCount) dòng.", "File has \(cachedActiveLineCount) lines.")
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
