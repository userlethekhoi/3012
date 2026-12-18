import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

public struct QueuedAgentPrompt: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let mode: AgentChatMode
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        text: String,
        mode: AgentChatMode = .agent,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.mode = mode
        self.createdAt = createdAt
    }
}

// MARK: - 11. Chat Session History Policy & Hygiene (Pure Foundation)

public struct ChatSessionHistoryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let workspacePath: String?
    public let isPinned: Bool
    public let updatedAt: Date
    public let messageRoles: [String]

    public init(
        id: UUID,
        workspacePath: String?,
        isPinned: Bool = false,
        updatedAt: Date = Date(),
        messageRoles: [String]
    ) {
        self.id = id
        self.workspacePath = workspacePath
        self.isPinned = isPinned
        self.updatedAt = updatedAt
        self.messageRoles = messageRoles
    }
}

public struct ChatMessageFingerprint: Equatable, Sendable {
    public let id: UUID
    public let roleRaw: String
    public let text: String

    public init(id: UUID, roleRaw: String, text: String) {
        self.id = id
        self.roleRaw = roleRaw
        self.text = text
    }
}

public enum ChatSessionHistoryCore {
    /// Strict >= 1 user message rule: a session only qualifies for History, persistence,
    /// or Markdown export when it contains at least one `.user` role message.
    /// Empty drafts and `.system`-only announcements (e.g. model refresh notices) are excluded.
    public static func hasAtLeastOneUserMessage(roles: [String]) -> Bool {
        roles.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "user" }
    }

    /// Evaluates history eligibility using live `activeRoles` when `entry.id == activeSessionID`.
    public static func isHistoryEligible(
        entry: ChatSessionHistoryEntry,
        activeSessionID: UUID?,
        activeRoles: [String]
    ) -> Bool {
        let liveRoles = (entry.id == activeSessionID) ? activeRoles : entry.messageRoles
        return hasAtLeastOneUserMessage(roles: liveRoles)
    }

    /// Returns only history-eligible (>= 1 user message) sessions sorted pinned-first, then newest `updatedAt`.
    public static func filterHistoryEligible(
        _ entries: [ChatSessionHistoryEntry],
        activeSessionID: UUID?,
        activeRoles: [String]
    ) -> [ChatSessionHistoryEntry] {
        entries
            .filter { isHistoryEligible(entry: $0, activeSessionID: activeSessionID, activeRoles: activeRoles) }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    /// Prunes all 0-user-message drafts/ghosts (including legacy `workspacePath == nil` ghosts)
    /// and enforces per-project & global history caps without evicting real chats due to empty drafts.
    public static func pruneForPersistence(
        _ entries: [ChatSessionHistoryEntry],
        activeSessionID: UUID?,
        activeRoles: [String],
        maxPerProject: Int = 15,
        maxTotal: Int = 60,
        canonicalizePath: (String) -> String = { $0 }
    ) -> [UUID] {
        let eligible = filterHistoryEligible(
            entries,
            activeSessionID: activeSessionID,
            activeRoles: activeRoles
        )
        var perProjectCounts: [String: Int] = [:]
        var keptIDs: [UUID] = []
        let safePerProject = max(1, maxPerProject)
        let safeTotal = max(1, maxTotal)
        for entry in eligible {
            let bucket: String
            if let ws = entry.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines), !ws.isEmpty {
                bucket = canonicalizePath(ws)
            } else {
                bucket = "__global__"
            }
            let count = perProjectCounts[bucket, default: 0]
            let isActive = (entry.id == activeSessionID)
            if isActive || entry.isPinned || (count < safePerProject && keptIDs.count < safeTotal) {
                keptIDs.append(entry.id)
                perProjectCounts[bucket] = count + 1
            }
        }
        return keptIDs
    }

    /// Returns `true` only when conversation messages materially changed (count, IDs, roles, or text),
    /// ensuring viewing/switching sessions or app backgrounding never scrambles `updatedAt`.
    public static func didMessagesChange(
        previous: [ChatMessageFingerprint],
        current: [ChatMessageFingerprint]
    ) -> Bool {
        previous != current
    }

    /// Derives a concise title from the first non-empty user message text.
    public static func defaultTitle(
        fromUserTexts texts: [String],
        fallback: String = "Phiên mới"
    ) -> String {
        for raw in texts {
            let collapsed = raw
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !collapsed.isEmpty {
                return String(collapsed.prefix(34))
            }
        }
        return fallback
    }
}

// MARK: - 10. Structured Multi-Turn Protocol, Context Governor & Autonomous Resilience (v9.17)
