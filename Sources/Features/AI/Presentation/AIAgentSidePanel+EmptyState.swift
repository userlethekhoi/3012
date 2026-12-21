import Darwin
import Foundation
import SwiftUI
import UIKit

struct AgentStarterDraft: Identifiable {
    let id = UUID()
    let session: UUID?
    let text: String
    let mode: AgentChatMode
    let images: [AIAttachmentImage]
    let autoFix: Bool
}

extension AIAgentSidePanel {
    private func prepareStarter(_ text: String, mode: AgentChatMode, images: [AIAttachmentImage],
                                forceAutonomousFixLoop: Bool = false) {
        starterDraft = AgentStarterDraft(session: aiService.activeSessionID, text: text, mode: mode,
                                         images: images, autoFix: forceAutonomousFixLoop)
    }

    // MARK: - Workspace actions

    private struct StarterAction: Identifiable {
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

        var chips: [StarterAction] = [
            StarterAction(
                id: "explain",
                icon: "doc.text",
                title: preferences.tr("Giải thích code", "Explain code"),
                action: {
                    if let rel = safeActiveRel {
                        prepareStarter(
                            "/explain @\(rel) " + preferences.tr(
                                "Giải thích rõ luồng hoạt động và các điểm cần chú ý trong file này.",
                                "Explain how this file works and highlight any potential pitfalls."
                            ),
                            mode: .ask,
                            images: []
                        )
                    } else {
                        prepareStarter(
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
            StarterAction(
                id: "fix-bugs",
                icon: "wrench.and.screwdriver",
                title: preferences.tr("Tìm & sửa lỗi", "Find & fix bugs"),
                action: {
                    prepareStarter(
                        preferences.tr(
                            "/fix @problems Kiểm tra các lỗi biên dịch, cảnh báo và edge case rồi đề xuất bản sửa sạch.",
                            "/fix @problems Inspect diagnostics, bugs, and edge cases and propose clean fixes."
                        ),
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }
            ),
            StarterAction(
                id: "review-git",
                icon: "arrow.triangle.branch",
                title: preferences.tr("Review Git", "Review Git"),
                action: {
                    prepareStarter(
                        preferences.tr(
                            "@git Review toàn bộ các thay đổi Git hiện tại: tìm bug, race condition và đề xuất cải thiện.",
                            "@git Review the current Git diff for bugs, regressions, and edge cases."
                        ),
                        mode: .ask,
                        images: []
                    )
                }
            ),
            StarterAction(
                id: "preview-ui",
                icon: onCaptureLivePreview != nil ? "macwindow" : "slider.horizontal.3",
                title: onCaptureLivePreview != nil
                    ? preferences.tr("Chụp Preview sửa UI", "Capture Preview UI")
                    : preferences.tr("Tái cấu trúc", "Refactor"),
                action: {
                    if onCaptureLivePreview != nil {
                        triggerEmptyStatePreviewFix()
                    } else {
                        prepareStarter(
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
            StarterAction(
                id: "write-tests",
                icon: "checkmark.circle",
                title: preferences.tr("Viết test", "Write tests"),
                action: {
                    if let rel = safeActiveRel {
                        prepareStarter(
                            "@\(rel) " + preferences.tr(
                                "Viết bộ unit test bao phủ luồng chính và edge case cho file này.",
                                "Write comprehensive unit tests covering main flows and edge cases for this file."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    } else {
                        prepareStarter(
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
                StarterAction(
                    id: "fix-until-green",
                    icon: "checkmark.seal",
                    title: preferences.tr("Tự sửa đến xanh", "Fix Until Green"),
                    action: {
                        prepareStarter(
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

        if let path = safeActiveRel, aiService.activeChatMode != .ask, aiService.activeProfile?.format != .codexAccount {
            chips.insert(StarterAction(
                id: "impact", icon: "arrow.triangle.branch",
                title: preferences.tr("Phân tích ảnh hưởng", "Trace impact"),
                action: {
                    let request = preferences.tr(
                        "Dùng get_file_outline rồi find_symbol cho tối đa 3 định danh chính. Nêu nơi sử dụng, rủi ro và đề xuất kiểm thử, dẫn đường dẫn và số dòng đã xác minh. Không sửa tệp.",
                        "Use get_file_outline then find_symbol for up to three key symbols. Verify file and line references, explain risks and suggest tests. Do not edit files."
                    )
                    prepareStarter("@\(path) \(request)", mode: .plan, images: [])
                }
            ), at: 1)
        }

        let web = ["html", "htm", "css", "vue", "jsx", "tsx"].contains((safeActiveRel as NSString?)?.pathExtension.lowercased() ?? "")
        let order = web ? ["preview-ui", "fix-bugs", "explain"] : ["explain", "fix-bugs", "write-tests"]
        let sorted = chips.sorted { (order.firstIndex(of: $0.id) ?? 9) < (order.firstIndex(of: $1.id) ?? 9) }
        return GeometryReader { bounds in
            ScrollView {
                VStack(spacing: 16) {
                    IDECodeMarkVector(size: 40, showTileBackground: false)
                        .accessibilityHidden(true)
                    Text(preferences.tr("Bạn muốn làm gì?", "What would you like to do?"))
                        .font(.title2.weight(.medium))
                        .foregroundColor(theme.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Menu {
                        ForEach(sorted) { chip in
                            Button {
                                appInteractions.lightHaptic()
                                chip.action()
                            } label: {
                                Label(chip.title, systemImage: chip.icon)
                            }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            if isCapturingEmptyStatePreview {
                                ProgressView()
                            } else {
                                Text(preferences.tr("Tác vụ", "Actions"))
                                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 38)
                        .background(theme.surface, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .disabled(isBusy || isCapturingEmptyStatePreview || isSubmittingPrompt)
                    .accessibilityHint(preferences.tr("Chọn tác vụ để soạn nháp", "Choose a task to prepare a draft"))
                    .accessibilityIdentifier("agent.starter.9.19.1")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
            .compatibleInteractiveKeyboardDismiss()
            .studioTapToDismissKeyboard()
        }
    }

    private func triggerEmptyStatePreviewFix() {
        guard let capture = onCaptureLivePreview, !isCapturingEmptyStatePreview else { return }
        isCapturingEmptyStatePreview = true
        statusNotice = nil
        let session = aiService.activeSessionID
        let epoch = workspace.projectEpoch
        Task {
            defer { isCapturingEmptyStatePreview = false }
            let capturedData = await capture()
            guard let capturedData, let uiImg = UIImage(data: capturedData) else {
                statusNotice = preferences.tr(
                    "Chưa chụp được Live Web Preview — hãy mở xem trước web trước rồi thử lại.",
                    "Could not capture Live Web Preview — open web preview first."
                )
                return
            }
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(uiImg)
            }.value
            guard let compressed, aiService.activeSessionID == session, workspace.projectEpoch == epoch, !isBusy else { return }
            let attachment = AIAttachmentImage(
                jpegData: compressed.data,
                width: compressed.width,
                height: compressed.height
            )
            prepareStarter(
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
