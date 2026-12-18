import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 4. High-FPS Streaming Chat Timeline (Zero Parent Stream Observation)

    func chatTimelineView(palette: IDEColorPalette, theme: StudioAIChatTheme) -> some View {
        let canonicalWorkspacePath = WorkspaceManager.canonicalPath(workspace.rootURL)
        let isApplyingEdits = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint
        let streamingLast = aiService.messages.last?.isStreaming ?? false

        return GeometryReader { viewportGeo in
            let viewportHeight = viewportGeo.size.height

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(aiService.messages) { msg in
                                if msg.role == .assistant && msg.isStreaming {
                                    ActiveStreamingAssistantView(
                                        message: msg,
                                        streamState: aiService.streamState,
                                        palette: palette,
                                        isVietnamese: isVN
                                    )
                                    .id(msg.id)
                                } else {
                                    AIChatMessageRow(
                                        message: msg,
                                        palette: palette,
                                        isVietnamese: isVN,
                                        isBusy: isBusy,
                                        isApplyingEdits: isApplyingEdits,
                                        isReviewingAlternateModel: isReviewingAlternateModel,
                                        canRunSSHTest: msg.workspacePath == canonicalWorkspacePath,
                                        onPreviewImage: { img in
                                            activeSheet = .imagePreview(img)
                                        },
                                        onInsertCodeInEditor: onInsertCodeInEditor,
                                        onEditAndResend: {
                                            handleEditAndResend(message: msg)
                                        },
                                        onRegenerate: {
                                            handleRegenerate(assistantMessage: msg)
                                        },
                                        onTimeTravel: {
                                            promptTimeTravel(to: msg)
                                        },
                                        onFork: {
                                            forkThread(from: msg)
                                        },
                                        onReviewHunks: { edits in
                                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                            let livePending = livePendingEdits(matching: edits, in: msg.id)
                                            guard !livePending.isEmpty else { return }
                                            activeSheet = .hunkDiff(messageID: msg.id, edits: livePending)
                                        },
                                        onAcceptEdits: { edits in
                                            applyEditsSafely(edits, messageID: msg.id)
                                        },
                                        onRejectAllEdits: {
                                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                            aiService.rejectAllEdits(in: msg.id)
                                        },
                                        onRejectSingleEdit: { editID in
                                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                            aiService.markEditState(messageID: msg.id, editID: editID, newState: .rejected)
                                        },
                                        onUndoEdit: { edit in
                                            undoAppliedEdit(messageID: msg.id, edit: edit)
                                        },
                                        onCrossModelReview: { edits in
                                            triggerCrossModelReview(for: edits)
                                        },
                                        onExecutePlan: { plan in
                                            executeApprovedPlan(plan, sourceMessageID: msg.id)
                                        },
                                        onReviewSSHTest: { cmd in
                                            activeSheet = .projectTools(initialCommand: cmd)
                                        },
                                        onResumeCodexStream: {
                                            let generationRoot = workspace.rootURL
                                            Task {
                                                await aiService.resumeCodexStream(messageID: msg.id) { relPath in
                                                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                                                }
                                            }
                                        },
                                        onOpenCodeCanvas: { language, code in
                                            dismissKeyboard()
                                            activeSheet = .codeCanvas(language: language, code: code)
                                        },
                                        onSmartApplyCode: { language, code in
                                            dismissKeyboard()
                                            handleSmartApplyCode(language: language, code: code)
                                        },
                                        onRunCodeSnippet: { language, code in
                                            dismissKeyboard()
                                            handleRunCodeSnippet(language: language, code: code)
                                        },
                                        onRetryErrorMessage: {
                                            handleRegenerate(assistantMessage: msg)
                                        },
                                        onOpenModelSwitcherForError: {
                                            dismissKeyboard()
                                            activeSheet = .config
                                        }
                                    )
                                    .id(msg.id)
                                }
                            }

                            if aiService.isThinking && !streamingLast && !isAgentRunning {
                                HStack(spacing: 8) {
                                    StudioThinkingRingView(size: 13, lineWidth: 1.6)
                                    Text(preferences.tr("Đang kết nối…", "Connecting…"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(theme.textSecondary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(theme.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                                .id("live-busy-indicator")
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("agent-chat-bottom")
                                .background(
                                    GeometryReader { anchorGeo in
                                        Color.clear.preference(
                                            key: AgentChatBottomAnchorPreferenceKey.self,
                                            value: anchorGeo.frame(in: .named("agent-chat-scroll")).maxY
                                        )
                                    }
                                )
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 12)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .coordinateSpace(name: "agent-chat-scroll")
                    .compatibleInteractiveKeyboardDismiss()
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                if value.translation.height > 8 {
                                    if autoFollowBottom {
                                        autoFollowBottom = false
                                    }
                                } else if value.translation.height < -8 && lastBottomAnchorMaxY <= viewportHeight + 48 {
                                    if !autoFollowBottom {
                                        autoFollowBottom = true
                                    }
                                }
                            }
                            .onEnded { value in
                                if value.translation.height < -6 && lastBottomAnchorMaxY <= viewportHeight + 48 {
                                    autoFollowBottom = true
                                }
                            }
                    )
                    .onPreferenceChange(AgentChatBottomAnchorPreferenceKey.self) { bottomMaxY in
                        lastBottomAnchorMaxY = bottomMaxY
                        lastViewportHeight = viewportHeight
                    }
                    .onChange(of: aiService.messages.count) { _ in
                        if autoFollowBottom {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: forceScrollToBottomNonce) { _ in
                        autoFollowBottom = true
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                        }
                    }

                    // Isolated leaf observers for throttled stream + agent step auto-scroll
                    StreamAutoScrollTriggerView(
                        streamState: aiService.streamState,
                        autoFollowBottom: autoFollowBottom,
                        scrollProxy: proxy
                    )
                    StudioAgentScrollTriggerView(
                        onDeviceAgent: onDeviceAgent,
                        autoFollowBottom: autoFollowBottom,
                        scrollProxy: proxy
                    )

                    // Sleek 30pt Jump-to-Bottom Chip
                    if !autoFollowBottom && lastBottomAnchorMaxY > max(40, lastViewportHeight) + 28 {
                        StudioIconChipButton(
                            systemImage: "arrow.down",
                            theme: theme,
                            size: 30,
                            iconSize: 12.5,
                            weight: .bold,
                            tint: theme.textPrimary,
                            fill: theme.surface,
                            borderColor: theme.borderStrong,
                            accessibilityLabel: preferences.tr("Cuộn xuống cuối", "Scroll to Bottom")
                        ) {
                            autoFollowBottom = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        }
                        .shadow(color: theme.shadow, radius: 6, x: 0, y: 2)
                        .padding(.bottom, 10)
                    }
                }
                .studioTapToDismissKeyboard()
            }
        }
    }
}
