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

/// ChatGPT / Claude-style left slide-over chat history drawer with search, pinned & recent sections,
/// swipe/context actions (Pin, Inline Rename, Delete), and quick footer tools.
struct AIChatHistoryDrawer: View {
    @ObservedObject var aiService: AIAgentService
    let projectPath: String?
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let onSelectSession: (UUID) -> Void
    let onCreateNewSession: () -> Void
    let onDeleteSession: (UUID) -> Void
    let onOpenAISettings: () -> Void
    let onOpenProjectTools: () -> Void
    let onOpenAIArena: () -> Void
    let onOpenSkillCreator: () -> Void
    let onDismiss: () -> Void

    @State private var searchText: String = ""
    @State private var renamingSessionID: UUID? = nil
    @State private var renameDraft: String = ""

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

            Divider().overlay(AIChatBrandingHelper.subtleHairlineColor(palette))

            sessionListContent

            Divider().overlay(AIChatBrandingHelper.subtleHairlineColor(palette))

            footerActionsSection
        }
        .background(Color(hex: palette.sidebarBackground))
    }

    // MARK: - Top Search Field + New Chat Button

    private var topSearchAndNewChatHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))

                TextField(
                    isVietnamese ? "Tìm đoạn chat..." : "Search chats...",
                    text: $searchText
                )
                .font(.system(size: 14))
                .foregroundColor(Color(hex: palette.foreground))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                renamingSessionID = nil
                onCreateNewSession()
                onDismiss()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(width: 36, height: 36)
                    .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isVietnamese ? "Chat mới" : "New Chat")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Pinned & Recent Session Sections

    @ViewBuilder
    private var sessionListContent: some View {
        if filtered.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 26))
                    .foregroundColor(Color(hex: palette.gutterForeground).opacity(0.6))
                Text(
                    searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? (isVietnamese ? "Chưa có đoạn chat nào" : "No chats yet")
                        : (isVietnamese ? "Không tìm thấy kết quả" : "No matching chats")
                )
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(Color(hex: palette.gutterForeground))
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
            .background(Color(hex: palette.sidebarBackground))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !pinnedSessions.isEmpty {
                        sectionHeader(isVietnamese ? "Đã ghim" : "Pinned")
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                        ForEach(pinnedSessions) { session in
                            sessionRowBody(session)
                                .padding(.horizontal, 8)
                        }
                    }

                    if !recentSessions.isEmpty {
                        sectionHeader(isVietnamese ? "Gần đây" : "Recent")
                            .padding(.horizontal, 12)
                            .padding(.top, pinnedSessions.isEmpty ? 10 : 14)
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
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(Color(hex: palette.gutterForeground))
            .textCase(nil)
    }

    @available(iOS 16.0, *)
    private func listSessionRow(_ session: AIChatSession) -> some View {
        sessionRowBody(session)
            .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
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
                    isVietnamese ? "Tên đoạn chat..." : "Chat title...",
                    text: $renameDraft
                )
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(Color(hex: palette.foreground))
                .submitLabel(.done)
                .onSubmit {
                    commitRename(sessionID: session.id)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(hex: palette.editorBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Button {
                    commitRename(sessionID: session.id)
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 28, height: 28)
                        .background(Color(hex: palette.accent))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button {
                    renamingSessionID = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 28, height: 28)
                        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            HStack(spacing: 8) {
                Button {
                    onSelectSession(session.id)
                    onDismiss()
                } label: {
                    HStack(spacing: 8) {
                        if session.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.orange)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.title.isEmpty ? (isVietnamese ? "Phiên mới" : "New Chat") : session.title)
                                .font(.system(size: 13.5, weight: isActive ? .semibold : .regular))
                                .foregroundColor(Color(hex: palette.foreground))
                                .lineLimit(1)

                            let msgCount = session.messages.filter { $0.role != .system }.count
                            let dateLabel = AIChatSessionDateFormatter.string(for: session.updatedAt, isVietnamese: isVietnamese)
                            Text(
                                msgCount > 0
                                    ? "\(dateLabel) • \(msgCount) \(isVietnamese ? "tin" : "msgs")"
                                    : dateLabel
                            )
                            .font(.system(size: 11))
                            .foregroundColor(Color(hex: palette.gutterForeground))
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
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isActive
                    ? Color(hex: palette.accent).opacity(palette.isDark ? 0.18 : 0.12)
                    : Color.clear
            )
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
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
        VStack(spacing: 2) {
            drawerFooterButton(
                title: isVietnamese ? "Cài đặt AI & MCP Servers" : "AI Settings & MCP Servers",
                icon: "slider.horizontal.3"
            ) {
                onDismiss()
                onOpenAISettings()
            }

            drawerFooterButton(
                title: isVietnamese ? "Project Memory & Checkpoints" : "Project Memory & Checkpoints",
                icon: "square.stack.3d.up"
            ) {
                onDismiss()
                onOpenProjectTools()
            }

            drawerFooterButton(
                title: "AI Arena",
                icon: "square.split.2x1"
            ) {
                onDismiss()
                onOpenAIArena()
            }

            drawerFooterButton(
                title: isVietnamese ? "Quản lý '/' Skills" : "Manage '/' Skills",
                icon: "slash.circle"
            ) {
                onDismiss()
                onOpenSkillCreator()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private func drawerFooterButton(
        title: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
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
