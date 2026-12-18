import Foundation
import SwiftUI

private enum AIChatSessionDateFormatter {
    private static let shortTime: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .none
        df.timeStyle = .short
        return df
    }()

    private static let shortDate: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "dd/MM"
        return df
    }()

    static func string(for date: Date, isVietnamese: Bool) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return shortTime.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return isVietnamese ? "Hôm qua" : "Yesterday"
        }
        return shortDate.string(from: date)
    }
}

/// Studio AI slide-over chat history drawer with slim 32pt search, pinned & recent sections,
/// swipe/context actions (Pin, Inline Rename, Delete), and quick footer tools including Quota & Tokens.
struct AIChatHistoryDrawer: View {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject var aiService: AIAgentService
    let projectPath: String?
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let onSelectSession: (UUID) -> Void
    let onCreateNewSession: () -> Void
    let onDeleteSession: (UUID) -> Void
    let onOpenQuotaUsage: () -> Void
    let onOpenAISettings: () -> Void
    let onOpenProjectTools: () -> Void
    let onOpenAIArena: () -> Void
    let onOpenSkillCreator: () -> Void
    var onOpenMemoryManager: () -> Void = {}
    var onExportSessionMarkdown: (UUID) -> Void = { _ in }
    let onDismiss: () -> Void

    @State private var searchText: String = ""
    @State private var renamingSessionID: UUID? = nil
    @State private var renameDraft: String = ""

    private var theme: StudioAIChatTheme {
        StudioAIChatTheme.resolve(for: palette)
    }

    private var filtered: [AIChatSession] {
        aiService.filteredSessions(projectPath: projectPath, query: searchText)
    }

    private var pinnedSessions: [AIChatSession] {
        filtered.filter(\.isPinned)
    }

    private var recentSessions: [AIChatSession] {
        filtered.filter { !$0.isPinned }
    }

    var body: some View {
        VStack(spacing: 0) {
            topSearchAndNewChatHeader

            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)

            sessionListContent

            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)

