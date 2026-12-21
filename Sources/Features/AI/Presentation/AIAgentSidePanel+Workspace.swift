import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - Main Workspace Column

    func mainChatWorkspace(palette: IDEColorPalette, theme: StudioAIChatTheme) -> some View {
        VStack(spacing: 0) {
            topNavigationBar(theme: theme)

            if shouldShowConditionalStatusStrip {
                conditionalStatusStrip(theme: theme)
            }

            if showContextInspector {
                contextInspectorPanel(theme: theme)
            }

            // Decoupled 1-Line Collapsible Live Process Capsule (32pt collapsed default)
            StudioLiveProcessDock(
                onDeviceAgent: onDeviceAgent,
                fallbackPlan: latestMessagePlan,
                theme: theme,
                isVietnamese: isVN,
                isBusy: isBusy,
                onExecutePlan: { plan in
                    executeApprovedPlan(plan, sourceMessageID: nil)
                }
            )

            if !aiService.hasActiveUserMessages {
                emptyCanvasView(theme: theme)
            } else {
                chatTimelineView(palette: palette, theme: theme)
            }

            // Slim Floating Approval Dock (Decoupled leaf observing only onDeviceAgent)
            StudioApprovalDock(
                onDeviceAgent: onDeviceAgent,
                theme: theme,
                isVietnamese: isVN
            )

            // Slim 30pt Pending Diff Micro-Bar
            if let pendingDiff = latestPendingDiffContext {
                pendingDiffMicroBar(
                    messageID: pendingDiff.messageID,
                    edits: pendingDiff.edits,
                    theme: theme
                )
            }

            // Slim 30pt Post-Run Modified Files Micro-Bar (Decoupled leaf observing only onDeviceAgent)
            StudioRunSummaryMicroBar(
                onDeviceAgent: onDeviceAgent,
                theme: theme,
                isVietnamese: isVN,
                isBusy: isBusy,
                isRollingBack: isRollingBackLastRun,
                isApplyingCheckpoint: projectAgent.isApplying || workspace.isApplyingAgentCheckpoint,
                onInspectDiff: {
                    if let pendingDiff = latestPendingDiffContext {
                        activeSheet = .hunkDiff(messageID: pendingDiff.messageID, edits: pendingDiff.edits)
                    } else {
                        activeSheet = .projectTools(initialCommand: nil)
                    }
                },
                onUndoRun: {
                    rollbackLastAgentRun()
                }
            )

            // Prompt Queue Bar
            if !aiService.queuedPrompts.isEmpty {
                promptQueueBar(theme: theme)
            }

            // Transient Status / Error Notices
            statusBannersSection(theme: theme)

            // Quota-Aware Smart Fallback Micro-Banner (30pt, Personal <-> Business Boundary Safe)
            if let recommendation = aiService.quotaFallbackRecommendation {
                quotaFallbackMicroBanner(recommendation, theme: theme)
            }

            // Isolated Studio Floating Pill Composer
            let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
            StudioComposerHostView(
                aiService: aiService,
                onDeviceAgent: onDeviceAgent,
                isSubmittingPrompt: isSubmittingPrompt,
                palette: palette,
                isVietnamese: isVN,
                workspaceRootPath: workspace.rootURL.path,
                relativeFilePaths: cachedRelativeFilePaths,
                activeTabTitle: workspace.activeTab?.title,
                activeTabRelativePath: activeRel,
                hasSelectionSnippet: workspace.selectedSnippetInActiveTab() != nil,
                starterDraft: $starterDraft,
                editDraftText: $editDraftText,
                editDraftImages: $editDraftImages,
                annotatedImageUpdate: $annotatedImageUpdate,
                onCaptureLivePreview: onCaptureLivePreview,
                onOpenSkillCreator: {
                    dismissKeyboard()
                    activeSheet = .skillCreator
                },
                onCompact: {
                    performCompactConversation()
                },
                onPreviewImage: { img in
                    dismissKeyboard()
                    activeSheet = .imagePreview(img)
                },
                onAnnotateImage: { img in
                    dismissKeyboard()
                    activeSheet = .imageAnnotator(img)
                },
                onSubmitPrompt: { text, images, autoFix in
                    statusNotice = nil
                    suppressNextQueueDrain = false
                    executePrompt(text, mode: aiService.activeChatMode, images: images, forceAutonomousFixLoop: autoFix)
                },
                onEnqueuePrompt: { text in
                    suppressNextQueueDrain = false
                    aiService.enqueuePrompt(text, mode: aiService.activeChatMode)
                },
                onStopGeneration: {
                    if onDeviceAgent.pendingApproval != nil {
                        suppressNextQueueDrain = true
                        onDeviceAgent.resolvePendingApproval(.stopRun)
                    } else {
                        stopActiveGeneration()
                    }
                }
            )
            .padding(.top, 5)
        }
        .background {
            theme.canvas
                .overlay {
                    if !aiService.hasActiveUserMessages {
                        LinearGradient(colors: [.clear, theme.accent.opacity(theme.isDark ? 0.10 : 0.05)],
                                       startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                    }
                }
        }
    }
}
