import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Multi-Session Chat History
    private var sessionsFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sessions.json")
    }

    var freeLLMDirectoryCacheFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("freellm_directory_cache.json")
    }

    var activeIsolationState: (isBusiness: Bool, boundaryID: String?) {
        guard let active = activeProfile else { return (false, nil) }
        let isBiz = isProfileBusinessIsolated(active)
        return (isBiz, isolationBoundaryID(for: active, isBusiness: isBiz))
    }

    public func currentIsolationSnapshot(for profileID: UUID) -> (isBusinessIsolated: Bool, boundaryID: String?)? {
        guard let profile = self.profile(id: profileID) else { return nil }
        let isBiz = isProfileBusinessIsolated(profile)
        return (isBiz, isolationBoundaryID(for: profile, isBusiness: isBiz))
    }

    private func matchingBusinessProfile(
        for session: AIChatSession,
        in businessProfiles: [AIProviderProfile]
    ) -> AIProviderProfile? {
        guard !businessProfiles.isEmpty else { return nil }
        for msg in session.messages {
            if let codexID = msg.pendingCodexProfileID,
               let matched = businessProfiles.first(where: { $0.id == codexID }) {
                return matched
            }
            guard let label = msg.providerLabel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !label.isEmpty else {
                continue
            }
            for profile in businessProfiles {
                let wsName = profile.localWorkspaceName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                if wsName.count >= 3 && wsName != "personal" && (label == wsName || label.contains(wsName)) {
                    return profile
                }
                let profName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if profName.count >= 4
                    && profName != "chatgpt"
                    && profName != "codex"
                    && profName != "openai"
                    && (label == profName || label.contains(profName)) {
                    return profile
                }
            }
        }
        return nil
    }

    func isSessionCompatibleWithActiveBoundary(_ session: AIChatSession) -> Bool {
        let current = activeIsolationState
        if current.isBusiness {
            guard session.hasExplicitIsolation, session.isBusinessIsolated else { return false }
            return session.isolationBoundaryID == current.boundaryID
        }
        if session.isBusinessIsolated || session.isolationBoundaryID != nil {
            return false
        }
        if !session.hasExplicitIsolation {
            if session.messages.contains(where: { AIChatSession.messageIndicatesBusinessWorkspace($0) }) {
                return false
            }
            let businessProfiles = profiles.filter { isProfileBusinessIsolated($0) }
            if matchingBusinessProfile(for: session, in: businessProfiles) != nil {
                return false
            }
        }
        return true
    }

    func enterDraftState() {
        activeSessionID = nil
        setMessagesWithoutSync([])
    }

    func pruneEmptySessionsInMemory() -> Bool {
        let beforeCount = sessions.count
        var removedIDs: [UUID] = []
        sessions.removeAll { session in
            let eligible = isSessionHistoryEligible(session)
            if !eligible {
                removedIDs.append(session.id)
            }
            return !eligible
        }
        for id in removedIDs {
            clearDraft(for: id)
            if activeSessionID == id {
                activeSessionID = nil
            }
        }
        return sessions.count != beforeCount
    }

    @discardableResult
    public func ensureActiveSessionForUserMessage(
        for profile: AIProviderProfile? = nil,
        firstUserText: String? = nil
    ) -> UUID {
        let effectiveProfile = profile ?? activeProfile
        let isBiz = effectiveProfile.map { isProfileBusinessIsolated($0) } ?? false
        let boundaryID = effectiveProfile.flatMap { isolationBoundaryID(for: $0, isBusiness: isBiz) }
        let canonicalWorkspace: String? = currentProjectPath.flatMap { raw in
            let c = Self.canonicalizeProjectPath(raw)
            return c.isEmpty ? nil : c
        }

        if let activeID = activeSessionID,
           let idx = sessions.firstIndex(where: { $0.id == activeID }) {
            let session = sessions[idx]
            let matches = (session.isBusinessIsolated == isBiz)
                && (session.isolationBoundaryID == boundaryID)
                && (!isBiz || session.hasExplicitIsolation)
            if matches {
                if let canonicalWorkspace, session.workspacePath == nil {
                    sessions[idx].workspacePath = canonicalWorkspace
                }
                return activeID
            }
            flushHistoryToDisk()
            setMessagesWithoutSync([])
        }

        let title = ChatSessionHistoryCore.defaultTitle(
            fromUserTexts: firstUserText.map { [$0] } ?? [],
            fallback: "Phiên mới"
        )
        var fresh = AIChatSession(
            title: title,
            messages: [],
            isolationBoundaryID: boundaryID,
            isBusinessIsolated: isBiz
        )
        fresh.workspacePath = canonicalWorkspace
        sessions.insert(fresh, at: 0)
        activeSessionID = fresh.id
        return fresh.id
    }

    public func ensureActiveSessionMatchesBoundary(for profile: AIProviderProfile? = nil) {
        let effectiveProfile = profile ?? activeProfile
        let isBiz = effectiveProfile.map { isProfileBusinessIsolated($0) } ?? false
        let boundaryID = effectiveProfile.flatMap { isolationBoundaryID(for: $0, isBusiness: isBiz) }
        if let activeID = activeSessionID,
           let idx = sessions.firstIndex(where: { $0.id == activeID }) {
            let session = sessions[idx]
            let matches = (session.isBusinessIsolated == isBiz)
                && (session.isolationBoundaryID == boundaryID)
                && (!isBiz || session.hasExplicitIsolation)
            if matches {
                if !isSessionHistoryEligible(session) {
                    clearDraft(for: activeID)
                    sessions.remove(at: idx)
                    enterDraftState()
                    persistSessions()
                }
                return
            }
            flushHistoryToDisk()
            let didPrune = pruneEmptySessionsInMemory()
            enterDraftState()
            if didPrune {
                persistSessions()
            }
            return
        }
        if activeSessionID != nil {
            enterDraftState()
        } else if !messages.isEmpty && !hasActiveUserMessages {
            setMessagesWithoutSync([])
        }
    }

    private static let maxDecodedAttachmentBytesTotal = 16 * 1024 * 1024

    func setMessagesWithoutSync(_ newMessages: [AIChatMessage]) {
        let wasLoading = isLoadingSession
        isLoadingSession = true
        messages = newMessages
        isLoadingSession = wasLoading
    }

    func loadSessions() {
        var shouldPersistCleaned = false
        isLoadingSession = true
        if let data = try? Data(contentsOf: sessionsFileURL),
           let decoded = try? JSONDecoder().decode([AIChatSession].self, from: data),
           !decoded.isEmpty {
            var remainingAttachmentBudget = Self.maxDecodedAttachmentBytesTotal
            let businessProfiles = profiles.filter { isProfileBusinessIsolated($0) }
            let migrated: [AIChatSession] = decoded.map { session in
                var restored = session
                if restored.isolationBoundaryID != nil {
                    restored.isBusinessIsolated = true
                } else if !restored.hasExplicitIsolation && !restored.isBusinessIsolated {
                    if let matchedBiz = matchingBusinessProfile(for: restored, in: businessProfiles) {
                        restored.isBusinessIsolated = true
                        restored.isolationBoundaryID = isolationBoundaryID(for: matchedBiz, isBusiness: true)
                            ?? AIChatSession.legacyBusinessBoundaryID
                        restored.hasExplicitIsolation = true
                    } else if restored.messages.contains(where: { AIChatSession.messageIndicatesBusinessWorkspace($0) }) {
                        restored.isBusinessIsolated = true
                        restored.isolationBoundaryID = AIChatSession.legacyBusinessBoundaryID
                    }
                }
                let keepAttachmentsFromIndex = max(0, restored.messages.count - 4)
                for index in restored.messages.indices {
                    if restored.messages[index].isStreaming {
                        restored.messages[index].isStreaming = false
                        restored.messages[index].text += "\n\n_(Phiên trước bị gián đoạn / Previous response interrupted)_"
                    }
                    if !restored.messages[index].attachedImages.isEmpty {
                        if index < keepAttachmentsFromIndex {
                            restored.messages[index].attachedImages = []
                        } else {
                            var keptImages: [AIAttachmentImage] = []
                            for img in restored.messages[index].attachedImages {
                                let sz = img.jpegData.count
                                if sz <= remainingAttachmentBudget {
                                    keptImages.append(img)
                                    remainingAttachmentBudget -= sz
                                }
                            }
                            restored.messages[index].attachedImages = keptImages
                        }
                    }
                }
                // Upgrade migration: clear legacy pre-populated welcome bubble so users get a clean empty canvas.
                if restored.messages.count == 1,
                   restored.messages[0].role == .assistant,
                   (restored.messages[0].text.contains("Xin chào! Mình là **3012 Coding Agent**")
                    || restored.messages[0].text.contains("Đã làm mới phiên trò chuyện.")) {
                    restored.messages = []
                }
                return restored
            }
            // Purge pre-existing empty / 0-user-message sessions (including legacy workspacePath == nil ghosts).
            let cleaned = migrated.filter {
                ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: $0.messages.map(\.role.rawValue))
            }
            shouldPersistCleaned = (cleaned.count != decoded.count)
            sessions = cleaned
            if let compatible = sessions
                .filter({ isSessionCompatibleWithActiveBoundary($0) })
                .sorted(by: { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                    return lhs.updatedAt > rhs.updatedAt
                })
                .first {
                activeSessionID = compatible.id
                messages = compatible.messages
            } else {
                activeSessionID = nil
                messages = []
            }
        } else {
            sessions = []
            activeSessionID = nil
            messages = []
        }
        isLoadingSession = false
        if shouldPersistCleaned {
            persistSessions()
        }
    }

    func scheduleSessionSync() {
        guard !isLoadingSession else { return }
        if messages.contains(where: \.isStreaming) {
            guard sessionCheckpointTask == nil else { return }
            sessionCheckpointTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                guard let self else { return }
                self.sessionCheckpointTask = nil
                self.syncMessagesToActiveSession()
            }
        } else {
            sessionCheckpointTask?.cancel()
            sessionCheckpointTask = nil
            syncMessagesToActiveSession()
        }
    }

    public func flushHistoryToDisk() {
        sessionCheckpointTask?.cancel()
        sessionCheckpointTask = nil
        syncMessagesToActiveSession()
    }

    func syncMessagesToActiveSession() {
        guard !isLoadingSession else { return }
        if !hasActiveUserMessages {
            if let activeID = activeSessionID {
                clearDraft(for: activeID)
                let hadEntry = sessions.contains(where: { $0.id == activeID })
                sessions.removeAll { $0.id == activeID }
                activeSessionID = nil
                if hadEntry {
                    persistSessions()
                }
            }
            return
        }

        if activeSessionID == nil || !sessions.contains(where: { $0.id == activeSessionID }) {
            let firstUserText = messages.first(where: { $0.role == .user && !$0.text.isEmpty })?.text
            _ = ensureActiveSessionForUserMessage(firstUserText: firstUserText)
        }

        guard let activeSessionID,
              let idx = sessions.firstIndex(where: { $0.id == activeSessionID }) else {
            return
        }

        let prevFingerprints = sessions[idx].messages.map {
            ChatMessageFingerprint(id: $0.id, roleRaw: $0.role.rawValue, text: $0.text)
        }
        let nextFingerprints = messages.map {
            ChatMessageFingerprint(id: $0.id, roleRaw: $0.role.rawValue, text: $0.text)
        }
        let didMateriallyChange = ChatSessionHistoryCore.didMessagesChange(
            previous: prevFingerprints,
            current: nextFingerprints
        )
        let didPayloadChange = (sessions[idx].messages != messages)

        var didTitleChange = false
        if sessions[idx].title == "Phiên mới" || sessions[idx].title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let userTexts = messages.filter { $0.role == .user }.map(\.text)
            let derivedTitle = ChatSessionHistoryCore.defaultTitle(fromUserTexts: userTexts, fallback: "Phiên mới")
            if derivedTitle != sessions[idx].title {
                sessions[idx].title = derivedTitle
                didTitleChange = true
            }
        }

        guard didMateriallyChange || didPayloadChange || didTitleChange else {
            return
        }

        sessions[idx].messages = messages
        if didMateriallyChange {
            sessions[idx].updatedAt = Date()
        }
        persistSessions()
    }

    static func pruneSessions(
        _ raw: [AIChatSession],
        keepingActiveID: UUID?,
        activeMessages: [AIChatMessage]
    ) -> [AIChatSession] {
        let entries = raw.map { session in
            ChatSessionHistoryEntry(
                id: session.id,
                workspacePath: session.workspacePath,
                isPinned: session.isPinned,
                updatedAt: session.updatedAt,
                messageRoles: session.messages.map(\.role.rawValue)
            )
        }
        let keptIDs = ChatSessionHistoryCore.pruneForPersistence(
            entries,
            activeSessionID: keepingActiveID,
            activeRoles: activeMessages.map(\.role.rawValue),
            maxPerProject: 15,
            maxTotal: 60,
            canonicalizePath: Self.canonicalizeProjectPath
        )
        let byID = Dictionary(raw.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return keptIDs.compactMap { byID[$0] }
    }

    func persistSessions() {
        guard !isLoadingSession else { return }
        let snapshot = Self.pruneSessions(sessions, keepingActiveID: activeSessionID, activeMessages: messages)
        if snapshot.map(\.id) != sessions.map(\.id) {
            let keptSet = Set(snapshot.map(\.id))
            for removed in sessions where !keptSet.contains(removed.id) {
                clearDraft(for: removed.id)
                if activeSessionID == removed.id {
                    activeSessionID = nil
                }
            }
            sessions = snapshot
        }
        let fileURL = sessionsFileURL
        // A serial queue preserves snapshot order; JSON encoding and atomic
        // disk writes must not stall typing or streaming on the main actor.
        sessionIOQueue.async { [weak self] in
            let errorMessage: String? = autoreleasepool {
                do {
                    let data = try JSONEncoder().encode(snapshot)
                    try data.write(to: fileURL, options: .atomic)
                    return nil
                } catch { return error.localizedDescription }
            }
            Task { @MainActor [weak self] in self?.historySaveError = errorMessage }
        }
    }

    public func activateProject(_ path: String) {
        let canonical = Self.canonicalizeProjectPath(path)
        let currentCanonical = currentProjectPath.map { Self.canonicalizeProjectPath($0) }
        guard canonical != currentCanonical else {
            if currentProjectPath != canonical {
                currentProjectPath = canonical
            }
            return
        }
        stopGenerating()
        clearPromptQueue()
        flushHistoryToDisk()
        currentProjectPath = canonical
        var didMutateSessions = pruneEmptySessionsInMemory()
        for idx in sessions.indices {
            if let wsPath = sessions[idx].workspacePath,
               Self.canonicalizeProjectPath(wsPath) == canonical,
               sessions[idx].workspacePath != canonical {
                sessions[idx].workspacePath = canonical
                didMutateSessions = true
            }
        }
        if let session = sessions
            .filter({ session in
                guard let wsPath = session.workspacePath else { return false }
                return Self.canonicalizeProjectPath(wsPath) == canonical
                    && isSessionCompatibleWithActiveBoundary(session)
                    && ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: session.messages.map(\.role.rawValue))
            })
            .sorted(by: { $0.updatedAt > $1.updatedAt })
            .first {
            if didMutateSessions {
                persistSessions()
            }
            activeSessionID = session.id
            setMessagesWithoutSync(session.messages)
        } else {
            enterDraftState()
            if didMutateSessions {
                persistSessions()
            }
        }
    }

    public func createNewSession() {
        stopGenerating()
        flushHistoryToDisk()
        let didPrune = pruneEmptySessionsInMemory()
        if activeSessionID == nil && messages.isEmpty {
            if didPrune {
                persistSessions()
            }
            return
        }
        enterDraftState()
        if didPrune {
            persistSessions()
        }
    }

    public func clearProjectSessions() {
        stopGenerating()
        let removedIDs = sessions
            .filter {
                sessionMatchesCurrentProject($0)
                    && isSessionCompatibleWithActiveBoundary($0)
            }
            .map(\.id)
        for id in removedIDs {
            clearDraft(for: id)
        }
        sessions.removeAll {
            sessionMatchesCurrentProject($0)
                && isSessionCompatibleWithActiveBoundary($0)
        }
        enterDraftState()
        persistSessions()
    }
}
