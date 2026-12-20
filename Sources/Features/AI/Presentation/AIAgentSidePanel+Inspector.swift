import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 6. Context Inspector Panel (Cached Budget, Zero Per-Frame Recalculation)

    private func computeEstimatedContextChars() -> Int {
        let activeChars: Int = {
            guard let tab = workspace.activeTab else { return 0 }
            let rel = workspace.relativePath(for: tab.fileURL)
            return AgentContextSecretGuard.isSensitivePath(rel) ? 0 : tab.content.count
        }()
        let memCap = aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        let memChars = projectAgent.memory.context(maxCharacters: memCap).count
        let treeChars = cachedWorkspaceTree.count
        let consoleChars = min(1800, runner.consoleOutput.count)
        return activeChars + memChars + treeChars + consoleChars
    }

    func refreshContextBudget() {
        cachedContextUsage = aiService.currentContextUsage(systemPromptChars: computeEstimatedContextChars())
    }

    func formattedContextMeter(_ usage: AgentContextUsage) -> String {
        let used = AIQuotaAndUsageCore.formatCompactTokens(usage.usedTokens)
        let window = AIQuotaAndUsageCore.formatCompactTokens(usage.windowTokens)
        return "~\(used) / \(window) (\(usage.percentUsed)%)"
    }

    func contextInspectorPanel(theme: StudioAIChatTheme) -> some View {
        let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let isActiveSensitive = activeRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false
        let diagCount = intelligence?.diagnostics.count ?? 0
        let gitCount = gitService?.changedFiles.count ?? 0
        let memLen = projectAgent.memory.context(
            maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        ).count

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(preferences.tr("Ngữ cảnh & Cửa sổ Token", "Context & Token Window"), systemImage: "eye.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(theme.accent)
                Spacer()
                Text(formattedContextMeter(cachedContextUsage))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(StudioProgressBar.statusColor(for: cachedContextUsage.clampedRatio))
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            StudioProgressBar(progress: cachedContextUsage.clampedRatio, theme: theme, height: 4)

            HStack(spacing: 8) {
                Text(preferences.tr("File đang mở:", "Active:") + " \(activeRel ?? "—")")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(isActiveSensitive ? theme.warning : theme.textPrimary)
                    .lineLimit(1)
                if isActiveSensitive {
                    Text(preferences.tr("Đã ẩn (.env/key)", "Protected"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.warning)
                }
            }

            HStack {
                Text(L10n.tr("Tệp: \(cachedRelativeFilePaths.count) · Bộ nhớ: \(memLen) ký tự · @problems: \(diagCount) · @git: \(gitCount)", "Files: {0} · Memory: {1}c · @problems: {2} · @git: {3}", values: ["\(cachedRelativeFilePaths.count)", "\(memLen)", "\(diagCount)", "\(gitCount)"]))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                StudioMicroPillButton(
                    title: preferences.tr("Hạn mức", "Quotas"),
                    icon: "chart.bar.xaxis",
                    tone: .accent,
                    theme: theme,
                    height: 22,
                    horizontalPadding: 7
                ) {
                    activeSheet = .quotaUsage
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 0.5)
        }
    }

    // MARK: - 7. Custom Slash Skill Manager Sheet

    var skillCreatorSheet: some View {
        CompatibleNavigationContainer {
            Form {
                Section(preferences.tr("Tạo '/' Skill mới", "Create New '/' Skill")) {
                    TextField(L10n.tr("/command (vd: /api, /clean)", "Command (e.g. /api, /clean)"), text: $newSkillCmd)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(preferences.tr("Tên ngắn gọn", "Short Title"), text: $newSkillTitle)
                    TextField(
                        preferences.tr("Chỉ dẫn chi tiết cho AI khi gọi skill này…", "Instruction injected when calling this skill…"),
                        text: $newSkillInstruction
                    )
                    Button {
                        aiService.addCustomSkill(
                            slashCommand: newSkillCmd,
                            title: newSkillTitle,
                            instruction: newSkillInstruction
                        )
                        newSkillCmd = ""
                        newSkillTitle = ""
                        newSkillInstruction = ""
                    } label: {
                        Label(preferences.tr("Lưu Slash Skill", "Save Slash Skill"), systemImage: "checkmark.circle.fill")
                    }
                    .disabled(
                        newSkillCmd.trimmingCharacters(in: .whitespaces).isEmpty
                            || newSkillInstruction.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }

                Section(preferences.tr("Tất cả Skills (/cmd)", "Available Slash Skills")) {
                    ForEach(aiService.allSkills) { skill in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(skill.slashCommand) — \(skill.title)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.summary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if !skill.isBuiltIn {
                                Button(role: .destructive) {
                                    aiService.deleteCustomSkill(id: skill.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle(preferences.tr("Slash Skills (/)", "Slash Skills (/)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        activeSheet = nil
                    }
                }
            }
        }
    }
}
