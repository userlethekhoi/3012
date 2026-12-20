import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    func applyMergeConflictResolution(_ resolvedText: String, for tab: OpenTab) {
        if sheets.active == .mergeConflict {
            dismissRootSheetProgrammatically()
        }
        guard !vaultService.isLocked,
              !tab.isReadOnlyLargeFile,
              !tab.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else {
            return
        }

        let targetTabID = tab.id
        let targetURL = tab.fileURL
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)

        if let rel = workspace.relativePathIfInsideRoot(targetURL),
           AgentFilePatchEngine.isSafeRelativePath(rel),
           !isSensitiveFileURL(targetURL),
           !hasSymlinkInRelativeChain(rel, under: workspace.rootURL),
           isRegularNonSymlinkFilePath(targetURL.path) {
            Task { @MainActor () -> Void in
                if await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                   WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon,
                   let diskBefore = try? ProjectFileAccess.text(at: targetURL) {
                    do {
                        let change = ProjectFileChange(path: rel, before: diskBefore, after: resolvedText)
                        try await projectAgent.applyVPSChanges(
                            [change],
                            label: "3-Way Merge: \(rel)",
                            workspace: workspace
                        )
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else { return }
                        timelineService.recordSnapshot(for: targetURL, content: resolvedText, label: "3-Way Merge")
                        refreshIntelligenceForActiveTab()
                        scheduleStickyScopeUpdate(immediate: true)
                        scheduleActiveTabMetricsUpdate(immediate: true)
                        return
                    } catch {
                        // Fall through to in-editor replacement if checkpoint preconditions changed
                    }
                }
                guard workspace.activeTabID == targetTabID else { return }
                applyExternalActiveTabContentReplacement(resolvedText)
                timelineService.recordSnapshot(for: targetURL, content: resolvedText, label: "3-Way Merge")
            }
            return
        }

        guard workspace.activeTabID == targetTabID else { return }
        applyExternalActiveTabContentReplacement(resolvedText)
        timelineService.recordSnapshot(for: targetURL, content: resolvedText, label: "3-Way Merge")
    }

    func askAIToResolveMergeConflict(fileName: String, fileURL: URL? = nil, block: GitMergeConflictBlock) {
        guard !AgentContextSecretGuard.isSensitivePath(fileName) else { return }
        if let fileURL, isSensitiveFileURL(fileURL) { return }
        dismissRootSheetProgrammatically()
        let baseSection: String
        if let baseContent = block.baseContent {
            baseSection = """
            Base (\(block.baseLabel ?? "base")):
            ```
            \(baseContent)
            ```
            """
        } else {
            baseSection = ""
        }
        let prompt = """
        Resolve the Git merge conflict in `\(fileName)` (Conflict #\(block.index + 1), lines \(block.startLine)-\(block.endLine)).
        Current (\(block.currentLabel.isEmpty ? "HEAD" : block.currentLabel)):
        ```
        \(block.currentContent)
        ```
        \(baseSection)
        Incoming (\(block.incomingLabel.isEmpty ? "incoming" : block.incomingLabel)):
        ```
        \(block.incomingContent)
        ```
        Propose the cleanly merged code for this file using <file_patch> or <file_edit>.
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard !vaultService.isLocked else { return }
            dispatchFixWithAIPrompt(prompt)
        }
    }

    func buildPaletteCommands() -> [(title: String, icon: String, action: () -> Void)] {
        [
            (preferences.tr("Chạy File hiện tại (Cmd+R)", "Run Active File (Cmd+R)"), "play.fill", { triggerSmartRun() }),
            (preferences.tr("Lưu File & Tạo Mốc Lịch Sử (Cmd+S)", "Save File & Record Snapshot (Cmd+S)"), "externaldrive.badge.checkmark", { saveActiveTabWithCheckpoint() }),
            (preferences.tr("Đi tới Symbol Outline trong File", "Go to Symbol Outline in File"), "list.bullet.indent", {
                if workspace.activeTab != nil { presentRootSheet(.symbolOutline) }
            }),
            (preferences.tr("Tìm kiếm & Thay thế trong File (Cmd+F)", "Find & Replace in File (Cmd+F)"), "magnifyingglass", { openInlineFindBar() }),
            (preferences.tr("Đi tới dòng (Go to Line) (Ctrl+G)", "Go to Line (Ctrl+G)"), "arrow.right.to.line", {
                if workspace.activeTab != nil {
                    goToLineInput = ""
                    showGoToLineAlert = true
                }
            }),
            (preferences.tr("Mở lại Tab vừa đóng (Cmd+Shift+T)", "Reopen Closed Tab (Cmd+Shift+T)"), "arrow.uturn.left.circle", { workspace.reopenLastClosedTab() }),
            (preferences.tr("Ghim / Bỏ ghim Tab đang mở", "Pin / Unpin Active Tab"), "pin", {
                if let activeID = workspace.activeTabID {
                    workspace.togglePinTab(activeID)
                }
            }),
            (preferences.tr("Đẩy dòng hiện tại lên trên (Alt+↑)", "Move Current Line Up (Alt+↑)"), "arrow.up.to.line", { triggerQuickAction(.moveLineUp) }),
            (preferences.tr("Đẩy dòng hiện tại xuống dưới (Alt+↓)", "Move Current Line Down (Alt+↓)"), "arrow.down.to.line", { triggerQuickAction(.moveLineDown) }),
            (preferences.tr("Mở Lịch sử Phiên bản File (Timeline)", "Open File Version Timeline (Restore Snapshot)"), "clock.arrow.circlepath", {
                if workspace.activeTab != nil { presentRootSheet(.timeline) }
            }),
            (preferences.tr("SnapCode: Xem trước & Chụp ảnh Code đẹp (PNG @3x)", "SnapCode: Preview & Export Code Screenshot (PNG @3x)"), "camera.viewfinder", {
                if workspace.activeTab != nil { presentRootSheet(.codeSnap) }
            }),
            (preferences.tr("Sửa nhanh AI tại chỗ (Cmd+K Inline Edit)", "Inline AI Edit (Cmd+K)"), "square.and.pencil", {
                openInlineAIEditIfAllowed()
            }),
            (preferences.tr("iPhone Server Kiosk & Webhook Inspector (/__webhook/*)", "iPhone Server Kiosk & Webhook Inspector (/__webhook/*)"), "server.rack", {
                presentRootSheet(.serverKiosk)
            }),
            (preferences.tr("AI Model Arena — So sánh 2 Model trực tiếp", "AI Model Arena — Side-by-Side Comparison"), "square.split.2x1", {
                presentRootSheet(.aiArena)
            }),
            (preferences.tr("Skill Hub — Thư viện & .3012/skills/*.md", "Skill Hub — Curated & Workspace Skills"), "square.stack.3d.up", {
                presentRootSheet(.skillHub)
            }),
            (preferences.tr("Giải quyết xung đột Git Merge (3-Way)", "Resolve Git Merge Conflicts (3-Way)"), "arrow.triangle.merge", {
                if workspace.activeTab != nil {
                    presentRootSheet(.mergeConflict)
                }
            }),
            (preferences.tr("GitHub Pull Requests & Issues (Review / Merge)", "GitHub Pull Requests & Issues (Review / Merge)"), "arrow.triangle.pull", {
                presentRootSheet(.github(initialTab: 4))
            }),
            (preferences.tr("Chế độ Toàn Màn Hình (Full-Screen Zen)", "Toggle Full-Screen Zen Mode"), "arrow.up.left.and.arrow.down.right", {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isFullScreenZenMode.toggle()
                }
            }),
            (preferences.tr("Bật/tắt Chú thích dòng (Cmd+/)", "Toggle Line Comment (Cmd+/)"), "number", { triggerToggleComment() }),
            (preferences.tr("Bật/tắt Gợi ý Code thông minh", "Toggle Live Code Autocomplete") + " (\(preferences.enableCodeCompletion ? "ON" : "OFF"))", "text.cursor", {
                preferences.enableCodeCompletion.toggle()
            }),
            (preferences.tr("Bật/tắt Báo lỗi trực tiếp", "Toggle Inline Error Highlighting") + " (\(preferences.enableLiveDiagnostics ? "ON" : "OFF"))", "exclamationmark.triangle", {
                preferences.enableLiveDiagnostics.toggle()
            }),
            (preferences.tr("Mở Theme Studio (Tự chỉnh màu Code & App)", "Open Theme Studio (Customize Code & App Colors)"), "paintpalette", {
                presentRootSheet(.themeStudio)
            }),
            (preferences.tr("Chọn Ngôn ngữ Code (64 Ngôn ngữ / Auto)", "Select Code Language Mode (64 Languages / Auto-Detect)"), "chevron.left.forwardslash.chevron.right", {
                if workspace.activeTab != nil { presentRootSheet(.languagePicker) }
            }),
            (preferences.tr("Format Document theo Ngôn ngữ (Cmd+Shift+F)", "Format Document by Language (Cmd+Shift+F)"), "text.alignleft", { formatActiveFile() }),
            (preferences.tr("Bật/tắt Tự động Format khi Lưu & Chạy", "Toggle Auto-Format on Save & Run") + " (\(preferences.formatOnSave ? "ON" : "OFF"))", "arrow.triangle.2.circlepath", {
                preferences.formatOnSave.toggle()
            }),
            (preferences.tr("Xem Problems & Báo lỗi trực tiếp", "Show Problems & Inline Diagnostics"), "checklist", { checkSyntaxAndLSPDiagnostics() }),
            (preferences.tr("Trung tâm Kết nối (VPS / GitHub / PC Sync / AI / Live)", "Connections Hub (VPS / GitHub / PC Sync / AI / Live)"), "dot.radiowaves.left.and.right", { presentRootSheet(.connectionsHub) }),
            (preferences.tr("GitHub Actions & Releases (CI)", "GitHub Actions & Releases (CI)"), "gearshape.2", {
                presentRootSheet(.github(initialTab: 3))
            }),
            (preferences.tr("Chạy Bot Telegram & Tác vụ JS Cục bộ (Trên Máy)", "Local On-Device JS Jobs & Telegram Bot Runner"), "waveform.path.ecg", { presentRootSheet(.daemonManager) }),
            (preferences.tr("Tạo & Build Theos Tweak / Mod Menu (.deb / .dylib)", "Build Theos Tweak / Mod Menu (.deb / .dylib)"), "hammer.fill", { presentRootSheet(.theosBuilder) }),
            (preferences.tr("xtool Studio — Build SwiftUI .ipa & Nhúng .dylib", "xtool Studio — Build SwiftUI .ipa & Inject .dylib"), "cube.transparent.fill", { presentRootSheet(.xtoolBuilder) }),
            (preferences.tr("Mở File lẻ trên máy (File)... (Cmd+O)", "Open File on Device (File)... (Cmd+O)"), "arrow.up.doc", {
                presentWorkspaceDocumentPicker(.singleFile, delay: 0.35)
            }),
            (preferences.tr("Mở Thư mục trên máy (Folder)...", "Open Folder on Device (Folder)..."), "folder.badge.plus", {
                presentRootSheet(.openFolderHub)
            }),
            (preferences.tr("Nhập & Tự giải nén File .zip...", "Import & Auto-Extract .zip Archive..."), "doc.zipper", {
                presentWorkspaceDocumentPicker(.zip, delay: 0.35)
            }),
            (preferences.tr("Đồng bộ 2 chiều PC <-> Mobile (Wi-Fi / 4G)", "2-Way PC <-> Mobile Sync (Wi-Fi / 4G)"), "desktopcomputer", {
                presentRootSheet(.pcSync)
            }),
            (preferences.tr("GitHub: Tài khoản, Clone Private Repo & Publish", "GitHub: Account, Clone Private Repo & Publish"), "arrow.triangle.branch", {
                presentRootSheet(.github(initialTab: githubAuth.isSignedIn ? 1 : 0))
            }),
            (preferences.tr("Chia sẻ Link Live Preview (:\(liveServer.port))", "Share Live Preview Link (:{0})", values: ["\(liveServer.port)"]), "dot.radiowaves.left.and.right", {
                guard !vaultService.isLocked else { return }
                if !liveServer.isRunning {
                    liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                } else if preferences.keepServerInBackground {
                    liveServer.updateBackgroundKeepAlive(enabled: true)
                }
                liveServer.refreshLANAddress()
                presentRootSheet(.liveShare)
            }),
            (preferences.tr("Bộ Công Cụ Dev (CP Judge / API / .env / Color)", "Developer Power Tools (CP Judge / API / .env / Color)"), "wrench.and.screwdriver.fill", {
                presentRootSheet(.powerTools)
            }),
            (preferences.tr("Xuất Dự án ra File .zip", "Export Project Workspace as .zip"), "square.and.arrow.up", { exportWorkspaceAsZipAndShare() }),
            (preferences.tr("Mở Live Server localhost:\(liveServer.port) trên Safari", "Open Live Server localhost:{0} in Safari", values: ["\(liveServer.port)"]), "safari", {
                if !liveServer.isRunning {
                    liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                } else if preferences.keepServerInBackground {
                    liveServer.updateBackgroundKeepAlive(enabled: true)
                }
                liveServer.openInSafari()
            }),
            (preferences.tr("Đóng/mở Xterm / SSH PTY Terminal (Cmd+J)", "Toggle Xterm / SSH PTY Terminal (Cmd+J)"), "terminal", {
                bottomTab = .terminal
                withAnimation { showBottomPanel.toggle() }
            }),
            (preferences.tr("Gắn Terminal Linux VPS & Mở Dự Án SSH (0 Upload)", "Attach Linux VPS Terminal & Mount SSH Project"), "server.rack", {
                presentRootSheet(.sshQuick)
            }),
            (preferences.tr("Mở khung AI Agent Chat (Cmd+I)", "Toggle AI Agent Chat (Cmd+I)"), "bubble.left.and.bubble.right", {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isFullScreenZenMode = false
                    showRightAIPanel.toggle()
                }
            }),
            (preferences.tr("Cấu hình tài khoản AI Local (OAuth / API Key / Workspace)", "Local AI Account Hub (OAuth / API Keys / Workspaces)"), "person.crop.circle.badge.checkmark", {
                presentRootSheet(.aiConfig)
            }),
            (preferences.tr("Ngôn ngữ Giao diện & Thông tin Tác giả (\(IDEAuthorInfo.telegramHandle))", "Interface Language & Author Info ({0})", values: ["\(IDEAuthorInfo.telegramHandle)"]), "globe", {
                presentRootSheet(.settings)
            }),
            (preferences.tr("Mở Cài đặt, Theme & Font chữ", "Open Themes, Fonts & IDE Settings"), "slider.horizontal.3", {
                presentRootSheet(.settings)
            }),
            // MARK: Pro Studios
            (preferences.tr("AI Pro — Multi-Agent Swarm, Queue, BM25 Index & Token/$", "AI Pro — Multi-Agent Swarm, Queue, BM25 Index & Usage"), "square.stack.3d.up", {
                presentV7StudioFromPalette(.aiProIntelligence)
            }),
            (preferences.tr("Editor Pro — Tìm & Thay thế toàn Project (Regex + Diff)", "Editor Pro — Project Search & Replace (Regex + Diff)"), "text.magnifyingglass", {
                presentV7StudioFromPalette(.editorProTools(initialTab: 0))
            }),
            (preferences.tr("Editor Pro — Bookmarks & TODO/FIXME Explorer", "Editor Pro — Bookmarks & TODO/FIXME Explorer"), "bookmark", {
                presentV7StudioFromPalette(.editorProTools(initialTab: 1))
            }),
            (preferences.tr("Editor Pro — Code Folding, Sticky Scroll, Colors & Vim", "Editor Pro — Code Folding, Sticky Scroll, Colors & Vim"), "paintpalette", {
                presentV7StudioFromPalette(.editorProTools(initialTab: 2))
            }),
            (preferences.tr("Dual-File Split Editor — Soạn 2 tệp song song", "Dual-File Split Editor — Edit 2 Files Side by Side"), "rectangle.split.2x1", {
                presentV7StudioFromPalette(.dualSplitEditor)
            }),
            (preferences.tr("Jupyter Notebook (.ipynb) — Chạy từng Cell", "Jupyter Notebook (.ipynb) — Interactive Cell Runner"), "book.closed", {
                presentV7StudioFromPalette(.jupyterNotebook)
            }),
            (preferences.tr("Hex & Asset Studio — Hex Dump, PNG/JPEG & SVG Inspector", "Hex & Asset Studio — Hex Dump, PNG/JPEG & SVG Inspector"), "photo.on.rectangle", {
                presentV7StudioFromPalette(.hexAssetStudio)
            }),
            (preferences.tr("Git Pro — Visual Commit Graph (Swim-Lane)", "Git Pro — Visual Commit Graph (Swim-Lane)"), "arrow.triangle.branch", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 0))
            }),
            (preferences.tr("Git Pro — Git Blame & Timeline Diff Compare", "Git Pro — Git Blame & Timeline Diff Compare"), "clock.arrow.circlepath", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 1))
            }),
            (preferences.tr("Git Pro — Git Stash & .gitignore Generator", "Git Pro — Git Stash & .gitignore Generator"), "tray.and.arrow.down", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 2))
            }),
            (preferences.tr("Git Pro — LAN Live Pair Coding (Read/Write)", "Git Pro — LAN Live Pair Coding (Read/Write)"), "person.2", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 3))
            }),
            (preferences.tr("Git Pro — GitHub Gist Publish & Import", "Git Pro — GitHub Gist Publish & Import"), "doc.on.doc", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 4))
            }),
            (preferences.tr("Debug & Test — DAP Breakpoints & Stack Inspector", "Debug & Test — DAP Breakpoints & Stack Inspector"), "ant", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 0))
            }),
            (preferences.tr("Debug & Test — Multi-Framework Test Explorer & LCOV", "Debug & Test — Multi-Framework Test Explorer & LCOV"), "checkmark.seal", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 1))
            }),
            (preferences.tr("Debug & Test — Live Structured Log Tail (Docker/PM2/JSON)", "Debug & Test — Live Structured Log Tail (Docker/PM2/JSON)"), "doc.text.magnifyingglass", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 2))
            }),
            (preferences.tr("Debug & Test — CP Stress Tester (main vs brute vs gen)", "Debug & Test — CP Stress Tester (main vs brute vs gen)"), "flame", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 3))
            }),
            (preferences.tr("DevOps & Cloud — Docker & Compose Manager (SSH)", "DevOps & Cloud — Docker & Compose Manager (SSH)"), "shippingbox", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 0))
            }),
            (preferences.tr("DevOps & Cloud — VPS Systemd / PM2 / RAM Ops", "DevOps & Cloud — VPS Systemd / PM2 / RAM Ops"), "server.rack", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 1))
            }),
            (preferences.tr("DevOps & Cloud — Multi-DB Explorer (Postgres/MySQL/Redis/Mongo)", "DevOps & Cloud — Multi-DB Explorer (Postgres/MySQL/Redis/Mongo)"), "cylinder.split.1x2", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 2))
            }),
            (preferences.tr("DevOps & Cloud — Cloud Deploy (Vercel/Cloudflare/Railway/Fly)", "DevOps & Cloud — Cloud Deploy (Vercel/Cloudflare/Railway/Fly)"), "icloud.and.arrow.up", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 3))
            }),
            (preferences.tr("DevOps & Cloud — SFTP File Manager, chmod & ProxyJump", "DevOps & Cloud — SFTP File Manager, chmod & ProxyJump"), "folder.fill", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 4))
            }),
            (preferences.tr("DevOps & Cloud — Net Probe, JWT, Cron & Crypto Belt", "DevOps & Cloud — Net Probe, JWT, Cron & Crypto Belt"), "network", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 5))
            }),
            (preferences.tr("Security — Biometric Face ID Vault & Privacy Blur", "Security — Biometric Face ID Vault & Privacy Blur"), "lock.shield", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 0))
            }),
            (preferences.tr("Security — Pre-Commit Secret Scanner", "Security — Pre-Commit Secret Scanner"), "exclamationmark.shield", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 1))
            }),
            (preferences.tr("Security — Dependency CVE Auditor (OSV.dev)", "Security — Dependency CVE Auditor (OSV.dev)"), "checkmark.shield", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 2))
            }),
            (preferences.tr("Security — Cross-Device Safe Settings Sync (No Secrets)", "Security — Cross-Device Safe Settings Sync (No Secrets)"), "arrow.triangle.2.circlepath", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 3))
            }),
            (preferences.tr("Productivity — Code Walkthrough Slide Deck", "Productivity — Code Walkthrough Slide Deck"), "play.rectangle", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 0))
            }),
            (preferences.tr("Productivity — Pomodoro Focus & Coding Analytics", "Productivity — Pomodoro Focus & Coding Analytics"), "timer", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 1))
            }),
            (preferences.tr("Productivity — Interactive 30s Onboarding Tour", "Productivity — Interactive 30s Onboarding Tour"), "map", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 2))
            }),
            (preferences.tr("Productivity — iPadOS Desktop Pro, Drag & Drop & Shortcuts", "Productivity — iPadOS Desktop Pro, Drag & Drop & Shortcuts"), "keyboard", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 3))
            }),
            (preferences.tr("Ecosystem — Self-Hostable AI Gateway Connector", "Ecosystem — Self-Hostable AI Gateway Connector"), "dot.radiowaves.left.and.right", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 0))
            }),
            (preferences.tr("Ecosystem — Cloud Linux Sandbox Broker Connector", "Ecosystem — Cloud Linux Sandbox Broker Connector"), "terminal", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 1))
            }),
            (preferences.tr("Ecosystem — Community Theme / Skill / Template Marketplace", "Ecosystem — Community Theme / Skill / Template Marketplace"), "bag", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 2))
            }),
            (preferences.tr("Ecosystem — Project Showcase Card Generator (PNG)", "Ecosystem — Project Showcase Card Generator (PNG)"), "photo", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 3))
            })
        ]
    }
}
