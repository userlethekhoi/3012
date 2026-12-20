import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - Slim Sub-Toolbar (Breadcrumbs + Language Mode + Format + Quick Tools + Diagnostics + Timeline)
    @ViewBuilder
    func editorSubToolbar(activeTab: OpenTab, palette: IDEColorPalette, showEditActions: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if showEditActions {
                WorkspaceRegion { [self] in
                    HStack(spacing: 0) {
                        quickHeaderEditButton(icon: "arrow.uturn.backward", palette: palette) { triggerQuickAction(.undo) }
                        quickHeaderEditButton(icon: "arrow.uturn.forward", palette: palette) { triggerQuickAction(.redo) }
                        quickHeaderEditButton(icon: "doc.on.doc", palette: palette) { triggerQuickAction(.copy) }
                        quickHeaderEditButton(icon: "doc.on.clipboard", palette: palette) { triggerQuickAction(.paste) }
                    }
                }
                Divider().frame(height: 20)
                }
                WorkspaceRegion { [self] in
                    HStack(spacing: 8) {
                        Button { presentRootSheet(.filesSync) } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "icloud.and.arrow.up").font(.system(size: 13)).frame(width: 44, height: 44)
                                if !workspace.fileProviderLinks.isEmpty {
                                    Circle()
                                        .fill(Color(hex: palette.accent))
                                        .frame(width: 6, height: 6)
                                        .offset(x: -2, y: 3)
                                }
                            }
                        }.accessibilityLabel(preferences.tr("Đồng bộ Files/iCloud", "Files/iCloud Sync"))

                        // Connections & Live Task Pill
                        Button {
                            presentRootSheet(.connectionsHub)
                        } label: {
                            HStack(spacing: 4) {
                                let anyConnected = sshService.isConnected || pcSyncService.isConnected || liveServer.isRunning
                                Circle()
                                    .fill(sshService.hasPendingUnconfirmedRun ? Color.red : (anyConnected ? Color.green : Color.gray))
                                    .frame(width: 5.5, height: 5.5)
                                Text(preferences.tr("Kết nối", "Hub"))
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        if let vpsState = projectAgent.vpsAgent.status?.state,
                           ["queued", "running", "uploading"].contains(vpsState) {
                            Button {
                                presentRootSheet(.projectAgentTools)
                            } label: {
                                HStack(spacing: 4) {
                                    ProgressView().scaleEffect(0.55)
                                    Text(L10n.tr("Trợ lý VPS", "VPS Agent"))
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.22))
                                .foregroundColor(.orange)
                                .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                        }

                        if activeTab.isReadOnlyLargeFile {
                            Text(L10n.tr("Xem trước", "Preview"))
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.20))
                                .foregroundColor(.orange)
                                .cornerRadius(4)
                        }
                    }
                }
                WorkspaceRegion { [self] in
                    HStack(spacing: 6) {
                        // 1. Breadcrumb & Symbol Outline Trigger
                        if preferences.showBreadcrumbs {
                            Button {
                                presentRootSheet(.symbolOutline)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(workspace.relativePath(for: activeTab.fileURL))
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                        .fixedSize(horizontal: true, vertical: false)

                                    if let activeSym = intelligence.activeBreadcrumbSymbol {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                        Text(activeSym)
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundColor(Color(hex: palette.accent))
                                            .fixedSize(horizontal: true, vertical: false)
                                    } else if !intelligence.symbols.isEmpty {
                                        Image(systemName: "list.bullet.indent")
                                            .font(.system(size: 9.5))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        // 1.5 Live Cursor Position (Ln, Col) + 1-Tap Go to Line
                        Button {
                            goToLineInput = "\(metrics.value.cursorLine)"
                            showGoToLineAlert = true
                        } label: {
                            Text(L10n.tr("Dòng \(metrics.value.cursorLine), cột \(metrics.value.cursorColumn)", "Ln {0}, Col {1}", values: ["\(metrics.value.cursorLine)", "\(metrics.value.cursorColumn)"]))
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        // 2. Markdown & Mermaid Live Preview Mode Picker
                        if activeTab.language == .markdown {
                            HStack(spacing: 2) {
                                ForEach(MarkdownDisplayMode.allCases) { mode in
                                    Button {
                                        markdownMode = mode
                                    } label: {
                                        Text(mode.rawValue)
                                            .font(.system(size: 9.5, weight: markdownMode == mode ? .bold : .regular))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(markdownMode == mode ? Color(hex: palette.accent) : Color.clear)
                                            .foregroundColor(markdownMode == mode ? .white : Color(hex: palette.gutterForeground))
                                            .cornerRadius(4)
                                    }
                                }
                            }
                            .padding(1)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(5)
                        }
                    }
                }

                WorkspaceRegion { [self] in
                    HStack(spacing: 6) {
                        // 3. VS Code Language Mode Selector Badge (64 Languages + Auto-Detect)
                        Button {
                            presentRootSheet(.languagePicker)
                        } label: {
                            HStack(spacing: 3) {
                                FileLanguageIconView(language: activeTab.language, fileName: activeTab.title, size: 9.5)
                                Text(activeTab.language.shortBadgeName)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        // 4. 1-Tap Format Code Button
                        Button {
                            formatActiveFile()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "text.alignleft")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(preferences.tr("Format", "Format"))
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        // 4.1 1-Tap Toggle Comment & Inline Find/Replace Pills
                        Button {
                            triggerToggleComment()
                        } label: {
                            Text("//")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        Button {
                            if showInlineFindBar {
                                showInlineFindBar = false
                                findMatchRanges = []
                            } else {
                                openInlineFindBar()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(preferences.tr("Tìm", "Find"))
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(showInlineFindBar ? Color(hex: palette.accent).opacity(0.22) : Color(hex: palette.currentLineBackground))
                            .foregroundColor(showInlineFindBar ? Color(hex: palette.accent) : Color(hex: palette.foreground))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }

                WorkspaceRegion { [self] in
                    HStack(spacing: 6) {
                        // 4.2 Quick Line / Clipboard Menu (Cut, Select All, Duplicate/Delete Line)
                        if activeTab.selectedRangeLength > 0 {
                            Menu {
                                Button {
                                    runSelectionAIAction(
                                        slashCommand: "/explain",
                                        instruction: L10n.tr("Giải thích rõ đoạn code đang chọn ở trên hoạt động như thế nào.", "Explain how the selected code works.")
                                    )
                                } label: {
                                    Label(preferences.tr("Giải thích đoạn chọn (/explain)", "Explain Selection (/explain)"), systemImage: "text.bubble")
                                }
                                Button {
                                    runSelectionAIAction(
                                        slashCommand: "/refactor",
                                        instruction: L10n.tr("Tái cấu trúc đoạn mã đã chọn để dễ đọc hơn và chạy nhanh hơn.", "Refactor the selected code for clarity and performance.") + " <file_edit>"
                                    )
                                } label: {
                                    Label(preferences.tr("Tối ưu đoạn chọn (/refactor)", "Refactor Selection (/refactor)"), systemImage: "arrow.triangle.2.circlepath")
                                }
                                Button {
                                    runSelectionAIAction(
                                        slashCommand: "/fix",
                                        instruction: L10n.tr("Tìm và sửa lỗi tiềm ẩn trong đoạn mã đã chọn.", "Find and fix potential errors in the selected code.") + " <file_edit>"
                                    )
                                } label: {
                                    Label(preferences.tr("Tìm & sửa lỗi đoạn chọn (/fix)", "Fix Selection (/fix)"), systemImage: "wrench.and.screwdriver")
                                }
                                Button {
                                    runSelectionAIAction(
                                        slashCommand: "/test",
                                        instruction: L10n.tr("Viết kiểm thử đơn vị cho đoạn mã đã chọn.", "Write unit tests for the selected code.") + " <file_edit>"
                                    )
                                } label: {
                                    Label(preferences.tr("Viết Test cho đoạn chọn (/test)", "Generate Tests (/test)"), systemImage: "checkmark.seal")
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("AI")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: palette.accent).opacity(0.22))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(4)
                            }

                            Button {
                                openInlineAIEditIfAllowed()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "square.and.pencil")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("⌘K")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.22))
                                .foregroundColor(.purple)
                                .cornerRadius(4)
                            }
                            .buttonStyle(.plain)

                            Button {
                                presentRootSheet(.codeSnap)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "camera.viewfinder")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text(L10n.tr("Căn khớp", "Snap"))
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.pink.opacity(0.20))
                                .foregroundColor(.pink)
                                .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                        }

                        Menu {
                            Button { triggerQuickAction(.undo) } label: {
                                Label(preferences.tr("Hoàn tác (Ctrl+Z)", "Undo (Ctrl+Z)"), systemImage: "arrow.uturn.backward")
                            }
                            Button { triggerQuickAction(.redo) } label: {
                                Label(preferences.tr("Làm lại (Ctrl+Y)", "Redo (Ctrl+Y)"), systemImage: "arrow.uturn.forward")
                            }
                            Divider()
                            Button { triggerQuickAction(.copy) } label: {
                                Label(preferences.tr("Sao chép / Dòng hiện tại (Ctrl+C)", "Copy / Current Line (Ctrl+C)"), systemImage: "doc.on.doc")
                            }
                            Button { triggerQuickAction(.paste) } label: {
                                Label(preferences.tr("Dán (Ctrl+V)", "Paste (Ctrl+V)"), systemImage: "doc.on.clipboard")
                            }
                            Button { triggerQuickAction(.cut) } label: {
                                Label(preferences.tr("Cắt / Dòng hiện tại (Ctrl+X)", "Cut / Current Line (Ctrl+X)"), systemImage: "scissors")
                            }
                            Button { triggerQuickAction(.selectAll) } label: {
                                Label(preferences.tr("Chọn tất cả (Ctrl+A)", "Select All (Ctrl+A)"), systemImage: "selection.pin.in.out")
                            }
                            Divider()
                            Button { triggerToggleComment() } label: {
                                Label(preferences.tr("Chú thích dòng (Cmd+/)", "Toggle Comment (Cmd+/)"), systemImage: "number")
                            }
                            Button { triggerQuickAction(.moveLineUp) } label: {
                                Label(preferences.tr("Đẩy dòng lên (Alt+↑)", "Move Line Up (Alt+↑)"), systemImage: "arrow.up.to.line")
                            }
                            Button { triggerQuickAction(.moveLineDown) } label: {
                                Label(preferences.tr("Đẩy dòng xuống (Alt+↓)", "Move Line Down (Alt+↓)"), systemImage: "arrow.down.to.line")
                            }
                            Button { triggerQuickAction(.duplicateLine) } label: {
                                Label(preferences.tr("Nhân đôi dòng", "Duplicate Line"), systemImage: "plus.square.on.square")
                            }
                            Button { triggerQuickAction(.deleteLine) } label: {
                                Label(preferences.tr("Xóa dòng hiện tại", "Delete Line"), systemImage: "delete.left")
                            }
                            Divider()
                            Button { openInlineFindBar() } label: {
                                Label(preferences.tr("Tìm & Thay thế (Cmd+F)", "Find & Replace (Cmd+F)"), systemImage: "magnifyingglass")
                            }
                            Button {
                                goToLineInput = "\(metrics.value.cursorLine)"
                                showGoToLineAlert = true
                            } label: {
                                Label(preferences.tr("Đi tới dòng... (Ctrl+G)", "Go to Line... (Ctrl+G)"), systemImage: "arrow.right.to.line")
                            }
                            Button { workspace.reopenLastClosedTab() } label: {
                                Label(preferences.tr("Mở lại Tab vừa đóng (Cmd+Shift+T)", "Reopen Closed Tab (Cmd+Shift+T)"), systemImage: "arrow.uturn.left.circle")
                            }
                            .disabled(!workspace.canReopenClosedTab)
                            Divider()
                            Button { openInlineAIEditIfAllowed() } label: {
                                Label(preferences.tr("Sửa nhanh AI tại chỗ (⌘K)", "Inline AI Edit (Cmd+K)"), systemImage: "square.and.pencil")
                            }
                            Button { presentRootSheet(.codeSnap) } label: {
                                Label(preferences.tr("Chụp ảnh Code (SnapCode)", "SnapCode Screenshot"), systemImage: "camera.viewfinder")
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "scissors")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(preferences.tr("Sửa", "Edit"))
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(4)
                        }
                    }
                }

                WorkspaceRegion { [self] in
                    HStack(spacing: 6) {
                        // 4.5 Theos Build Pill (when inside a Theos project or Logos/control file)
                        if isTheosBuildContext(activeTab: activeTab) {
                            Button {
                                presentRootSheet(.theosBuilder)
                            } label: {
                                HStack(spacing: 3) {
                                    if theosService.isBuilding {
                                        ProgressView().scaleEffect(0.55)
                                    } else {
                                        Image(systemName: "hammer.fill")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    Text("Theos .deb")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: palette.accent).opacity(0.18))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                        }

                        // 4.6 xtool SwiftPM / .ipa Pill
                        if isXtoolBuildContext(activeTab: activeTab) {
                            Button {
                                presentRootSheet(.xtoolBuilder)
                            } label: {
                                HStack(spacing: 3) {
                                    if xtoolService.isBuilding || xtoolService.isInjecting {
                                        ProgressView().scaleEffect(0.55)
                                    } else {
                                        Image(systemName: "cube.transparent.fill")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    Text("xtool .ipa")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.18))
                                .foregroundColor(.blue)
                                .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                        }

                        // 5. Quick Smart Autocomplete Status Pill (1-Tap Toggle)
                        Button {
                            preferences.enableCodeCompletion.toggle()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "text.cursor")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(preferences.enableCodeCompletion
                                     ? preferences.tr("Gợi ý: ON", "Hint: ON", zh: "提示: 开", ja: "補完: ON", ko: "자동완성: ON", ru: "Подсказки: ВКЛ", es: "Sugerir: ON")
                                     : preferences.tr("Gợi ý: OFF", "Hint: OFF", zh: "提示: 关", ja: "補完: OFF", ko: "자동완성: OFF", ru: "Подсказки: ВЫКЛ", es: "Sugerir: OFF"))
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(preferences.enableCodeCompletion ? Color(hex: palette.accent).opacity(0.16) : Color(hex: palette.currentLineBackground))
                            .foregroundColor(preferences.enableCodeCompletion ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                            .cornerRadius(4)
                        }
                    }
                }

                WorkspaceRegion { [self] in
                    HStack(spacing: 6) {
                        // 6. Inline Error / Warning Status Pill (Tap opens Problems or jumps to error)
                        Button {
                            if !preferences.enableLiveDiagnostics {
                                preferences.enableLiveDiagnostics = true
                            } else {
                                bottomTab = .problems
                                withAnimation { showBottomPanel = true }
                                if let firstDiag = intelligence.diagnostics.first {
                                    triggerJumpToLine(firstDiag.line)
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                if !preferences.enableLiveDiagnostics {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 9.5))
                                    Text(preferences.tr("Báo lỗi: OFF", "Lint: OFF", zh: "诊断: 关", ja: "診断: OFF", ko: "진단: OFF", ru: "Ошибки: ВЫКЛ", es: "Errores: OFF"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                } else if intelligence.errorCount > 0 {
                                    Image(systemName: "xmark.octagon")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("\(intelligence.errorCount) \(preferences.tr("lỗi", "err", zh: "错", ja: "エラー", ko: "오류", ru: "ош.", es: "err"))")
                                        .font(.system(size: 9.5, weight: .bold))
                                } else if intelligence.warningCount > 0 {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 9.5, weight: .bold))
                                    Text("\(intelligence.warningCount) \(preferences.tr("cảnh báo", "warn", zh: "警", ja: "警告", ko: "경고", ru: "пред.", es: "aviso"))")
                                        .font(.system(size: 9.5, weight: .bold))
                                } else {
                                    Image(systemName: "checkmark.circle")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text("0 \(preferences.tr("lỗi", "err", zh: "错", ja: "エラー", ko: "오류", ru: "ош.", es: "err"))")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(diagnosticPillBackground(palette: palette))
                            .foregroundColor(diagnosticPillForeground(palette: palette))
                            .cornerRadius(4)
                        }

                        // 7. Local File Version Timeline Button
                        Button {
                            presentRootSheet(.timeline)
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }

                        // 7.5 1-Tap SnapCode (CodeSnap-style Preview & PNG Export — hidden while selection pill already shows Snap)
                        if activeTab.selectedRangeLength == 0 {
                            Button {
                                presentRootSheet(.codeSnap)
                            } label: {
                                Image(systemName: "camera.viewfinder")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(Color(hex: palette.accent))
                            }
                            .buttonStyle(.plain)
                        }

                        // 8. 1-Tap Full-Screen Zen Mode Toggle
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isFullScreenZenMode.toggle()
                            }
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(Color(hex: palette.accent))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color(hex: palette.accent).opacity(0.14))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 44)
        .background(Color(hex: palette.sidebarBackground))
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }
}
