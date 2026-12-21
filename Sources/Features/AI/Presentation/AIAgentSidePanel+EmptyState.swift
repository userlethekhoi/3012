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
        let visible = expandedStarters ? sorted : Array(sorted.prefix(4))
        let columns = starterTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 136), spacing: 12)]
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                starterHero(theme, path: safeActiveRel)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visible) { chip in
                        Button {
                            appInteractions.lightHaptic()
                            chip.action()
                        } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    if chip.id == "preview-ui" && isCapturingEmptyStatePreview {
                                        ProgressView().frame(width: 32, height: 32)
                                    } else {
                                        Image(systemName: chip.icon)
                                            .font(.headline)
                                            .foregroundColor(theme.accent)
                                            .frame(width: 32, height: 32)
                                            .background(theme.accent.opacity(0.13), in: Circle())
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.left")
                                        .font(.footnote.weight(.medium))
                                        .foregroundColor(theme.textSecondary)
                                }
                                .accessibilityHidden(true)
                                Text(chip.title)
                                    .font(.callout.weight(.semibold))
                                    .multilineTextAlignment(.leading)
                                    .foregroundColor(theme.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 106, alignment: .topLeading)
                            .background(theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(theme.borderStrong))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy || isCapturingEmptyStatePreview || isSubmittingPrompt)
                    }
                }
                if sorted.count > 4 {
                    Button {
                        withAnimation(reduceAgentMotion ? nil : .easeInOut(duration: 0.18)) { expandedStarters.toggle() }
                    } label: {
                        Label(expandedStarters
                            ? L10n.tr("Thu gọn", "Show less", zh: "收起", ja: "折りたたむ", ko: "접기", ru: "Свернуть", es: "Ver menos")
                            : L10n.tr("Tác vụ khác", "More actions", zh: "更多操作", ja: "その他の操作", ko: "더 보기", ru: "Другие действия", es: "Más acciones"),
                              systemImage: expandedStarters ? "chevron.up" : "chevron.down")
                            .font(.callout.weight(.semibold)).foregroundColor(theme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .frame(maxWidth: 500)
            .padding(.horizontal, 14).padding(.vertical, 22)
            .frame(maxWidth: .infinity)
        }
        .compatibleInteractiveKeyboardDismiss()
        .studioTapToDismissKeyboard()
    }

    private func starterHero(_ theme: StudioAIChatTheme, path: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                IDECodeMarkVector(size: 28, showTileBackground: false).accessibilityHidden(true)
                Text(verbatim: "3012 Agent").font(.headline).foregroundColor(theme.accent)
            }
            Text(preferences.tr("Bạn muốn làm gì?", "What would you like to do?"))
                .font(.title.bold()).foregroundColor(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("Chọn tác vụ để soạn yêu cầu trước khi gửi.", "Choose a task to draft a request before sending."))
                .font(.subheadline).foregroundColor(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let path {
                Label((path as NSString).lastPathComponent, systemImage: "doc.text")
                    .font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundColor(theme.textPrimary)
                    .background(theme.elevatedChip, in: Capsule())
                    .accessibilityLabel(Text(verbatim: path))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [theme.accent.opacity(0.16), theme.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(theme.accent.opacity(0.28)))
        .accessibilityIdentifier("agent.starter.9.19.1")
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
