import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 3. Gemini-Style Clean Empty Canvas (36pt Logo + 30pt Action Chip Strip)

    private struct EmptyActionChip: Identifiable {
        let id: String
        let icon: String
        let title: String
        let action: () -> Void
    }

    func emptyCanvasView(theme: StudioAIChatTheme) -> some View {
        let activeTab = workspace.activeTab
        let activeRelPath = activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let safeActiveRel: String? = {
            guard let rel = activeRelPath, !AgentContextSecretGuard.isSensitivePath(rel) else { return nil }
            return rel
        }()

        var chips: [EmptyActionChip] = [
            EmptyActionChip(
                id: "explain",
                icon: "doc.text",
                title: preferences.tr("Giải thích code", "Explain code"),
                action: {
                    if let rel = safeActiveRel {
                        executePrompt(
                            preferences.tr(
                                "/explain @\(rel) Giải thích rõ luồng hoạt động và các điểm cần chú ý trong file này.",
                                "/explain @\(rel) Explain how this file works and highlight any potential pitfalls."
                            ),
                            mode: .ask,
                            images: []
                        )
                    } else {
                        executePrompt(
                            preferences.tr(
                                "/explain Tóm tắt kiến trúc và các thành phần chính của dự án hiện tại.",
                                "/explain Summarize the architecture and key modules of this workspace."
                            ),
                            mode: .ask,
                            images: []
                        )
                    }
                }
            ),
            EmptyActionChip(
                id: "fix-bugs",
                icon: "wrench.and.screwdriver",
                title: preferences.tr("Tìm & sửa lỗi", "Find & fix bugs"),
                action: {
                    executePrompt(
                        preferences.tr(
                            "/fix @problems Kiểm tra các lỗi biên dịch, cảnh báo và edge case rồi đề xuất bản sửa sạch.",
                            "/fix @problems Inspect diagnostics, bugs, and edge cases and propose clean fixes."
                        ),
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }
            ),
            EmptyActionChip(
                id: "review-git",
                icon: "arrow.triangle.branch",
                title: preferences.tr("Review Git", "Review Git"),
                action: {
                    executePrompt(
                        preferences.tr(
                            "@git Review toàn bộ các thay đổi Git hiện tại: tìm bug, race condition và đề xuất cải thiện.",
                            "@git Review the current Git diff for bugs, regressions, and edge cases."
                        ),
                        mode: .ask,
                        images: []
                    )
                }
            ),
            EmptyActionChip(
                id: "preview-ui",
                icon: onCaptureLivePreview != nil ? "macwindow" : "slider.horizontal.3",
                title: onCaptureLivePreview != nil
                    ? preferences.tr("Chụp Preview sửa UI", "Capture Preview UI")
                    : preferences.tr("Tái cấu trúc", "Refactor"),
                action: {
                    if onCaptureLivePreview != nil {
                        triggerEmptyStatePreviewFix()
                    } else {
                        executePrompt(
                            preferences.tr(
                                "/refactor Rà soát và tái cấu trúc file đang mở cho gọn, dễ bảo trì hơn.",
                                "/refactor Clean up and modularize the active file while keeping behavior identical."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    }
                }
            ),
            EmptyActionChip(
                id: "write-tests",
                icon: "checkmark.circle",
                title: preferences.tr("Viết test", "Write tests"),
                action: {
                    if let rel = safeActiveRel {
                        executePrompt(
                            preferences.tr(
                                "@\(rel) Viết bộ unit test bao phủ luồng chính và edge case cho file này.",
                                "@\(rel) Write comprehensive unit tests covering main flows and edge cases for this file."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    } else {
                        executePrompt(
                            preferences.tr(
                                "Đề xuất và viết bộ unit test quan trọng nhất cho các module chính trong dự án.",
                                "Propose and write high-value unit tests for the core modules in this project."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    }
                }
            )
        ]

        if aiService.activeChatMode == .agent {
            chips.insert(
                EmptyActionChip(
                    id: "fix-until-green",
                    icon: "checkmark.seal",
                    title: preferences.tr("Tự sửa đến xanh", "Fix Until Green"),
                    action: {
                        executePrompt(
                            preferences.tr(
                                "Kiểm tra toàn bộ lỗi biên dịch, chẩn đoán và test trong dự án, tự sửa từng lỗi và chạy kiểm tra lại cho đến khi tất cả đều xanh.",
                                "Inspect all compiler, diagnostic, and test failures in this project, fix them iteratively, and re-verify until everything passes green."
                            ),
                            mode: .agent,
                            images: [],
                            forceAutonomousFixLoop: true
                        )
                    }
                ),
                at: 0
            )
        }

        return ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 56)

                // Centered 36pt Provider Mark + Clean Model/Provider Title
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(theme.surface)
                            .frame(width: 60, height: 60)
                            .overlay(
                                Circle()
                                    .stroke(theme.border, lineWidth: 0.5)
                            )

                        AIProviderLogo(
                            brand: activeBrand,
                            size: 36,
                            tint: theme.textPrimary
                        )
                    }

                    VStack(spacing: 5) {
                        Text(activeProviderTitle)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                            .lineLimit(1)

                        if activeModelShortLabel.caseInsensitiveCompare(activeProviderTitle) != .orderedSame {
                            Text(activeModelShortLabel)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundColor(theme.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .background(theme.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                // Single Clean Horizontal Scrollable Strip of 30pt Action Chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips) { chip in
                            let loading = (chip.id == "preview-ui" && isCapturingEmptyStatePreview)
                            Button {
                                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                chip.action()
                            } label: {
                                HStack(spacing: 6) {
                                    if loading {
                                        StudioThinkingRingView(size: 11.5, lineWidth: 1.5)
                                    } else {
                                        Image(systemName: chip.icon)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(theme.accent)
                                    }
                                    Text(chip.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(theme.textPrimary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(theme.surface)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(theme.border, lineWidth: 0.5)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusy || isCapturingEmptyStatePreview)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                Spacer(minLength: 32)
            }
            .frame(maxWidth: .infinity)
        }
        .compatibleInteractiveKeyboardDismiss()
        .studioTapToDismissKeyboard()
    }

    private func triggerEmptyStatePreviewFix() {
        guard let capture = onCaptureLivePreview, !isCapturingEmptyStatePreview else { return }
        isCapturingEmptyStatePreview = true
        statusNotice = nil
        Task {
            let capturedData = await capture()
            isCapturingEmptyStatePreview = false
            guard let capturedData, let uiImg = UIImage(data: capturedData) else {
                statusNotice = preferences.tr(
                    "Chưa chụp được Live Web Preview — hãy mở xem trước web trước rồi thử lại.",
                    "Could not capture Live Web Preview — open web preview first and try again."
                )
                return
            }
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(uiImg)
            }.value
            guard let compressed else { return }
            let attachment = AIAttachmentImage(
                jpegData: compressed.data,
                width: compressed.width,
                height: compressed.height
            )
            executePrompt(
                preferences.tr(
                    "/ui Phân tích ảnh chụp Live Web Preview này, chỉ ra điểm chưa đẹp về bố cục/tương phản và đề xuất sửa code sạch.",
                    "/ui Analyze this Live Web Preview screenshot, identify layout/contrast issues, and propose clean UI fixes."
                ),
                mode: aiService.activeChatMode,
                images: [attachment]
            )
        }
    }
}