            footerActionsSection
        }
        .background(theme.drawerBackground)
        .studioTapToDismissKeyboard()
    }

    // MARK: - Slim 32pt Search Field + New Chat Button

    private var topSearchAndNewChatHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.textSecondary)

                TextField(
                    isVietnamese ? "Tìm đoạn chat…" : "Search chats…",
                    text: $searchText
                )
                .font(.system(size: 13))
                .foregroundColor(theme.textPrimary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundColor(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(theme.border, lineWidth: 0.5)
            )

            StudioIconChipButton(
                systemImage: "square.and.pencil",
                theme: theme,
                size: 30,
                iconSize: 14,
                tint: theme.textPrimary,
                fill: theme.surface,
                accessibilityLabel: isVietnamese ? "Chat mới" : "New Chat"
            ) {
                appInteractions.lightHaptic()
                StudioKeyboardDismiss.dismiss()
                renamingSessionID = nil
                onCreateNewSession()
                onDismiss()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Pinned & Recent Session Sections

    @ViewBuilder
    private var sessionListContent: some View {
        if filtered.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 24))
                    .foregroundColor(theme.textSecondary.opacity(0.6))
                Text(
                    searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? (isVietnamese ? "Chưa có đoạn chat nào" : "No chats yet")
                        : (isVietnamese ? "Không tìm thấy kết quả" : "No matching chats")
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        } else if #available(iOS 16.0, *) {
            List {
                if !pinnedSessions.isEmpty {
                    Section {
                        ForEach(pinnedSessions) { session in
                            listSessionRow(session)
                        }
                    } header: {
                        sectionHeader(isVietnamese ? "Đã ghim" : "Pinned")
                    }
                }

                if !recentSessions.isEmpty {
                    Section {
                        ForEach(recentSessions) { session in
                            listSessionRow(session)
                        }
                    } header: {
                        sectionHeader(isVietnamese ? "Gần đây" : "Recent")
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.drawerBackground)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if !pinnedSessions.isEmpty {
                        sectionHeader(isVietnamese ? "Đã ghim" : "Pinned")
                            .padding(.horizontal, 12)
                            .padding(.top, 9)
                            .padding(.bottom, 2)
                        ForEach(pinnedSessions) { session in
                            sessionRowBody(session)
                                .padding(.horizontal, 8)
                        }
                    }

                    if !recentSessions.isEmpty {
                        sectionHeader(isVietnamese ? "Gần đây" : "Recent")
                            .padding(.horizontal, 12)
                            .padding(.top, pinnedSessions.isEmpty ? 9 : 13)
                            .padding(.bottom, 2)
                        ForEach(recentSessions) { session in
                            sessionRowBody(session)
                                .padding(.horizontal, 8)
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(theme.textSecondary)
            .textCase(nil)
    }

    @available(iOS 16.0, *)
    private func listSessionRow(_ session: AIChatSession) -> some View {
        sessionRowBody(session)
            .listRowInsets(EdgeInsets(top: 1.5, leading: 8, bottom: 1.5, trailing: 8))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    aiService.togglePinSession(id: session.id)
                } label: {
                    Label(
                        session.isPinned
                            ? (isVietnamese ? "Bỏ ghim" : "Unpin")
                            : (isVietnamese ? "Ghim" : "Pin"),
                        systemImage: session.isPinned ? "pin.slash" : "pin"
                    )
                }
                .tint(.orange)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    if renamingSessionID == session.id {
                        renamingSessionID = nil
                    }
                    onDeleteSession(session.id)
                } label: {
                    Label(isVietnamese ? "Xóa" : "Delete", systemImage: "trash")
                }

                Button {
                    beginRenaming(session)
                } label: {
                    Label(isVietnamese ? "Đổi tên" : "Rename", systemImage: "pencil")
                }
                .tint(.blue)
            }
    }

    @ViewBuilder
    private func sessionRowBody(_ session: AIChatSession) -> some View {
        let isActive = (session.id == aiService.activeSessionID)
        let isRenaming = (renamingSessionID == session.id)

        if isRenaming {
            HStack(spacing: 6) {
                TextField(
                    isVietnamese ? "Tên đoạn chat…" : "Chat title…",
                    text: $renameDraft
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .submitLabel(.done)
                .onSubmit {
                    commitRename(sessionID: session.id)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(theme.canvas)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )

                StudioIconChipButton(
                    systemImage: "checkmark",
                    theme: theme,
                    size: 26,
                    iconSize: 11,
                    weight: .bold,
                    tint: .white,
                    fill: theme.accent,
                    borderColor: theme.accent.opacity(0.4),
                    accessibilityLabel: isVietnamese ? "Lưu tên" : "Save Title"
                ) {
                    commitRename(sessionID: session.id)
                }

                StudioIconChipButton(
                    systemImage: "xmark",
                    theme: theme,
                    size: 26,
                    iconSize: 10.5,
                    weight: .bold,
                    tint: theme.textSecondary,
                    fill: theme.elevatedChip,
                    accessibilityLabel: isVietnamese ? "Huỷ đổi tên" : "Cancel Rename"
                ) {
                    renamingSessionID = nil
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(theme.border, lineWidth: 0.5)
            )
        } else {
            HStack(spacing: 7) {
                let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                let searchExcerpt: String? = trimmedSearch.isEmpty
                    ? nil
                    : aiService.searchExcerpt(for: session, query: trimmedSearch)

                Button {
                    StudioKeyboardDismiss.dismiss()
                    onSelectSession(session.id)
                    onDismiss()
                } label: {
                    HStack(spacing: 7) {
                        if session.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(theme.warning)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.title.isEmpty ? (isVietnamese ? "Phiên mới" : "New Chat") : session.title)
                                .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                                .foregroundColor(theme.textPrimary)
                                .lineLimit(1)

                            if let searchExcerpt, !searchExcerpt.isEmpty {
                                Text(searchExcerpt)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundColor(theme.accent.opacity(theme.isDark ? 0.90 : 0.85))
                                    .lineLimit(2)
                            }

                            let msgCount = aiService.liveMessages(for: session).filter { $0.role != .system }.count
                            let dateLabel = AIChatSessionDateFormatter.string(for: session.updatedAt, isVietnamese: isVietnamese)
                            Text(
                                msgCount > 0
                                    ? "\(dateLabel) · \(msgCount) \(isVietnamese ? "tin" : "msgs")"
                                    : dateLabel
                            )
                            .font(.system(size: 10.5))
                            .foregroundColor(theme.textSecondary)
                            .lineLimit(1)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    sessionActionButtons(for: session)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                isActive
                    ? theme.accent.opacity(theme.isDark ? 0.16 : 0.10)
                    : Color.clear
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isActive ? theme.accent.opacity(0.28) : Color.clear,
                        lineWidth: 0.5
                    )
            )
            .contextMenu {
                sessionActionButtons(for: session)
            }
        }
    }

    @ViewBuilder
    private func sessionActionButtons(for session: AIChatSession) -> some View {
        Button {
            aiService.togglePinSession(id: session.id)
        } label: {
            Label(
                session.isPinned
                    ? (isVietnamese ? "Bỏ ghim" : "Unpin")
                    : (isVietnamese ? "Ghim đoạn chat" : "Pin Chat"),
                systemImage: session.isPinned ? "pin.slash" : "pin"
            )
        }

        Button {
            beginRenaming(session)
        } label: {
            Label(isVietnamese ? "Đổi tên" : "Rename", systemImage: "pencil")
        }

        Button {
            StudioKeyboardDismiss.dismiss()
            onDismiss()
            onExportSessionMarkdown(session.id)
        } label: {
            Label(
                isVietnamese ? "Xuất Markdown (.md)" : "Export Markdown (.md)",
                systemImage: "square.and.arrow.up"
            )
        }

        Divider()

        Button(role: .destructive) {
            if renamingSessionID == session.id {
                renamingSessionID = nil
            }
            onDeleteSession(session.id)
        } label: {
            Label(isVietnamese ? "Xóa đoạn chat" : "Delete Chat", systemImage: "trash")
        }
    }

    // MARK: - Footer Quick Access Rows

    private var footerActionsSection: some View {
        VStack(spacing: 1.5) {
            drawerFooterButton(
                title: isVietnamese ? "Bộ nhớ AI" : "AI Memory",
                icon: "bookmark",
                iconTint: theme.accent
            ) {
                StudioKeyboardDismiss.dismiss()
                onDismiss()
                onOpenMemoryManager()
            }

            let canExportActive = aiService.canExportActiveSession
            drawerFooterButton(
                title: isVietnamese ? "Xuất đoạn chat (.md)" : "Export Current Chat",
                icon: "square.and.arrow.up",
                iconTint: theme.textSecondary
            ) {
                StudioKeyboardDismiss.dismiss()
                if canExportActive, let activeID = aiService.activeSessionID {
                    onDismiss()
                    onExportSessionMarkdown(activeID)
                } else {
                    onDismiss()
                }
            }
            .disabled(!canExportActive)
            .opacity(canExportActive ? 1.0 : 0.45)

            drawerFooterButton(
                title: isVietnamese ? "Token & Hạn mức (Giờ / Tuần)" : "Tokens & Quotas (Hourly / Weekly)",
                icon: "chart.bar.xaxis",
                iconTint: theme.accent
            ) {
                StudioKeyboardDismiss.dismiss()
                onDismiss()
                onOpenQuotaUsage()
            }

            drawerFooterButton(
                title: isVietnamese ? "Cài đặt AI & MCP Servers" : "AI Settings & MCP Servers",
                icon: "slider.horizontal.3",
                iconTint: theme.textSecondary
            ) {
                StudioKeyboardDismiss.dismiss()
                onDismiss()
                onOpenAISettings()
            }

            drawerFooterButton(
                title: isVietnamese ? "Project Memory & Checkpoints" : "Project Memory & Checkpoints",
                icon: "square.stack.3d.up",
                iconTint: theme.textSecondary
            ) {
                StudioKeyboardDismiss.dismiss()
                onDismiss()
                onOpenProjectTools()
            }

            drawerFooterButton(
                title: "AI Arena",
                icon: "square.split.2x1",
                iconTint: theme.textSecondary
            ) {
                StudioKeyboardDismiss.dismiss()
                onDismiss()
                onOpenAIArena()
            }

            drawerFooterButton(
                title: isVietnamese ? "Quản lý '/' Skills" : "Manage '/' Skills",
                icon: "slash.circle",
                iconTint: theme.textSecondary
            ) {
                StudioKeyboardDismiss.dismiss()
                onDismiss()
                onOpenSkillCreator()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func drawerFooterButton(
        title: String,
        icon: String,
        iconTint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(iconTint)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Rename Helpers

    private func beginRenaming(_ session: AIChatSession) {
        renameDraft = session.title
        renamingSessionID = session.id
    }

    private func commitRename(sessionID: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            aiService.renameSession(id: sessionID, title: trimmed)
        }
        renamingSessionID = nil
    }
}
