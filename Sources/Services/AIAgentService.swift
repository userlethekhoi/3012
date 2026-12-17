import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

public struct AgentSkill: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var slashCommand: String
    public var title: String
    public var summary: String
    public var instruction: String
    public let isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        slashCommand: String,
        title: String,
        summary: String,
        instruction: String,
        isBuiltIn: Bool = false
    ) {
        let normalized = slashCommand.hasPrefix("/") ? slashCommand : "/\(slashCommand)"
        self.id = id
        self.slashCommand = normalized.lowercased()
        self.title = title
        self.summary = summary
        self.instruction = instruction
        self.isBuiltIn = isBuiltIn
    }

    public static let builtInSkills: [AgentSkill] = [
        AgentSkill(
            id: "skill.fix",
            slashCommand: "/fix",
            title: "Fix Compile & Runtime Bugs",
            summary: "Tự chẩn đoán lỗi syntax/runtime từ console & @problems rồi vá sạch.",
            instruction: "Focus on finding and fixing all compiler errors, runtime crashes, edge cases, and warnings. Output complete fixed <file_edit> blocks.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.ui",
            slashCommand: "/ui",
            title: "Pro UI / Vision Clone",
            summary: "Thiết kế giao diện HTML/CSS/SwiftUI đẹp chuẩn từ mô tả hoặc ảnh.",
            instruction: "Act as a senior UI/UX engineer. Match layout, spacing, typography, dark/light contrast, responsive design, and visual polish accurately. If images are attached, inspect every visual element closely.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.refactor",
            slashCommand: "/refactor",
            title: "Clean Refactor",
            summary: "Tách hàm gọn gàng, bỏ trùng lặp, giữ nguyên hành vi.",
            instruction: "Refactor for readability, modularity, zero duplicated logic, and strong error handling while preserving existing public APIs and behavior.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.test",
            slashCommand: "/test",
            title: "Write Unit Tests & Edge Cases",
            summary: "Sinh test case kiểm thử đầy đủ cả happy-path & biên.",
            instruction: "Generate thorough, deterministic test cases covering boundary conditions, empty inputs, and error handling.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.explain",
            slashCommand: "/explain",
            title: "Deep Code Walkthrough",
            summary: "Giải thích luồng chạy, độ phức tạp và điểm nghẽn.",
            instruction: "Explain architecture, control flow, state transitions, complexity, and potential pitfalls clearly and concisely.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.security",
            slashCommand: "/security",
            title: "Security & Privacy Audit",
            summary: "Quét lỗ hổng XSS, injection, path traversal, rò rỉ token.",
            instruction: "Audit code thoroughly for injection, XSS, path traversal, insecure secrets, auth bypasses, and race conditions; provide hardened fixes.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.mermaid",
            slashCommand: "/mermaid",
            title: "Architecture Mermaid Diagram",
            summary: "Vẽ sơ đồ flowchart/sequence Mermaid cho code hiện tại.",
            instruction: "Produce clear, syntactically valid Mermaid diagrams (flowchart LR / sequenceDiagram) documenting the system or active file.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.commit",
            slashCommand: "/commit",
            title: "Draft Git Commit Message",
            summary: "Tóm tắt các thay đổi @git thành commit message chuẩn.",
            instruction: "Review @git changes and produce a concise Conventional Commit message with a bulleted summary of key changes.",
            isBuiltIn: true
        )
    ]
}

public struct AgentProposedEdit: Identifiable, Codable, Equatable, Sendable {
    public enum DecisionState: String, Codable, Equatable, Sendable {
        case pending
        case applied
        case rejected
    }

    public let id: UUID
    public let relativePath: String
    public let previousContent: String?
    public let newContent: String
    public let diffPreviewLines: [String]
    public let addedCount: Int
    public let removedCount: Int
    public var state: DecisionState
    public let existedBeforeEdit: Bool
    public var workspacePath: String? = nil
    public var checkpointID: UUID? = nil

    public init(relativePath: String, oldContent: String?, newContent: String, checkpointID: UUID? = nil) {
        self.id = UUID()
        self.relativePath = relativePath
        self.previousContent = oldContent
        self.newContent = newContent
        self.existedBeforeEdit = (oldContent != nil)
        let (lines, added, removed) = Self.computeOrderedDiff(oldText: oldContent ?? "", newText: newContent)
        self.diffPreviewLines = lines
        self.addedCount = added
        self.removedCount = removed
        self.state = .pending
        self.checkpointID = checkpointID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.relativePath = try container.decode(String.self, forKey: .relativePath)
        let prev = try container.decodeIfPresent(String.self, forKey: .previousContent)
        self.previousContent = prev
        self.newContent = try container.decode(String.self, forKey: .newContent)
        self.diffPreviewLines = try container.decode([String].self, forKey: .diffPreviewLines)
        self.addedCount = try container.decode(Int.self, forKey: .addedCount)
        self.removedCount = try container.decode(Int.self, forKey: .removedCount)
        self.state = try container.decode(DecisionState.self, forKey: .state)
        self.existedBeforeEdit = try container.decodeIfPresent(Bool.self, forKey: .existedBeforeEdit) ?? (prev != nil)
        self.workspacePath = try container.decodeIfPresent(String.self, forKey: .workspacePath)
        self.checkpointID = try container.decodeIfPresent(UUID.self, forKey: .checkpointID)
    }

    private static func computeOrderedDiff(oldText: String, newText: String) -> ([String], Int, Int) {
        BoundedLineDiff.preview(oldText: oldText, newText: newText)
    }
}

public struct AIChatMessage: Identifiable, Codable, Equatable, Sendable {
    public enum Role: String, Codable, Equatable, Sendable {
        case user
        case assistant
        case system
    }

    public let id: UUID
    public let role: Role
    public var text: String
    public var attachedImages: [AIAttachmentImage]
    public var proposedEdits: [AgentProposedEdit]
    public var proposedTestCommand: String? = nil
    public var workspacePath: String? = nil
    public var isStreaming: Bool
    public var modelLabel: String?
    public var providerBrandID: String? = nil
    public var providerLabel: String? = nil
    public var pendingCodexOperationID: UUID? = nil
    public var pendingCodexProfileID: UUID? = nil
    public var thinkingText: String? = nil
    public var thinkingDurationSec: Double? = nil
    public var toolSteps: [AgentInlineToolStep] = []
    public var executionPlan: AgentExecutionPlan? = nil
    public var messageCheckpointID: UUID? = nil
    public var messageCheckpointIDs: [UUID] = []
    public var modeRaw: String? = nil
    public var webCitations: [AIWebSearchResult] = []
    public var isErrorReply: Bool = false
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        attachedImages: [AIAttachmentImage] = [],
        proposedEdits: [AgentProposedEdit] = [],
        isStreaming: Bool = false,
        modelLabel: String? = nil,
        timestamp: Date = Date(),
        thinkingText: String? = nil,
        thinkingDurationSec: Double? = nil,
        toolSteps: [AgentInlineToolStep] = [],
        executionPlan: AgentExecutionPlan? = nil,
        messageCheckpointID: UUID? = nil,
        messageCheckpointIDs: [UUID]? = nil,
        modeRaw: String? = nil,
        webCitations: [AIWebSearchResult] = [],
        isErrorReply: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.attachedImages = attachedImages
        self.proposedEdits = proposedEdits
        self.isStreaming = isStreaming
        self.modelLabel = modelLabel
        self.timestamp = timestamp
        self.thinkingText = thinkingText
        self.thinkingDurationSec = thinkingDurationSec
        self.toolSteps = toolSteps
        self.executionPlan = executionPlan
        self.messageCheckpointID = messageCheckpointID
        if let explicit = messageCheckpointIDs {
            self.messageCheckpointIDs = explicit
        } else if let single = messageCheckpointID {
            self.messageCheckpointIDs = [single]
        } else {
            self.messageCheckpointIDs = []
        }
        self.modeRaw = modeRaw
        self.webCitations = webCitations
        self.isErrorReply = isErrorReply
    }

    public mutating func recordCheckpoint(_ id: UUID) {
        self.messageCheckpointID = id
        if !self.messageCheckpointIDs.contains(id) {
            self.messageCheckpointIDs.append(id)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, attachedImages, proposedEdits, proposedTestCommand
        case workspacePath, isStreaming, modelLabel, providerBrandID, providerLabel
        case pendingCodexOperationID, pendingCodexProfileID
        case thinkingText, thinkingDurationSec, toolSteps, executionPlan
        case messageCheckpointID, messageCheckpointIDs, modeRaw, webCitations, isErrorReply, timestamp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.role = try c.decodeIfPresent(Role.self, forKey: .role) ?? .assistant
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.attachedImages = try c.decodeIfPresent([AIAttachmentImage].self, forKey: .attachedImages) ?? []
        self.proposedEdits = try c.decodeIfPresent([AgentProposedEdit].self, forKey: .proposedEdits) ?? []
        self.proposedTestCommand = try c.decodeIfPresent(String.self, forKey: .proposedTestCommand)
        self.workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        self.isStreaming = try c.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false
        self.modelLabel = try c.decodeIfPresent(String.self, forKey: .modelLabel)
        self.providerBrandID = try c.decodeIfPresent(String.self, forKey: .providerBrandID)
        self.providerLabel = try c.decodeIfPresent(String.self, forKey: .providerLabel)
        self.pendingCodexOperationID = try c.decodeIfPresent(UUID.self, forKey: .pendingCodexOperationID)
        self.pendingCodexProfileID = try c.decodeIfPresent(UUID.self, forKey: .pendingCodexProfileID)
        self.thinkingText = try c.decodeIfPresent(String.self, forKey: .thinkingText)
        self.thinkingDurationSec = try c.decodeIfPresent(Double.self, forKey: .thinkingDurationSec)
        self.toolSteps = try c.decodeIfPresent([AgentInlineToolStep].self, forKey: .toolSteps) ?? []
        self.executionPlan = try c.decodeIfPresent(AgentExecutionPlan.self, forKey: .executionPlan)
        let singleCP = try c.decodeIfPresent(UUID.self, forKey: .messageCheckpointID)
        self.messageCheckpointID = singleCP
        self.messageCheckpointIDs = try c.decodeIfPresent([UUID].self, forKey: .messageCheckpointIDs)
            ?? (singleCP.map { [$0] } ?? [])
        self.modeRaw = try c.decodeIfPresent(String.self, forKey: .modeRaw)
        self.webCitations = try c.decodeIfPresent([AIWebSearchResult].self, forKey: .webCitations) ?? []
        self.isErrorReply = try c.decodeIfPresent(Bool.self, forKey: .isErrorReply) ?? false
        self.timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
    }
}

public struct AIChatSession: Identifiable, Codable, Equatable, Sendable {
    public static let legacyBusinessBoundaryID = "__legacy_business_isolated__"

    public var workspacePath: String? = nil
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date
    public var messages: [AIChatMessage]
    public var isPinned: Bool
    public var isolationBoundaryID: String? = nil
    public var isBusinessIsolated: Bool = false
    public var hasExplicitIsolation: Bool = true

    public init(
        id: UUID = UUID(),
        title: String,
        messages: [AIChatMessage],
        isPinned: Bool = false,
        isolationBoundaryID: String? = nil,
        isBusinessIsolated: Bool = false,
        hasExplicitIsolation: Bool = true
    ) {
        let trimmedBoundary = isolationBoundaryID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBoundary = (trimmedBoundary?.isEmpty == false) ? trimmedBoundary : nil
        self.id = id
        self.title = title
        self.createdAt = Date()
        self.updatedAt = Date()
        self.messages = messages
        self.isPinned = isPinned
        self.isolationBoundaryID = normalizedBoundary
        self.isBusinessIsolated = isBusinessIsolated || (normalizedBoundary != nil)
        self.hasExplicitIsolation = hasExplicitIsolation
    }

    private enum CodingKeys: String, CodingKey {
        case workspacePath, id, title, createdAt, updatedAt, messages, isPinned
        case isolationBoundaryID, isBusinessIsolated, hasExplicitIsolation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Phiên mới"
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.messages = try c.decodeIfPresent([AIChatMessage].self, forKey: .messages) ?? []
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        let rawBoundary = try c.decodeIfPresent(String.self, forKey: .isolationBoundaryID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBoundary = (rawBoundary?.isEmpty == false) ? rawBoundary : nil
        let decodedBusinessFlag = try c.decodeIfPresent(Bool.self, forKey: .isBusinessIsolated)
        let decodedExplicitFlag = try c.decodeIfPresent(Bool.self, forKey: .hasExplicitIsolation)

        if let normalizedBoundary {
            self.isolationBoundaryID = normalizedBoundary
            self.isBusinessIsolated = true
            self.hasExplicitIsolation = decodedExplicitFlag ?? true
        } else if let decodedBusinessFlag {
            self.isolationBoundaryID = nil
            self.isBusinessIsolated = decodedBusinessFlag
            self.hasExplicitIsolation = decodedExplicitFlag ?? true
        } else {
            let indicatesBusiness = self.messages.contains { Self.messageIndicatesBusinessWorkspace($0) }
            self.isBusinessIsolated = indicatesBusiness
            self.isolationBoundaryID = indicatesBusiness ? Self.legacyBusinessBoundaryID : nil
            self.hasExplicitIsolation = false
        }
    }

    public static func messageIndicatesBusinessWorkspace(_ message: AIChatMessage) -> Bool {
        let fields = [message.providerLabel, message.modelLabel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        for field in fields {
            if field.contains("business")
                || field.contains("enterprise")
                || field.contains("chatgpt team")
                || field.contains("codex team")
                || field.contains("• team")
                || field.contains("(team)")
                || field.contains("chatgpt edu")
                || field.contains("codex edu")
                || field.contains("• edu")
                || field.contains("(edu)") {
                return true
            }
        }
        return false
    }
}

final class FreeLLMDirectoryRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let stateLock = NSLock()
    private var _unsafeRemoteIP: String? = nil
    private var _didFinishMetrics: Bool = false
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    var unsafeRemoteIP: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _unsafeRemoteIP
    }

    private func hasFinishedMetrics() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didFinishMetrics
    }

    private func markUnsafeRemoteIP(_ ip: String) {
        stateLock.lock()
        if _unsafeRemoteIP == nil {
            _unsafeRemoteIP = ip
        }
        stateLock.unlock()
    }

    private func installMetricsWaiter(_ continuation: CheckedContinuation<Bool, Never>) -> WaiterInstallResult {
        stateLock.lock()
        if _didFinishMetrics {
            stateLock.unlock()
            return .alreadyFinished
        }
        if Task.isCancelled {
            stateLock.unlock()
            return .cancelled
        }
        _metricsWaiters.append(continuation)
        stateLock.unlock()
        return .installed
    }

    private func markMetricsFinished() {
        stateLock.lock()
        _didFinishMetrics = true
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    private func drainMetricsWaiters() {
        stateLock.lock()
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        let finished = _didFinishMetrics
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
        if hasFinishedMetrics() { return true }
        if Task.isCancelled { return hasFinishedMetrics() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters()
                    }
                case .alreadyFinished:
                    continuation.resume(returning: true)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters()
        }
    }

    private static func isPublicRemoteIPAddress(_ rawIP: String) -> Bool {
        var clean = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        if let pctIdx = clean.firstIndex(of: "%") {
            clean = String(clean[..<pctIdx])
        }
        guard !clean.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, clean, &addr4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return false
            }
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(String(cString: buffer))/")
        }

        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, clean, &addr6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return false
            }
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(String(cString: buffer))]/")
        }

        return false
    }

    static func resolveAndValidatePublicHost(_ host: String) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, "443", &hints, &resultPtr)
        guard status == 0, let first = resultPtr else { return false }
        defer { Darwin.freeaddrinfo(first) }

        var resolvedCount = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { return false }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                var addr = sin.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(ip)/") else {
                    return false
                }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                var addr = sin6.sin6_addr
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(ip)]/") else {
                    return false
                }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        defer { markMetricsFinished() }
        var verifiedPeerCount = 0
        for tx in metrics.transactionMetrics {
            if tx.resourceFetchType == .localCache {
                markUnsafeRemoteIP("local-cache")
                task.cancel()
                return
            }
            let remoteIP = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if remoteIP.isEmpty {
                let isSyntheticUnconnected = (tx.resourceFetchType == .unknown)
                    && tx.connectStartDate == nil
                    && tx.domainLookupStartDate == nil
                    && tx.response == nil
                if isSyntheticUnconnected {
                    continue
                }
                markUnsafeRemoteIP("unverified-peer")
                task.cancel()
                return
            }
            if !Self.isPublicRemoteIPAddress(remoteIP) {
                markUnsafeRemoteIP(remoteIP)
                task.cancel()
                return
            }
            verifiedPeerCount += 1
        }
        if verifiedPeerCount == 0 {
            markUnsafeRemoteIP("unverified-peer")
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }
}

/// Decoupled observable streaming state updated with 55ms coalescing so high-frequency SSE chunks
/// never trigger full-app SwiftUI redraws on `MainIDEWorkspaceView` / `AIAgentService`.
@MainActor
public final class AIAgentStreamState: ObservableObject {
    @Published public var activeMessageID: UUID? = nil
    @Published public var streamingText: String = ""
    @Published public var streamingReasoning: String = ""
    @Published public var liveStatus: String? = nil
    @Published public var isStreaming: Bool = false
    @Published public var tick: Int = 0

    private static let coalesceIntervalSec: Double = 0.055
    private var bufferedText: String = ""
    private var bufferedReasoning: String = ""
    private var hasPendingChanges: Bool = false
    private var lastFlushTime: Double = 0
    private var pendingFlushTask: Task<Void, Never>? = nil

    public init() {}

    public func begin(messageID: UUID) {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        bufferedText = ""
        bufferedReasoning = ""
        hasPendingChanges = false
        lastFlushTime = 0
        activeMessageID = messageID
        streamingText = ""
        streamingReasoning = ""
        liveStatus = nil
        isStreaming = true
        tick &+= 1
    }

    public func setStatus(_ status: String?) {
        if liveStatus != status {
            liveStatus = status
            tick &+= 1
        }
    }

    public func appendBuffered(text: String = "", reasoning: String = "") {
        guard isStreaming else { return }
        var changed = false
        if !text.isEmpty {
            bufferedText += text
            changed = true
        }
        if !reasoning.isEmpty {
            bufferedReasoning += reasoning
            changed = true
        }
        guard changed else { return }
        hasPendingChanges = true
        scheduleCoalescedFlushIfNeeded()
    }

    public func setBuffered(text: String, reasoning: String = "") {
        guard isStreaming else { return }
        if bufferedText != text || bufferedReasoning != reasoning {
            bufferedText = text
            bufferedReasoning = reasoning
            hasPendingChanges = true
            scheduleCoalescedFlushIfNeeded()
        }
    }

    public func flushNow() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        guard hasPendingChanges else { return }
        hasPendingChanges = false
        lastFlushTime = CFAbsoluteTimeGetCurrent()
        streamingText = bufferedText
        streamingReasoning = bufferedReasoning
        if !bufferedText.isEmpty && liveStatus != nil {
            liveStatus = nil
        }
        tick &+= 1
    }

    public func finish() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        hasPendingChanges = false
        bufferedText = ""
        bufferedReasoning = ""
        lastFlushTime = 0
        if isStreaming || activeMessageID != nil || !streamingText.isEmpty || !streamingReasoning.isEmpty || liveStatus != nil {
            isStreaming = false
            activeMessageID = nil
            streamingText = ""
            streamingReasoning = ""
            liveStatus = nil
            tick &+= 1
        }
    }

    private func scheduleCoalescedFlushIfNeeded() {
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastFlushTime
        if lastFlushTime == 0 || elapsed >= Self.coalesceIntervalSec {
            flushNow()
            return
        }
        guard pendingFlushTask == nil else { return }
        let remainingSec = max(0.005, Self.coalesceIntervalSec - elapsed)
        let delayNs = UInt64(remainingSec * 1_000_000_000)
        pendingFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNs)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.pendingFlushTask = nil
            self.flushNow()
        }
    }
}

/// Generic, user-configurable AI agent: any number of provider profiles, live model discovery
/// (always tracks the provider's newest model), realtime streaming, online + offline backends.
@MainActor
public final class AIAgentService: ObservableObject {
    public let localAuth = LocalAIAuthService()
    let codexAccount = CodexAccountService()
    /// Decoupled streaming token state (intentionally NOT `@Published` to avoid redrawing the editor per token).
    public let streamState = AIAgentStreamState()
    private static let profilesKey = "3012.ai.profiles.v2"
    private static let activeProfileKey = "3012.ai.activeProfileID"
    private static let customSkillsKey = "3012.ai.customSkills.v1"
    private static let autoFallbackKey = "3012.ai.enableAutoFallback.v1"
    private static let activeChatModeKey = "3012.ai.activeChatMode.v1"
    private static let reasoningEffortKey = "3012.ai.reasoningEffort.v1"
    private static let customUserInstructionsKey = "3012.ai.customUserInstructions.v1"
    private static let enableSmartRoutingKey = "3012.ai.enableSmartRouting.v1"
    private static let fastRouteProfileKey = "3012.ai.fastRouteProfileID.v1"
    private static let strongRouteProfileKey = "3012.ai.strongRouteProfileID.v1"
    private static let freeLLMDirectoryCacheKey = "3012.ai.freeLLMDirectory.cache.v1"
    private static let freeLLMDirectoryFetchedAtKey = "3012.ai.freeLLMDirectory.fetchedAt.v1"
    public static let tokenUsageStorageKey = "3012.ai.tokenUsageRecords.v1"
    public static let tokenUsageRecordedNotification = Notification.Name("3012.ai.tokenUsageRecorded")
    /// How often the model catalogue is re-fetched to pick up newly released models.
    private static let modelRefreshInterval: TimeInterval = 6 * 3600
    /// How often the remote `nejib1/Free-LLM` daily directory is refreshed.
    private static let freeLLMDirectoryRefreshInterval: TimeInterval = 12 * 3600
    /// How often the 3012 Cloud bootstrap (remote AI catalog + app updates) is polled automatically.
    private static let cloudBootstrapRefreshInterval: TimeInterval = 4 * 3600

    @Published public private(set) var profiles: [AIProviderProfile] = []
    @Published public var activeProfileID: UUID? {
        didSet { UserDefaults.standard.set(activeProfileID?.uuidString, forKey: Self.activeProfileKey) }
    }
    @Published public var enableAutoFallback: Bool = true {
        didSet { UserDefaults.standard.set(enableAutoFallback, forKey: Self.autoFallbackKey) }
    }
    @Published public var activeChatMode: AgentChatMode = .agent {
        didSet { UserDefaults.standard.set(activeChatMode.rawValue, forKey: Self.activeChatModeKey) }
    }
    @Published public var reasoningEffort: AIReasoningEffort = .balanced {
        didSet { UserDefaults.standard.set(reasoningEffort.rawValue, forKey: Self.reasoningEffortKey) }
    }
    @Published public var customUserInstructions: String = "" {
        didSet { UserDefaults.standard.set(customUserInstructions, forKey: Self.customUserInstructionsKey) }
    }
    @Published public var enableSmartRouting: Bool = false {
        didSet { UserDefaults.standard.set(enableSmartRouting, forKey: Self.enableSmartRoutingKey) }
    }
    @Published public var fastRouteProfileID: UUID? = nil {
        didSet { UserDefaults.standard.set(fastRouteProfileID?.uuidString, forKey: Self.fastRouteProfileKey) }
    }
    @Published public var strongRouteProfileID: UUID? = nil {
        didSet { UserDefaults.standard.set(strongRouteProfileID?.uuidString, forKey: Self.strongRouteProfileKey) }
    }
    @Published public var queuedPrompts: [QueuedAgentPrompt] = []
    @Published public var lastCompactionSummary: String? = nil
    @Published public private(set) var customSkills: [AgentSkill] = []
    @Published public private(set) var sessions: [AIChatSession] = []
    @Published public var activeSessionID: UUID?
    @Published public var messages: [AIChatMessage] = [] {
        didSet { scheduleSessionSync() }
    }
    @Published public private(set) var isThinking: Bool = false
    @Published public private(set) var refreshingProfileIDs: Set<UUID> = []
    @Published public var lastRefreshMessage: [UUID: String] = [:]
    @Published public private(set) var freeLLMDirectory: [FreeLLMProviderEntry] = FreeLLMDirectoryCore.builtInKeylessProviders
    @Published public private(set) var freeLLMUpdatedAt: String = ""
    @Published public private(set) var isRefreshingFreeLLMDirectory: Bool = false
    @Published public private(set) var freeLLMDirectoryError: String? = nil
    @Published public private(set) var cloudAppUpdate: CloudAppUpdateInfo? = nil
    @Published public private(set) var cloudUpdateRequired: Bool = false
    @Published public private(set) var cloudAnnouncement: CloudAnnouncement? = nil
    @Published public private(set) var cloudFeatureFlags: [String: String] = [:]
    @Published public private(set) var isCheckingCloudBootstrap: Bool = false
    @Published public private(set) var cloudBootstrapSourceLabel: String = ""
    @Published public private(set) var cloudBootstrapStatusMessage: String? = nil
    @Published public private(set) var cloudBootstrapBaseURL: String = CloudBootstrapCore.defaultBaseURL
    private var cachedCloudBootstrapSnapshot: CloudBootstrapSnapshot? = nil
    @Published public var quotaFallbackRecommendation: AIQuotaFallbackRecommendation? = nil
    /// Bumped while streaming so the chat view can keep scrolled to the bottom.
    @Published public private(set) var streamRevision: Int = 0

    private var sessionDraftTexts: [UUID: String] = [:]
    private var sessionDraftImages: [UUID: [AIAttachmentImage]] = [:]
    private var generationTask: Task<Void, Never>?
    private var activeGenerationID = UUID()
    private var isLoadingSession = false
    public private(set) var currentProjectPath: String?

    private nonisolated static func canonicalizeProjectPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var normalized = WorkspaceManager.canonicalPath(URL(fileURLWithPath: trimmed))
        if normalized.hasPrefix("/private/var/") || normalized.hasPrefix("/private/tmp/") {
            normalized = String(normalized.dropFirst("/private".count))
        }
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    private func sessionMatchesCurrentProject(_ session: AIChatSession) -> Bool {
        guard let wsPath = session.workspacePath else { return true }
        guard let currentProjectPath else { return false }
        return Self.canonicalizeProjectPath(wsPath) == Self.canonicalizeProjectPath(currentProjectPath)
    }

    public func liveMessages(for session: AIChatSession) -> [AIChatMessage] {
        (session.id == activeSessionID) ? messages : session.messages
    }

    public func isSessionHistoryEligible(_ session: AIChatSession) -> Bool {
        let live = liveMessages(for: session)
        return ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: live.map(\.role.rawValue))
    }

    public var hasActiveUserMessages: Bool {
        ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: messages.map(\.role.rawValue))
    }

    public var canExportActiveSession: Bool {
        guard let activeID = activeSessionID,
              hasActiveUserMessages,
              sessions.contains(where: { $0.id == activeID }) else {
            return false
        }
        return true
    }

    public var projectSessions: [AIChatSession] {
        sessions
            .filter {
                sessionMatchesCurrentProject($0)
                    && isSessionCompatibleWithActiveBoundary($0)
                    && isSessionHistoryEligible($0)
            }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.updatedAt > rhs.updatedAt
            }
    }
    private var sessionCheckpointTask: Task<Void, Never>?
    private let sessionIOQueue = DispatchQueue(label: "com.dev.app3012.ai-history", qos: .utility)
    @Published public private(set) var historySaveError: String?
    public var onTokenUsageRecorded: ((AIUsageRecord) -> Void)?

    public var allSkills: [AgentSkill] {
        AgentSkill.builtInSkills + customSkills
    }

    public init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.autoFallbackKey) != nil {
            self.enableAutoFallback = defaults.bool(forKey: Self.autoFallbackKey)
        } else {
            self.enableAutoFallback = true
        }
        if let rawMode = defaults.string(forKey: Self.activeChatModeKey),
           let parsedMode = AgentChatMode(rawValue: rawMode) {
            self.activeChatMode = parsedMode
        } else {
            self.activeChatMode = .agent
        }
        if let rawEffort = defaults.string(forKey: Self.reasoningEffortKey),
           let parsedEffort = AIReasoningEffort(rawValue: rawEffort) {
            self.reasoningEffort = parsedEffort
        } else {
            self.reasoningEffort = .balanced
        }
        self.customUserInstructions = defaults.string(forKey: Self.customUserInstructionsKey) ?? ""
        self.enableSmartRouting = defaults.bool(forKey: Self.enableSmartRoutingKey)
        if let rawFast = defaults.string(forKey: Self.fastRouteProfileKey) {
            self.fastRouteProfileID = UUID(uuidString: rawFast)
        }
        if let rawStrong = defaults.string(forKey: Self.strongRouteProfileKey) {
            self.strongRouteProfileID = UUID(uuidString: rawStrong)
        }
        loadProfiles()
        if profiles.isEmpty {
            let primaryID = ensureBuiltInFreeAIProfile(activate: false)
            _ = ensureBuiltInBackupAIHordeProfile(activate: false)
            activeProfileID = primaryID
        }
        self.cloudBootstrapBaseURL = CloudBootstrapCore.normalizedBaseURL(
            defaults.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        )
        loadCachedFreeLLMDirectory()
        loadCachedCloudBootstrap()
        loadCustomSkills()
        loadSessions()
        localAuth.onAccountAuthenticated = { [weak self] record in
            guard let self else { return }
            Task { @MainActor [weak self] () -> Void in
                await self?.useLocalAccount(accountID: record.id, workspaceID: record.selectedWorkspaceID)
            }
        }
        CloudAccountService.shared.onAccountSynced = { [weak self] models, user, gatewayBase in
            self?.syncCloudAccountAIProfile(models: models, user: user, gatewayBaseURL: gatewayBase)
        }
        if CloudAccountService.shared.isSignedIn {
            syncCloudAccountAIProfile(
                models: CloudAccountService.shared.gatewayModels,
                user: CloudAccountService.shared.user,
                gatewayBaseURL: CloudAccountService.shared.aiGatewayBaseURL
            )
        }
    }

    // MARK: - Slash Skills
    public func addCustomSkill(slashCommand: String, title: String, instruction: String) {
        let cleanCmd = slashCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInst = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCmd.isEmpty, !cleanInst.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let skill = AgentSkill(
            slashCommand: cleanCmd,
            title: cleanTitle.isEmpty ? cleanCmd : cleanTitle,
            summary: String(cleanInst.prefix(64)),
            instruction: cleanInst,
            isBuiltIn: false
        )
        customSkills.removeAll { $0.slashCommand == skill.slashCommand }
        customSkills.append(skill)
        persistCustomSkills()
    }

    public func deleteCustomSkill(id: String) {
        customSkills.removeAll { $0.id == id }
        persistCustomSkills()
    }

    private func loadCustomSkills() {
        if let data = UserDefaults.standard.data(forKey: Self.customSkillsKey),
           let decoded = try? JSONDecoder().decode([AgentSkill].self, from: data) {
            customSkills = decoded
        }
    }

    private func persistCustomSkills() {
        if let data = try? JSONEncoder().encode(customSkills) {
            UserDefaults.standard.set(data, forKey: Self.customSkillsKey)
        }
    }

    // MARK: - Multi-Session Chat History
    private var sessionsFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sessions.json")
    }

    private var freeLLMDirectoryCacheFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("freellm_directory_cache.json")
    }

    private var activeIsolationState: (isBusiness: Bool, boundaryID: String?) {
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

    private func isSessionCompatibleWithActiveBoundary(_ session: AIChatSession) -> Bool {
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

    private func enterDraftState() {
        activeSessionID = nil
        setMessagesWithoutSync([])
    }

    private func pruneEmptySessionsInMemory() -> Bool {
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

    private func setMessagesWithoutSync(_ newMessages: [AIChatMessage]) {
        let wasLoading = isLoadingSession
        isLoadingSession = true
        messages = newMessages
        isLoadingSession = wasLoading
    }

    private func loadSessions() {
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

    private func scheduleSessionSync() {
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

    private func syncMessagesToActiveSession() {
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

    private static func pruneSessions(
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

    private func persistSessions() {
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

    // MARK: - Per-Session Composer Draft Preservation

    public func draftText(for sessionID: UUID) -> String {
        sessionDraftTexts[sessionID] ?? ""
    }

    public func draftImages(for sessionID: UUID) -> [AIAttachmentImage] {
        sessionDraftImages[sessionID] ?? []
    }

    public func saveDraft(text: String, images: [AIAttachmentImage], for sessionID: UUID) {
        guard sessions.contains(where: { $0.id == sessionID }) || activeSessionID == sessionID else {
            return
        }
        if text.isEmpty {
            sessionDraftTexts.removeValue(forKey: sessionID)
        } else {
            sessionDraftTexts[sessionID] = text
        }
        if images.isEmpty {
            sessionDraftImages.removeValue(forKey: sessionID)
        } else {
            sessionDraftImages[sessionID] = images
        }
    }

    public func clearDraft(for sessionID: UUID) {
        sessionDraftTexts.removeValue(forKey: sessionID)
        sessionDraftImages.removeValue(forKey: sessionID)
    }

    public func togglePinSession(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isPinned.toggle()
        persistSessions()
    }

    public func renameSession(id: UUID, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = String(clean.prefix(80))
        sessions[idx].updatedAt = Date()
        persistSessions()
    }

    public func filteredSessions(projectPath: String?, query: String) -> [AIChatSession] {
        let scoped: [AIChatSession]
        if let projectPath, !projectPath.isEmpty {
            let canonicalTarget = Self.canonicalizeProjectPath(projectPath)
            scoped = sessions.filter { session in
                let matchesProject = session.workspacePath.map {
                    Self.canonicalizeProjectPath($0) == canonicalTarget
                } ?? true
                return matchesProject
                    && isSessionCompatibleWithActiveBoundary(session)
                    && isSessionHistoryEligible(session)
            }
        } else {
            scoped = sessions.filter {
                isSessionCompatibleWithActiveBoundary($0) && isSessionHistoryEligible($0)
            }
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [AIChatSession]
        if trimmedQuery.isEmpty {
            matched = scoped
        } else {
            matched = scoped.filter { session in
                if session.title.localizedCaseInsensitiveContains(trimmedQuery)
                    || AIChatHistorySearchCore.makeExcerpt(text: session.title, query: trimmedQuery) != nil {
                    return true
                }
                let sessionMessages = liveMessages(for: session)
                return sessionMessages.contains { msg in
                    msg.role != .system && (
                        msg.text.localizedCaseInsensitiveContains(trimmedQuery)
                            || AIChatHistorySearchCore.makeExcerpt(text: msg.text, query: trimmedQuery) != nil
                    )
                }
            }
        }
        return matched.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    public func searchExcerpt(for session: AIChatSession, query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sourceMessages = liveMessages(for: session)
        for msg in sourceMessages.reversed() where msg.role != .system {
            if let excerpt = AIChatHistorySearchCore.makeExcerpt(text: msg.text, query: trimmed) {
                return excerpt
            }
        }
        return nil
    }

    public func exportSessionMarkdown(sessionID: UUID) -> (filename: String, markdown: String)? {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              isSessionHistoryEligible(session) else { return nil }
        let sourceMessages = liveMessages(for: session)
        let exportMessages: [AIChatExportMessage] = sourceMessages
            .filter { $0.role != .system }
            .map { msg in
                AIChatExportMessage(
                    role: msg.role.rawValue,
                    text: msg.text,
                    timestamp: msg.timestamp,
                    modelLabel: msg.modelLabel,
                    citations: msg.webCitations
                )
            }
        let resolvedModel = sourceMessages.reversed().compactMap(\.modelLabel).first ?? activeProfile?.resolvedModelID
        let markdown = AIChatHistorySearchCore.exportSessionMarkdown(
            title: session.title,
            modelName: resolvedModel,
            messages: exportMessages
        )
        let filename = AIChatHistorySearchCore.safeExportFilename(title: session.title)
        return (filename, markdown)
    }

    public func prepareEditAndResend(messageID: UUID) -> String? {
        stopGenerating()
        guard let idx = messages.firstIndex(where: { $0.id == messageID }),
              messages[idx].role == .user else {
            return nil
        }
        let originalText = messages[idx].text
        let kept = Array(messages.prefix(idx))
        if ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: kept.map(\.role.rawValue)) {
            setMessagesWithoutSync(kept)
            syncMessagesToActiveSession()
        } else {
            if let activeID = activeSessionID {
                clearDraft(for: activeID)
                sessions.removeAll { $0.id == activeID }
            }
            enterDraftState()
            persistSessions()
        }
        streamRevision &+= 1
        return originalText
    }

    /// Lightweight, non-persisted inline ghost-text completion for the code editor.
    /// Respects Business workspace isolation, task cancellation, and a strict 4-second timeout;
    /// never mutates `messages`, `sessions`, `isThinking`, or `streamState`.
    public func requestInlineGhostCompletion(
        fullText: String,
        cursorUTF16Offset: Int,
        fileName: String,
        language: String
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard let context = AIGhostTextCore.extractContext(
            fullText: fullText,
            cursorUTF16Offset: cursorUTF16Offset,
            fileName: fileName,
            language: language,
            maxPrefixChars: 2400,
            maxSuffixChars: 800
        ) else {
            return nil
        }

        guard let active = activeProfile else { return nil }
        let targetProfile: AIProviderProfile
        if isProfileBusinessIsolated(active) {
            targetProfile = active
        } else if enableSmartRouting,
                  let routed = resolvedProfileForIntent(.fastLookupOrCompact),
                  !isProfileBusinessIsolated(routed) {
            targetProfile = routed
        } else {
            targetProfile = active
        }

        // Skip SSH Codex bridge and unready profiles for lightweight inline ghost completions.
        guard targetProfile.format != .codexAccount,
              isProfileReadyForRequest(targetProfile) else {
            return nil
        }

        let credsResult = await resolveOutboundCredentials(for: targetProfile.id)
        guard !Task.isCancelled, case .success(let creds) = credsResult else {
            return nil
        }

        let prompt = AIGhostTextCore.buildCompletionPrompt(context: context)
        let stream = AIProviderClient.streamChat(
            format: creds.profile.format,
            baseURL: creds.profile.baseURL,
            apiKey: creds.apiKey,
            model: creds.model,
            systemPrompt: "",
            history: [AIChatTurn(role: .user, text: prompt)],
            temperature: 0.1,
            maxOutputTokens: 160,
            customConfig: creds.profile.customPostConfig,
            extraHeaders: creds.extraHeaders,
            enablePromptCaching: false,
            reasoningEffort: .fast,
            quotaAccountKey: AIQuotaTrackerService.shared.accountKey(for: creds.profile)
        )

        let rawOutput: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var acc = ""
                do {
                    for try await chunk in stream {
                        if Task.isCancelled { return nil }
                        acc += chunk
                        if acc.count >= 600 { break }
                    }
                } catch {
                    return acc.isEmpty ? nil : acc
                }
                return acc
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        guard !Task.isCancelled, let raw = rawOutput, !raw.isEmpty else {
            return nil
        }
        return AIGhostTextCore.sanitizeSuggestion(
            raw,
            prefix: context.prefix,
            suffix: context.suffix,
            maxLines: 8
        )
    }

    public func switchSession(to id: UUID) {
        guard activeSessionID != id else { return }
        guard let preIndex = sessions.firstIndex(where: { $0.id == id }),
              sessionMatchesCurrentProject(sessions[preIndex]),
              isSessionCompatibleWithActiveBoundary(sessions[preIndex]),
              isSessionHistoryEligible(sessions[preIndex]) else { return }
        stopGenerating()
        flushHistoryToDisk()
        let didPrune = pruneEmptySessionsInMemory()
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessionMatchesCurrentProject(sessions[index]),
              isSessionCompatibleWithActiveBoundary(sessions[index]),
              isSessionHistoryEligible(sessions[index]) else {
            if didPrune { persistSessions() }
            return
        }
        var boundPathChanged = false
        if let currentProjectPath, !currentProjectPath.isEmpty {
            let canonical = Self.canonicalizeProjectPath(currentProjectPath)
            if sessions[index].workspacePath != canonical {
                sessions[index].workspacePath = canonical
                boundPathChanged = true
            }
        }
        let target = sessions[index]
        activeSessionID = id
        setMessagesWithoutSync(target.messages)
        if boundPathChanged || didPrune {
            persistSessions()
        }
    }

    public func deleteSession(id: UUID) {
        let deletingActive = (activeSessionID == id)
        if deletingActive {
            stopGenerating()
        }
        clearDraft(for: id)
        sessions.removeAll { $0.id == id }
        if deletingActive {
            if let target = sessions
                .filter({
                    sessionMatchesCurrentProject($0)
                        && isSessionCompatibleWithActiveBoundary($0)
                        && ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: $0.messages.map(\.role.rawValue))
                })
                .sorted(by: { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                    return lhs.updatedAt > rhs.updatedAt
                })
                .first {
                activeSessionID = target.id
                setMessagesWithoutSync(target.messages)
            } else {
                enterDraftState()
            }
        }
        persistSessions()
    }

    // MARK: - Prompt Queue, Time-Travel, Compaction & Smart Routing (Wave 2A)

    public func enqueuePrompt(_ text: String, mode: AgentChatMode? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queuedPrompts.append(QueuedAgentPrompt(text: trimmed, mode: mode ?? activeChatMode))
    }

    @discardableResult
    public func dequeueNextPrompt() -> QueuedAgentPrompt? {
        guard !queuedPrompts.isEmpty else { return nil }
        return queuedPrompts.removeFirst()
    }

    public func removeQueuedPrompt(id: UUID) {
        queuedPrompts.removeAll { $0.id == id }
    }

    public func clearPromptQueue() {
        queuedPrompts.removeAll()
    }

    /// Truncates a specific chat session up to and including `messageID` (Time-Travel restore),
    /// without mutating a different active (e.g. forked) session.
    public func truncateMessages(toIncluding messageID: UUID, inSession sessionID: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        if activeSessionID == sessionID {
            stopGenerating()
            sessionCheckpointTask?.cancel()
            sessionCheckpointTask = nil
            guard let msgIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
            let kept = Array(messages.prefix(msgIdx + 1))
            if ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: kept.map(\.role.rawValue)) {
                setMessagesWithoutSync(kept)
                if let currentIdx = sessions.firstIndex(where: { $0.id == sessionID }) {
                    sessions[currentIdx].messages = kept
                    sessions[currentIdx].updatedAt = Date()
                }
            } else {
                clearDraft(for: sessionID)
                sessions.removeAll { $0.id == sessionID }
                enterDraftState()
            }
            persistSessions()
            streamRevision &+= 1
        } else {
            guard let msgIdx = sessions[idx].messages.firstIndex(where: { $0.id == messageID }) else { return }
            let kept = Array(sessions[idx].messages.prefix(msgIdx + 1))
            if ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: kept.map(\.role.rawValue)) {
                sessions[idx].messages = kept
                sessions[idx].updatedAt = Date()
            } else {
                clearDraft(for: sessionID)
                sessions.remove(at: idx)
            }
            persistSessions()
        }
    }

    /// Truncates the active chat thread up to and including `messageID` (Time-Travel restore).
    public func truncateMessages(toIncluding messageID: UUID) {
        if let activeSessionID {
            truncateMessages(toIncluding: messageID, inSession: activeSessionID)
            return
        }
        stopGenerating()
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let kept = Array(messages.prefix(idx + 1))
        setMessagesWithoutSync(kept)
        syncMessagesToActiveSession()
        streamRevision &+= 1
    }

    /// Creates a new branched session copying messages up to and including `messageID`.
    @discardableResult
    public func forkSession(fromMessageID messageID: UUID) -> UUID? {
        stopGenerating()
        flushHistoryToDisk()
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return nil }
        let branchedMessages = Array(messages.prefix(idx + 1))
        guard ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: branchedMessages.map(\.role.rawValue)) else {
            return nil
        }
        let sourceSession = sessions.first(where: { $0.id == activeSessionID })
        let baseTitle = sourceSession?.title ?? "Phiên mới"
        let forkTitle = baseTitle.hasPrefix("Branch:") ? baseTitle : "Branch: \(String(baseTitle.prefix(26)))"
        let inheritedIsolation: (isBusiness: Bool, boundaryID: String?) = {
            if let sourceSession {
                let isBiz = sourceSession.isBusinessIsolated || sourceSession.isolationBoundaryID != nil
                return (isBiz, isBiz ? sourceSession.isolationBoundaryID : nil)
            }
            return activeIsolationState
        }()
        var forked = AIChatSession(
            title: forkTitle,
            messages: branchedMessages,
            isolationBoundaryID: inheritedIsolation.boundaryID,
            isBusinessIsolated: inheritedIsolation.isBusiness,
            hasExplicitIsolation: sourceSession?.hasExplicitIsolation ?? true
        )
        forked.workspacePath = currentProjectPath.flatMap {
            let c = Self.canonicalizeProjectPath($0)
            return c.isEmpty ? nil : c
        }
        sessions.insert(forked, at: 0)
        sessions = Self.pruneSessions(sessions, keepingActiveID: forked.id, activeMessages: forked.messages)
        activeSessionID = forked.id
        setMessagesWithoutSync(forked.messages)
        persistSessions()
        streamRevision &+= 1
        return forked.id
    }

    public func resolvedContextWindow(for profile: AIProviderProfile? = nil) -> Int {
        let target = profile ?? activeProfile
        let resolvedModel = target?.resolvedModelID ?? modelName
        if let target,
           let matched = target.cachedModels.first(where: { $0.id.caseInsensitiveCompare(resolvedModel) == .orderedSame }),
           let ctx = matched.contextWindow,
           ctx > 0 {
            return ctx
        }
        return AgentContextCompactor.contextWindowTokens(for: resolvedModel)
    }

    public func currentContextUsage(systemPromptChars: Int = 4000) -> AgentContextUsage {
        let turns: [(role: String, text: String)] = messages
            .filter { $0.role != .system && !$0.isStreaming }
            .map { ($0.role.rawValue, $0.text) }
        let sysSample = systemPromptChars > 0 ? String(repeating: "a", count: min(systemPromptChars, 40_000)) : ""
        return AgentContextCompactor.measure(
            systemPrompt: sysSample,
            turns: turns,
            modelID: activeProfile?.resolvedModelID ?? modelName,
            explicitWindowTokens: resolvedContextWindow()
        )
    }

    @discardableResult
    public func compactActiveConversation(keepRecent: Int = 6) -> String? {
        let nonStreaming = messages.filter { !$0.isStreaming }
        let conversationalIndices = nonStreaming.indices.filter { nonStreaming[$0].role != .system }
        let safeKeep = max(1, keepRecent)
        guard conversationalIndices.count > safeKeep else { return nil }

        let keepStartConvIdx = conversationalIndices[conversationalIndices.count - safeKeep]
        let priorCompactedMemory = nonStreaming[..<keepStartConvIdx]
            .filter { $0.role == .system && $0.text.hasPrefix("[Compacted Conversation Memory") }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        let turns: [(role: String, text: String)] = conversationalIndices.map { idx in
            (nonStreaming[idx].role.rawValue, nonStreaming[idx].text)
        }
        let maxSummaryChars = 6000
        let result = AgentContextCompactor.compact(turns: turns, keepRecent: safeKeep, maxSummaryChars: maxSummaryChars)
        guard !result.summary.isEmpty else { return nil }

        let finalSummary: String
        if priorCompactedMemory.isEmpty {
            finalSummary = result.summary
        } else {
            let priorBody: String
            if let newlineIdx = priorCompactedMemory.firstIndex(of: "\n") {
                priorBody = String(priorCompactedMemory[priorCompactedMemory.index(after: newlineIdx)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                priorBody = priorCompactedMemory
            }
            let priorBudget = max(400, maxSummaryChars / 3)
            let clippedPrior: String
            if priorBody.count > priorBudget {
                clippedPrior = String(priorBody.prefix(priorBudget - 18)) + "\n... [earlier]"
            } else {
                clippedPrior = priorBody
            }

            let newHeader: String
            let newBody: String
            if let newlineIdx = result.summary.firstIndex(of: "\n") {
                newHeader = String(result.summary[..<newlineIdx])
                newBody = String(result.summary[result.summary.index(after: newlineIdx)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                newHeader = "[Compacted Conversation Memory]"
                newBody = result.summary
            }

            let combined = """
            \(newHeader)

            Earlier compacted memory:
            \(clippedPrior)

            \(newBody)
            """.trimmingCharacters(in: .whitespacesAndNewlines)

            if combined.count > maxSummaryChars {
                finalSummary = String(combined.prefix(maxSummaryChars - 24)) + "\n... [compacted]"
            } else {
                finalSummary = combined
            }
        }

        let activeStreaming = messages.filter { $0.isStreaming }
        var compactedMessages: [AIChatMessage] = []
        compactedMessages.append(AIChatMessage(
            role: .system,
            text: finalSummary
        ))
        compactedMessages.append(contentsOf: nonStreaming[keepStartConvIdx...])
        compactedMessages.append(contentsOf: activeStreaming)

        lastCompactionSummary = finalSummary
        setMessagesWithoutSync(compactedMessages)
        syncMessagesToActiveSession()
        streamRevision &+= 1
        return finalSummary
    }

    private func classifyCodexWorkspace(workspace: CodexWorkspace?, planType: String?) -> WorkspaceClassification {
        if let kind = workspace?.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !kind.isEmpty {
            if kind == "personal" { return .personal }
            if kind.contains("edu") { return .edu }
            return .business
        }
        return WorkspaceClassification.classify(planType: planType)
    }

    public func isProfileBusinessIsolated(_ profile: AIProviderProfile) -> Bool {
        if let stampedKind = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !stampedKind.isEmpty {
            if stampedKind == WorkspaceClassification.business.rawValue
                || stampedKind == WorkspaceClassification.edu.rawValue {
                return true
            }
        }

        if profile.format == .chatgptLocalOAuth {
            let trimmedBound = profile.localWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBoundID = (trimmedBound?.isEmpty == false) ? trimmedBound : nil

            if let accountID = profile.localAccountID,
               let record = localAuth.account(id: accountID) {
                if effectiveBoundID == nil && record.workspaces.count > 1 {
                    return true
                }
                let targetWSID = effectiveBoundID ?? record.selectedWorkspaceID
                if let targetWSID,
                   let ws = record.workspaces.first(where: { $0.id == targetWSID }) {
                    return ws.classification == .business || ws.classification == .edu
                }
                // Fail-closed: multi-workspace account, any business/edu workspace, or unknown bound workspace
                if record.workspaces.count > 1
                    || record.workspaces.contains(where: { $0.classification == .business || $0.classification == .edu })
                    || effectiveBoundID != nil {
                    return true
                }
                let planClass = WorkspaceClassification.classify(planType: record.planLabel)
                return planClass == .business || planClass == .edu
            }

            if let stampedKind = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !stampedKind.isEmpty {
                return stampedKind != WorkspaceClassification.personal.rawValue
            }
            return effectiveBoundID != nil
        }

        if profile.format == .codexAccount {
            let trimmedBound = profile.codexWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBoundID = (trimmedBound?.isEmpty == false) ? trimmedBound : nil

            let sameOrUnboundHost = (codexAccount.currentHostKey == nil
                || profile.codexHostKey == nil
                || profile.codexHostKey == codexAccount.currentHostKey)
            if sameOrUnboundHost {
                let targetWSID = effectiveBoundID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
                if let catalog = codexAccount.workspaceCatalog {
                    if let targetWSID,
                       let ws = catalog.workspaces.first(where: { $0.id == targetWSID }) {
                        let cls = classifyCodexWorkspace(
                            workspace: ws,
                            planType: codexAccount.status?.account?.planType
                        )
                        if cls == .business || cls == .edu {
                            return true
                        }
                        if let kind = ws.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                           !kind.isEmpty,
                           kind != "personal" {
                            return true
                        }
                        return false
                    }
                    if catalog.workspaces.count > 1 || effectiveBoundID != nil {
                        return true
                    }
                }
                if let planType = codexAccount.status?.account?.planType {
                    let planClass = WorkspaceClassification.classify(planType: planType)
                    if planClass == .business || planClass == .edu {
                        return true
                    }
                }
            }
            if let stampedKind = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !stampedKind.isEmpty {
                return stampedKind != WorkspaceClassification.personal.rawValue
            }
            return effectiveBoundID != nil
        }

        return false
    }

    public func resolvedProfileForIntent(_ intent: SmartModelRouter.RouteIntent) -> AIProviderProfile? {
        guard let active = activeProfile else { return nil }
        if !enableSmartRouting && intent != .crossModelReview {
            return active
        }
        func toCandidate(_ p: AIProviderProfile) -> SmartModelRouter.ProfileCandidate {
            let modelID = p.resolvedModelID
            let fast = AIModelRanker.isFast(modelID)
                || p.selectionMode == .latestFast
                || p.presetID == "groq"
                || p.presetID == "cerebras"
            return SmartModelRouter.ProfileCandidate(
                id: p.id,
                presetID: p.presetID,
                modelID: modelID,
                isBusinessIsolated: isProfileBusinessIsolated(p),
                isReady: isProfileReadyForRequest(p),
                isFast: fast
            )
        }
        let selectedID = SmartModelRouter.selectProfile(
            intent: intent,
            active: toCandidate(active),
            all: profiles.map(toCandidate),
            preferredFastID: fastRouteProfileID,
            preferredStrongID: strongRouteProfileID
        )
        return self.profile(id: selectedID) ?? active
    }

    public func reviewChangesWithAlternateModel(
        diffSummary: String,
        workspaceTree: String
    ) async -> Result<(reviewText: String, modelLabel: String, usedAlternateModel: Bool), AIProviderError> {
        guard let active = activeProfile else {
            return .failure(.unavailable(L10n.tr("Chưa cấu hình AI nào.", "No AI provider configured.")))
        }
        if isProfileBusinessIsolated(active) {
            let wsLabel = active.localWorkspaceName ?? active.name
            return .failure(.unavailable(L10n.tr(
                "Đã chặn kiểm duyệt chéo model để bảo vệ cách ly Workspace Business/Edu (\(wsLabel)).",
                "Cross-model review is blocked by Business/Edu Workspace Isolation (\(wsLabel))."
            )))
        }
        let target = resolvedProfileForIntent(.crossModelReview) ?? active
        let usedAlternate = (target.id != active.id)
        let system = """
        You are an independent Code & Security Reviewer.
        Audit the provided diff strictly for logic bugs, race conditions, nil/bounds crashes, security flaws, and missing edge cases.
        Reply concisely in the user's language with severity tags ([CRITICAL], [WARN], [OK]).
        """
        let user = """
        Workspace Tree:
        \(String(workspaceTree.prefix(3000)))

        Changes to review:
        \(String(diffSummary.prefix(16_000)))
        """
        let prepared = await streamDirectTurn(
            profileID: target.id,
            systemPrompt: system,
            history: [AIChatTurn(role: .user, text: user)]
        )
        switch prepared {
        case .failure(let err):
            return .failure(err)
        case .success(let req):
            do {
                var acc = ""
                for try await chunk in req.stream {
                    if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
                    acc += chunk
                }
                let trimmed = acc.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return .failure(.emptyResponse)
                }
                recordTokenTelemetry(
                    projectPath: currentProjectPath,
                    providerName: req.profileName,
                    modelID: req.modelLabel,
                    promptText: system + "\n" + user,
                    outputText: trimmed,
                    profileID: target.id
                )
                return .success((trimmed, "\(req.profileName) • \(req.modelLabel)", usedAlternate))
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        }
    }

    public func appendMessage(_ message: AIChatMessage) {
        if message.role == .user {
            _ = ensureActiveSessionForUserMessage(firstUserText: message.text)
        }
        messages.append(message)
        streamRevision &+= 1
    }

    public func mutateMessage(_ id: UUID, _ mutate: (inout AIChatMessage) -> Void) {
        updateMessage(id, mutate)
    }

    public func bumpStreamRevision() {
        streamRevision &+= 1
    }

    public func conversationHistoryTurns(maxTurns: Int = 14) -> [AIChatTurn] {
        buildHistory(maxTurns: maxTurns)
    }

    public func resolveOutboundCredentials(
        for profileID: UUID
    ) async -> Result<(profile: AIProviderProfile, apiKey: String, extraHeaders: [String: String], model: String), AIProviderError> {
        guard let raw = self.profile(id: profileID) else {
            return .failure(.unavailable(L10n.tr("Không tìm thấy cấu hình AI.", "AI profile not found.")))
        }
        var hydrated = hydratedProfile(raw)
        let resolvedAuth: (apiKey: String, extraHeaders: [String: String])
        if hydrated.format == .chatgptLocalOAuth || hydrated.format == .githubCopilot || hydrated.presetID == CloudAccountCore.cloudPresetID || (hydrated.localAccountID != nil && apiKey(for: hydrated).isEmpty) {
            do {
                resolvedAuth = try await resolveOutboundAuth(for: hydrated)
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        } else {
            let key = apiKey(for: hydrated)
            if hydrated.requiresAPIKey && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Cấu hình \(hydrated.name) chưa có API Key.", "Profile \(hydrated.name) is missing an API key.")))
            }
            if hydrated.presetID == "github_models" && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Hãy đăng nhập GitHub trong 3012 hoặc nhập GitHub Token cho GitHub Models.", "Sign in to GitHub in 3012 or enter a GitHub Token for GitHub Models.")))
            }
            resolvedAuth = (key, [:])
        }
        var model = hydrated.resolvedModelID
        if model.isEmpty && hydrated.format != .customPost {
            _ = await refreshModels(for: profileID, announceChanges: false)
            if let refreshed = self.profile(id: profileID) {
                hydrated = hydratedProfile(refreshed)
                model = hydrated.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydrated.format == .customPost) && (hydrated.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            return .failure(.unavailable(L10n.tr("Chưa xác định được model cho \(hydrated.name).", "Could not resolve model ID for \(hydrated.name).")))
        }
        return .success((hydrated, resolvedAuth.apiKey, resolvedAuth.extraHeaders, model.isEmpty ? "custom-post" : model))
    }

    // MARK: - Profile Accessors

    public var activeProfile: AIProviderProfile? {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    public var modelName: String {
        guard let profile = activeProfile else { return "Chưa cấu hình" }
        let model = profile.resolvedModelID
        return model.isEmpty ? "Chọn model" : model
    }

    public func profile(id: UUID) -> AIProviderProfile? {
        profiles.first(where: { $0.id == id })
    }

    public func isRefreshing(_ profileID: UUID) -> Bool {
        refreshingProfileIDs.contains(profileID)
    }

    public func apiKey(for profile: AIProviderProfile) -> String {
        let stored = KeychainVault.loadString(forKey: profile.keychainAccount) ?? ""
        if !stored.isEmpty { return stored }
        guard profile.format != .customPost else { return "" }
        if profile.presetID == CloudAccountCore.cloudPresetID {
            guard CloudAccountCore.isMatchingCloudGatewayBaseURL(
                profile.baseURL,
                configuredBaseURL: cloudBootstrapBaseURL
            ) else {
                return ""
            }
            return CloudAccountService.shared.sessionToken
        }
        if profile.presetID == "github_models" {
            guard CloudAccountCore.isAllowedGitHubModelsBaseURL(profile.baseURL) else {
                return ""
            }
            return GitHubAccountService.shared.activeToken
        }
        return ""
    }

    public func isProfileReadyForRequest(_ profile: AIProviderProfile) -> Bool {
        if profile.format == .codexAccount { return false }
        if profile.format == .appleOnDevice {
            return AIProviderClient.appleOnDeviceStatus().available
        }
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            return localAuth.hasCredentials(for: profile)
        }
        if profile.presetID == CloudAccountCore.cloudPresetID {
            return !apiKey(for: profile).isEmpty
        }
        if profile.localAccountID != nil && localAuth.hasCredentials(for: profile) {
            return true
        }
        let key = apiKey(for: profile)
        if profile.presetID == "github_models" {
            return !key.isEmpty
        }
        if profile.requiresAPIKey {
            return !key.isEmpty
        }
        return !profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Smart Quota Fallback Recommendation

    public func isProfileReadyForFallback(_ profile: AIProviderProfile) -> Bool {
        isProfileReadyForRequest(profile)
    }

    private func isProfileFreeTier(_ profile: AIProviderProfile) -> Bool {
        if profile.presetID == CloudAccountCore.cloudPresetID {
            return false
        }
        let presetLower = profile.presetID.lowercased()
        let modelLower = profile.resolvedModelID.lowercased()
        let nameLower = profile.name.lowercased()
        return profile.allowKeylessAccess
            || profile.isLocal
            || profile.format == .appleOnDevice
            || presetLower.contains("free")
            || presetLower == "builtin_free_ai"
            || presetLower == "ai_horde_free"
            || presetLower == "github_models"
            || modelLower.contains(":free")
            || nameLower.contains("(free")
            || nameLower.contains("miễn phí")
    }

    private func effectiveQuotaUsedFraction(for profile: AIProviderProfile) -> Double {
        if profile.presetID == CloudAccountCore.cloudPresetID,
           profile.format != .customPost,
           CloudAccountCore.isMatchingCloudGatewayBaseURL(
               profile.baseURL,
               configuredBaseURL: cloudBootstrapBaseURL
           ),
           let q = CloudAccountService.shared.quota {
            return max(
                max(q.dayRequestUsedFraction, q.dayTokenUsedFraction),
                max(q.monthRequestUsedFraction, q.monthTokenUsedFraction)
            )
        }
        let status = AIQuotaTrackerService.shared.status(for: profile, localAccounts: localAuth.accounts)
        if status.policy.isUnlimitedLocal {
            return 0.0
        }
        return max(status.primarySummary.usedFraction ?? 0.0, status.weeklySummary.usedFraction ?? 0.0)
    }

    private func isolationBoundaryID(for profile: AIProviderProfile, isBusiness: Bool) -> String? {
        guard isBusiness else { return nil }
        if let localWS = profile.localWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines), !localWS.isEmpty {
            return localWS
        }
        if let codexWS = profile.codexWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines), !codexWS.isEmpty {
            return codexWS
        }
        return profile.id.uuidString
    }

    public func evaluateQuotaFallback(
        errorText: String? = nil,
        for failedProfile: AIProviderProfile? = nil,
        excluding failedBackupIDs: Set<UUID> = []
    ) {
        guard let active = failedProfile ?? activeProfile else {
            quotaFallbackRecommendation = nil
            return
        }
        let activeUsedFraction = effectiveQuotaUsedFraction(for: active)
        let activeIsBusiness = isProfileBusinessIsolated(active)
        let activeBoundaryID = isolationBoundaryID(for: active, isBusiness: activeIsBusiness)
        let candidates: [AIQuotaFallbackCandidate] = profiles
            .filter { !failedBackupIDs.contains($0.id) }
            .map { profile in
            let usedFraction = effectiveQuotaUsedFraction(for: profile)
            let resolvedModel = profile.resolvedModelID.isEmpty ? profile.name : profile.resolvedModelID
            let candidateIsBusiness = isProfileBusinessIsolated(profile)
            return AIQuotaFallbackCandidate(
                profileID: profile.id,
                displayName: profile.name,
                modelID: resolvedModel,
                isBusiness: candidateIsBusiness,
                isFreeTier: isProfileFreeTier(profile),
                usedFraction: usedFraction,
                isReady: isProfileReadyForFallback(profile),
                isolationBoundaryID: isolationBoundaryID(for: profile, isBusiness: candidateIsBusiness)
            )
        }
        let isVI = (AppLanguage.current == .vietnamese)
        quotaFallbackRecommendation = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: active.id,
            activeIsBusiness: activeIsBusiness,
            activeUsedFraction: activeUsedFraction,
            errorText: errorText,
            candidates: candidates,
            isVietnamese: isVI,
            activeIsolationBoundaryID: activeBoundaryID
        )
    }

    public func dismissQuotaFallbackRecommendation() {
        quotaFallbackRecommendation = nil
    }

    private func quotaErrorContext(for error: Error, fallbackText: String) -> String {
        let statusCode = (error as? AIProviderError)?.statusCode
        let codeHint = (statusCode == 429) ? " HTTP 429 rate limit" : ""
        return "\(error.localizedDescription)\(codeHint)\n\(fallbackText)"
    }

    private func resolveOutboundAuth(for profile: AIProviderProfile) async throws -> (apiKey: String, extraHeaders: [String: String]) {
        if profile.presetID == CloudAccountCore.cloudPresetID {
            let directKey = apiKey(for: profile)
            let matchesGateway = (profile.format != .customPost)
                && CloudAccountCore.isMatchingCloudGatewayBaseURL(
                    profile.baseURL,
                    configuredBaseURL: cloudBootstrapBaseURL
                )
            guard !directKey.isEmpty else {
                let manualKey = (KeychainVault.loadString(forKey: profile.keychainAccount) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if manualKey.isEmpty && !matchesGateway {
                    throw AIProviderError.unavailable(L10n.tr(
                        "Cấu hình 3012 Cloud này đang dùng Custom POST hoặc Base URL không khớp máy chủ 3012 Cloud hiện tại. Không tự động gửi token phiên.",
                        "This 3012 Cloud profile uses Custom POST or a Base URL that does not match the configured 3012 Cloud server. Refusing to auto-send your session token."
                    ))
                }
                throw AIProviderError.unavailable(L10n.tr(
                    "Vui lòng đăng nhập tài khoản 3012 Cloud trong Cài đặt để dùng 3012 Cloud AI.",
                    "Please sign in to your 3012 Cloud account in Settings to use 3012 Cloud AI."
                ))
            }
            let headers: [String: String] = matchesGateway
                ? ["X-3012-Device-ID": CloudAccountService.shared.deviceID]
                : [:]
            return (directKey, headers)
        }
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            let resolved = try await localAuth.validAccessToken(for: profile)
            var headers: [String: String] = [:]
            if let acctHeader = resolved.accountIDHeader, !acctHeader.isEmpty {
                headers["ChatGPT-Account-Id"] = acctHeader
            }
            return (resolved.token, headers)
        }
        let directKey = apiKey(for: profile)
        if !directKey.isEmpty {
            return (directKey, [:])
        }
        if profile.localAccountID != nil {
            let resolved = try await localAuth.validAccessToken(for: profile)
            var headers: [String: String] = [:]
            if localAuth.usesOAuthBearerToken(for: profile) {
                if profile.format == .anthropic {
                    headers["X-Anthropic-Auth-Mode"] = "oauth"
                } else if profile.format == .gemini {
                    headers["X-Google-Auth-Mode"] = "oauth"
                }
            }
            return (resolved.token, headers)
        }
        return ("", [:])
    }

    /// Runs a single streaming request for a specific profile (used by AI Model Arena and Inline AI Edit).
    public func streamDirectTurn(
        profileID: UUID,
        systemPrompt: String,
        history: [AIChatTurn]
    ) async -> Result<(stream: AsyncThrowingStream<String, Error>, modelLabel: String, profileName: String), AIProviderError> {
        guard let raw = self.profile(id: profileID) else {
            return .failure(.unavailable(L10n.tr("Không tìm thấy cấu hình AI.", "AI profile not found.")))
        }
        var hydrated = hydratedProfile(raw)
        let resolvedAuth: (apiKey: String, extraHeaders: [String: String])
        if hydrated.format == .chatgptLocalOAuth || hydrated.format == .githubCopilot || hydrated.presetID == CloudAccountCore.cloudPresetID || (hydrated.localAccountID != nil && apiKey(for: hydrated).isEmpty) {
            do {
                resolvedAuth = try await resolveOutboundAuth(for: hydrated)
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        } else {
            let key = apiKey(for: hydrated)
            if hydrated.requiresAPIKey && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Cấu hình \(hydrated.name) chưa có API Key.", "Profile \(hydrated.name) is missing an API key.")))
            }
            if hydrated.presetID == "github_models" && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Hãy đăng nhập GitHub trong 3012 hoặc nhập GitHub Token cho GitHub Models.", "Sign in to GitHub in 3012 or enter a GitHub Token for GitHub Models.")))
            }
            resolvedAuth = (key, [:])
        }
        var model = hydrated.resolvedModelID
        if model.isEmpty && hydrated.format != .customPost {
            _ = await refreshModels(for: profileID, announceChanges: false)
            if let refreshed = self.profile(id: profileID) {
                hydrated = hydratedProfile(refreshed)
                model = hydrated.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydrated.format == .customPost) && (hydrated.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            return .failure(.unavailable(L10n.tr("Chưa xác định được model cho \(hydrated.name).", "Could not resolve model ID for \(hydrated.name).")))
        }
        let stream: AsyncThrowingStream<String, Error>
        if hydrated.format == .codexAccount {
            stream = codexAccount.stream(profile: hydrated, system: systemPrompt, history: history, operation: UUID())
        } else {
            stream = AIProviderClient.streamChat(
                format: hydrated.format,
                baseURL: hydrated.baseURL,
                apiKey: resolvedAuth.apiKey,
                model: model,
                systemPrompt: systemPrompt,
                history: history,
                temperature: hydrated.useCustomTemperature ? hydrated.temperature : nil,
                maxOutputTokens: hydrated.maxOutputTokens,
                customConfig: hydrated.customPostConfig,
                extraHeaders: resolvedAuth.extraHeaders,
                enablePromptCaching: hydrated.enablePromptCaching,
                reasoningEffort: reasoningEffort,
                quotaAccountKey: AIQuotaTrackerService.shared.accountKey(for: hydrated)
            )
        }
        return .success((stream, model.isEmpty ? "custom-post" : model, hydrated.name))
    }

    /// Collects a full completion using the active profile, automatically failing over to backup profiles on 429/503 if enabled.
    public func collectSingleCompletionWithFallback(
        systemPrompt: String,
        history: [AIChatTurn]
    ) async -> Result<(text: String, modelLabel: String, switchedFrom: String?), AIProviderError> {
        guard let primary = activeProfile else {
            return .failure(.unavailable(L10n.tr("Chưa cấu hình AI nào. Mở Cấu hình AI để thêm provider miễn phí hoặc API key.", "No AI provider configured. Open AI Settings to add a free provider or API key.")))
        }
        let primaryIsolated = isProfileBusinessIsolated(primary)
        let primaryBoundary = isolationBoundaryID(for: primary, isBusiness: primaryIsolated)
        return await collectSingleCompletionPinned(
            profileID: primary.id,
            expectedBusinessIsolated: primaryIsolated,
            expectedIsolationBoundaryID: primaryBoundary,
            systemPrompt: systemPrompt,
            history: history
        )
    }

    /// Collects a full completion pinned to an originating profile and isolation boundary,
    /// aborting safely if the pinned profile disappears or its Business/Personal isolation boundary changes.
    public func collectSingleCompletionPinned(
        profileID: UUID,
        expectedBusinessIsolated: Bool,
        expectedIsolationBoundaryID: String? = nil,
        systemPrompt: String,
        history: [AIChatTurn]
    ) async -> Result<(text: String, modelLabel: String, switchedFrom: String?), AIProviderError> {
        func verifyBoundaryInvariant() -> Result<AIProviderProfile, AIProviderError> {
            guard let pinned = self.profile(id: profileID) else {
                return .failure(.unavailable(L10n.tr(
                    "Hồ sơ AI đã ghim không còn tồn tại; đã dừng an toàn.",
                    "Pinned AI profile is no longer available; aborted safely."
                )))
            }
            let currentIsolated = isProfileBusinessIsolated(pinned)
            let currentBoundary = isolationBoundaryID(for: pinned, isBusiness: currentIsolated)
            guard currentIsolated == expectedBusinessIsolated else {
                return .failure(.unavailable(L10n.tr(
                    "Ranh giới cách ly Workspace Business/Personal đã thay đổi; đã dừng an toàn.",
                    "Business/Personal workspace isolation boundary changed; aborted safely."
                )))
            }
            if expectedBusinessIsolated,
               let expectedIsolationBoundaryID,
               currentBoundary != expectedIsolationBoundaryID {
                return .failure(.unavailable(L10n.tr(
                    "Workspace Business đã thay đổi trong lúc chạy; đã dừng an toàn.",
                    "Business workspace boundary changed mid-run; aborted safely."
                )))
            }
            return .success(pinned)
        }

        let primary: AIProviderProfile
        switch verifyBoundaryInvariant() {
        case .failure(let err):
            return .failure(err)
        case .success(let resolved):
            primary = resolved
        }

        var candidateIDs: [UUID] = [primary.id]
        if enableAutoFallback && !expectedBusinessIsolated {
            let backups = AIFallbackPolicy.fallbackCandidates(
                excluding: primary.id,
                available: profiles.map { (id: $0.id, isEligible: isProfileReadyForRequest($0) && !isProfileBusinessIsolated($0)) }
            )
            candidateIDs.append(contentsOf: backups.prefix(2))
        }

        var primaryError: Error? = nil
        var lastError: Error = AIProviderError.emptyResponse
        for (idx, candidateID) in candidateIDs.enumerated() {
            if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
            if case .failure(let boundaryErr) = verifyBoundaryInvariant() {
                return .failure(boundaryErr)
            }
            if idx > 0 {
                guard let backupProfile = self.profile(id: candidateID),
                      !isProfileBusinessIsolated(backupProfile) else {
                    continue
                }
            }
            let prepared = await streamDirectTurn(profileID: candidateID, systemPrompt: systemPrompt, history: history)
            switch prepared {
            case .failure(let err):
                if idx == 0 { primaryError = err }
                lastError = err
                if idx == 0 && (!enableAutoFallback || expectedBusinessIsolated) { return .failure(err) }
                continue
            case .success(let req):
                var acc = ""
                do {
                    for try await chunk in req.stream {
                        if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
                        acc += chunk
                    }
                    if case .failure(let boundaryErr) = verifyBoundaryInvariant() {
                        return .failure(boundaryErr)
                    }
                    guard !acc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw AIProviderError.emptyResponse
                    }
                    let historyPromptText = history.map(\.text).joined(separator: "\n")
                    recordTokenTelemetry(
                        projectPath: currentProjectPath,
                        providerName: req.profileName,
                        modelID: req.modelLabel,
                        promptText: systemPrompt + "\n" + historyPromptText,
                        outputText: acc,
                        profileID: candidateID
                    )
                    let switched = idx > 0 ? primary.name : nil
                    return .success((acc, "\(req.profileName) • \(req.modelLabel)", switched))
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                        return .failure(.unavailable("Cancelled"))
                    }
                    if idx == 0 { primaryError = error }
                    lastError = error
                    let code = (error as? AIProviderError)?.statusCode
                    let canContinue = (idx > 0 && acc.isEmpty)
                        || AIFallbackPolicy.shouldFallback(statusCode: code, errorMessage: error.localizedDescription)
                    if enableAutoFallback && !expectedBusinessIsolated
                        && canContinue
                        && idx + 1 < candidateIDs.count {
                        continue
                    }
                    let reported = primaryError ?? error
                    if let aiErr = reported as? AIProviderError {
                        return .failure(aiErr)
                    }
                    return .failure(.unavailable(reported.localizedDescription))
                }
            }
        }
        let reported = primaryError ?? lastError
        if let aiErr = reported as? AIProviderError {
            return .failure(aiErr)
        }
        return .failure(.unavailable(reported.localizedDescription))
    }

    public func setAPIKey(_ key: String, for profileID: UUID) {
        guard let profile = self.profile(id: profileID) else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainVault.delete(forKey: profile.keychainAccount)
        } else {
            KeychainVault.saveString(trimmed, forKey: profile.keychainAccount)
        }
    }

    public func loadCustomHeaderSecrets(for profile: AIProviderProfile) -> [String: String] {
        guard let raw = KeychainVault.loadString(forKey: profile.customHeadersKeychainAccount),
              let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    public func saveCustomHeaderSecrets(from profile: AIProviderProfile) {
        guard let cfg = profile.customPostConfig else {
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
            return
        }
        var secrets: [String: String] = [:]
        for item in cfg.headers where item.isSecret {
            let trimmedVal = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedVal.isEmpty {
                secrets[item.id.uuidString] = item.value
            }
        }
        if secrets.isEmpty {
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
        } else if let data = try? JSONEncoder().encode(secrets),
                  let jsonStr = String(data: data, encoding: .utf8) {
            KeychainVault.saveString(jsonStr, forKey: profile.customHeadersKeychainAccount)
        }
    }

    public func hydratedProfile(_ profile: AIProviderProfile) -> AIProviderProfile {
        guard var cfg = profile.customPostConfig else { return profile }
        let secrets = loadCustomHeaderSecrets(for: profile)
        guard !secrets.isEmpty else { return profile }
        cfg.headers = cfg.headers.map { item in
            var copy = item
            if copy.isSecret, let secret = secrets[copy.id.uuidString], !secret.isEmpty {
                copy.value = secret
            }
            return copy
        }
        var updated = profile
        updated.customPostConfig = cfg
        return updated
    }

    // MARK: - Unified Local AI Account Binding & Workspace Isolation

    public func useLocalAccount(accountID: UUID, workspaceID: String? = nil) async {
        guard let initialAccount = localAuth.account(id: accountID) else {
            localAuth.errorMessage = WorkspaceIsolationError.missingBoundAccount.localizedDescription
            return
        }

        switch initialAccount.kind {
        case .chatgptLocal:
            var record = initialAccount
            let targetWSID = workspaceID ?? record.selectedWorkspaceID
            if let targetWSID, targetWSID != record.selectedWorkspaceID {
                do {
                    let switched = try localAuth.switchChatGPTWorkspace(accountID: accountID, toWorkspaceID: targetWSID)
                    record = switched.record
                } catch {
                    localAuth.errorMessage = error.localizedDescription
                    return
                }
            }
            let effectiveWSID = record.selectedWorkspaceID
            let targetWS = record.workspaces.first(where: { $0.id == effectiveWSID })
            let previousWorkspaceID = activeProfile?.localWorkspaceID ?? activeProfile?.codexWorkspaceID
            let previousFormat = activeProfile?.format

            // Always create or reuse a dedicated isolated profile per (accountID, workspaceID).
            // NEVER mutate another workspace's profile in-place.
            let existing = profiles.first(where: {
                $0.format == .chatgptLocalOAuth
                    && $0.localAccountID == accountID
                    && $0.localWorkspaceID == effectiveWSID
            })
            let preset = AIProviderPreset.preset(id: "chatgpt_local")
                ?? AIProviderPreset(
                    id: "chatgpt_local",
                    name: "ChatGPT Account (Local)",
                    format: .chatgptLocalOAuth,
                    baseURL: "https://chatgpt.com/backend-api/codex/responses",
                    requiresAPIKey: false,
                    isLocal: false,
                    symbol: "person.crop.circle.badge.checkmark",
                    defaultModelFilter: "",
                    note: ""
                )
            var value = existing ?? AIProviderProfile(preset: preset)
            value.format = .chatgptLocalOAuth
            value.presetID = "chatgpt_local"
            value.baseURL = "https://chatgpt.com/backend-api/codex/responses"
            value.brandID = "openai"
            value.localAccountID = accountID
            value.localWorkspaceID = effectiveWSID
            value.localWorkspaceName = targetWS?.displayTitle ?? record.planLabel
            value.localWorkspaceKind = targetWS?.classification.rawValue
            let labelSuffix = targetWS?.displayTitle ?? (record.planLabel.isEmpty ? record.displayName : record.planLabel)
            value.name = "ChatGPT • \(labelSuffix)"

            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }

            let needsFreshThread = WorkspaceIsolationGuard.requiresFreshChatThread(
                previousWorkspaceID: previousWorkspaceID,
                nextWorkspaceID: effectiveWSID,
                workspaces: record.workspaces
            ) || (previousFormat != .chatgptLocalOAuth && (targetWS?.classification == .business || targetWS?.classification == .edu))
            if needsFreshThread {
                clearPromptQueue()
                flushHistoryToDisk()
            }

            setActiveProfile(value.id)
            if needsFreshThread {
                createNewSession()
            }
            ensureActiveSessionMatchesBoundary(for: value)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .githubCopilot:
            let existing = profiles.first(where: { $0.format == .githubCopilot && $0.localAccountID == accountID })
            let preset = AIProviderPreset.preset(id: "github_copilot")
                ?? AIProviderPreset(
                    id: "github_copilot",
                    name: "GitHub Copilot",
                    format: .githubCopilot,
                    baseURL: "https://api.githubcopilot.com",
                    requiresAPIKey: false,
                    isLocal: false,
                    symbol: "chevron.left.forwardslash.chevron.right",
                    defaultModelFilter: "",
                    note: ""
                )
            var value = existing ?? AIProviderProfile(preset: preset)
            value.format = .githubCopilot
            value.presetID = "github_copilot"
            value.baseURL = "https://api.githubcopilot.com"
            value.localAccountID = accountID
            value.name = "Copilot • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .openRouterOAuth:
            let existing = profiles.first(where: { $0.presetID == "openrouter" && $0.localAccountID == accountID })
            guard let preset = AIProviderPreset.preset(id: "openrouter") else { return }
            var value = existing ?? AIProviderProfile(preset: preset)
            value.localAccountID = accountID
            value.brandID = "openrouter"
            value.name = "OpenRouter • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            if let key = localAuth.storedAPIKey(forAccountID: accountID) {
                setAPIKey(key, for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .googleGemini:
            let existing = profiles.first(where: { $0.format == .gemini && $0.localAccountID == accountID })
            guard let preset = AIProviderPreset.preset(id: "gemini") else { return }
            var value = existing ?? AIProviderProfile(preset: preset)
            value.localAccountID = accountID
            value.brandID = "gemini"
            value.name = "Gemini • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            if let key = localAuth.storedAPIKey(forAccountID: accountID) {
                setAPIKey(key, for: value.id)
            } else {
                setAPIKey("", for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .anthropicClaude:
            let existing = profiles.first(where: { $0.format == .anthropic && $0.localAccountID == accountID })
            guard let preset = AIProviderPreset.preset(id: "anthropic") else { return }
            var value = existing ?? AIProviderProfile(preset: preset)
            value.localAccountID = accountID
            value.brandID = "claude"
            value.enablePromptCaching = true
            value.name = "Claude • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            if let key = localAuth.storedAPIKey(forAccountID: accountID) {
                setAPIKey(key, for: value.id)
            } else {
                setAPIKey("", for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)
        }
    }

    public func switchLocalChatGPTWorkspace(accountID: UUID, toWorkspaceID targetID: String) async {
        stopGenerating()
        clearPromptQueue()
        do {
            _ = try localAuth.switchChatGPTWorkspace(accountID: accountID, toWorkspaceID: targetID)
            await useLocalAccount(accountID: accountID, workspaceID: targetID)
            localAuth.errorMessage = nil
        } catch {
            localAuth.errorMessage = error.localizedDescription
        }
    }

    public func signOutLocalAccount(accountID: UUID) {
        let wasActive = activeProfile?.localAccountID == accountID
        stopGenerating()
        clearPromptQueue()
        localAuth.signOut(accountID: accountID)
        let boundIDs = profiles.filter { $0.localAccountID == accountID }.map(\.id)
        for pid in boundIDs {
            deleteProfile(id: pid)
        }
        if wasActive {
            ensureActiveSessionMatchesBoundary()
        }
    }

    // MARK: - Profile Management
    func useCodexAccount(profileID: UUID? = nil) async {
        do {
            await codexAccount.refresh()
            guard let host = codexAccount.currentHostKey, codexAccount.status?.account?.isChatGPT == true else {
                throw ProjectAgentFailure.recovery("Đăng nhập ChatGPT trên VPS này trước.")
            }
            let workspaceID = codexAccount.workspaceCatalog?.selectedWorkspaceId
            let previousWorkspaceID = activeProfile?.codexWorkspaceID
            let models = try await codexAccount.models(boundHost: host, workspaceID: workspaceID)
            guard !models.isEmpty else { throw ProjectAgentFailure.recovery("Tài khoản chưa trả model Codex khả dụng.") }
            let existing = profileID.flatMap { self.profile(id: $0) }
                ?? profiles.first(where: { $0.format == .codexAccount && $0.codexHostKey == host && $0.codexWorkspaceID == workspaceID })
            var value = existing ?? AIProviderProfile(preset: AIProviderPreset.all.first { $0.id == "codex" }!)
            value.format = .codexAccount
            value.presetID = "codex"
            value.baseURL = ""
            value.brandID = "codex"
            value.codexHostKey = host
            value.codexWorkspaceID = workspaceID
            let selectedCodexWS = codexAccount.workspaceCatalog?.workspaces.first(where: { $0.id == workspaceID })
            let codexClass = classifyCodexWorkspace(
                workspace: selectedCodexWS,
                planType: codexAccount.status?.account?.planType
            )
            value.localWorkspaceKind = codexClass.rawValue
            value.localWorkspaceName = selectedCodexWS?.name ?? codexAccount.status?.account?.workspaceName
            if existing == nil {
                value.name = "Codex • " + (codexAccount.status?.account?.workspaceName ?? codexAccount.hostLabel)
            }
            value.cachedModels = models
            value.lastModelRefresh = Date()
            value.selectionMode = .fixed
            if !models.contains(where: { $0.id == value.fixedModelID }) {
                value.fixedModelID = codexAccount.preferredModelID ?? models[0].id
            }
            if existing == nil { profiles.append(value); persistProfiles() }
            else { updateProfile(value) }
            if previousWorkspaceID != workspaceID {
                clearPromptQueue()
                flushHistoryToDisk()
            }
            setActiveProfile(value.id)
            if previousWorkspaceID != workspaceID && !messages.isEmpty {
                createNewSession()
            }
            ensureActiveSessionMatchesBoundary(for: value)
            codexAccount.errorMessage = nil
        } catch { codexAccount.errorMessage = error.localizedDescription }
    }

    func switchCodexWorkspace(to id: String) async {
        guard !isThinking else { return }
        clearPromptQueue()
        do {
            try await codexAccount.switchWorkspace(to: id)
            flushHistoryToDisk()
            let host = codexAccount.currentHostKey
            for index in profiles.indices where profiles[index].format == .codexAccount && profiles[index].codexHostKey == host {
                profiles[index].cachedModels = []
                profiles[index].fixedModelID = ""
            }
            persistProfiles()
            await codexAccount.refresh()
            if activeProfile?.format == .codexAccount && activeProfile?.codexHostKey == host {
                await useCodexAccount()
            }
        } catch { codexAccount.errorMessage = error.localizedDescription }
    }

    func reloginCodexAccount() async {
        guard !isThinking else { return }
        await signOutCodexAccount()
        guard codexAccount.errorMessage == nil else { return }
        await codexAccount.refresh()
        await codexAccount.login()
    }

    func signOutCodexAccount() async {
        stopGenerating()
        clearPromptQueue()
        let host = codexAccount.currentHostKey
        await codexAccount.logout()
        guard codexAccount.errorMessage == nil else { return }
        flushHistoryToDisk()
        createNewSession()
        for index in profiles.indices where profiles[index].format == .codexAccount && profiles[index].codexHostKey == host {
            profiles[index].cachedModels = []
            profiles[index].fixedModelID = ""
        }
        persistProfiles()
    }


    // MARK: - Built-In Zero-Key Free AI & Live Free-LLM Directory

    @discardableResult
    public func ensureBuiltInFreeAIProfile(activate: Bool = true) -> UUID {
        if let existing = profiles.first(where: { $0.presetID == "builtin_free_ai" }) {
            if activate {
                setActiveProfile(existing.id)
            }
            return existing.id
        }
        let preset = AIProviderPreset.preset(id: "builtin_free_ai")
            ?? AIProviderPreset(
                id: "builtin_free_ai",
                name: "Kilo AI Gateway (Free • 0 Key)",
                format: .openAICompatible,
                baseURL: FreeLLMDirectoryCore.kiloGatewayBaseURL,
                requiresAPIKey: false,
                isLocal: false,
                symbol: "terminal",
                defaultModelFilter: ":free, kilo-auto/free, openrouter/free",
                note: "Sẵn dùng ngay không cần API Key hay đăng ký (Kilo AI Gateway • 200 lượt/giờ)"
            )
        let profile = AIProviderProfile(preset: preset)
        profiles.insert(profile, at: 0)
        persistProfiles()
        if activate {
            setActiveProfile(profile.id)
        }
        return profile.id
    }

    @discardableResult
    public func ensureBuiltInBackupAIHordeProfile(activate: Bool = false) -> UUID {
        if let existing = profiles.first(where: { $0.presetID == "ai_horde_free" }) {
            if activate {
                setActiveProfile(existing.id)
            }
            return existing.id
        }
        let preset = AIProviderPreset.preset(id: "ai_horde_free")
            ?? AIProviderPreset(
                id: "ai_horde_free",
                name: "AI Horde Free (Dự phòng • 0 Key)",
                format: .openAICompatible,
                baseURL: FreeLLMDirectoryCore.aiHordeBaseURL,
                requiresAPIKey: false,
                isLocal: false,
                symbol: "server.rack",
                defaultModelFilter: "",
                note: "Cụm cộng đồng miễn phí không cần API Key (dự phòng tự động)"
            )
        let profile = AIProviderProfile(preset: preset)
        profiles.append(profile)
        persistProfiles()
        if activate {
            setActiveProfile(profile.id)
        }
        return profile.id
    }

    private func loadCachedFreeLLMDirectory() {
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: Self.freeLLMDirectoryCacheKey)
            ?? (try? Data(contentsOf: freeLLMDirectoryCacheFileURL))
        guard let data,
              let snapshot = try? JSONDecoder().decode(FreeLLMDirectorySnapshot.self, from: data) else {
            freeLLMDirectory = FreeLLMDirectoryCore.builtInKeylessProviders
            return
        }
        freeLLMDirectory = FreeLLMDirectoryCore.mergedWithBuiltIn(snapshot.providers)
        freeLLMUpdatedAt = snapshot.updatedAt
    }

    private func currentAppVersionAndBuild() -> (version: String, build: Int) {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "9.15.0"
        let buildStr = (info?["CFBundleVersion"] as? String) ?? "57"
        return (version, Int(buildStr) ?? 57)
    }

    private func loadCachedCloudBootstrap() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: CloudBootstrapCore.cachedBootstrapSnapshotDefaultsKey),
              let snapshot = try? JSONDecoder().decode(CloudBootstrapSnapshot.self, from: data) else {
            return
        }
        cachedCloudBootstrapSnapshot = snapshot
        applyCloudBootstrapSnapshot(snapshot, applyProviders: !snapshot.providers.isEmpty)
    }

    private func applyCloudBootstrapSnapshot(
        _ snapshot: CloudBootstrapSnapshot,
        applyProviders: Bool,
        ignoreDismissedUpdate: Bool = false
    ) {
        cachedCloudBootstrapSnapshot = snapshot
        cloudFeatureFlags = snapshot.featureFlags
        if applyProviders && !snapshot.providers.isEmpty {
            freeLLMDirectory = snapshot.providers
            if !snapshot.updatedAt.isEmpty {
                freeLLMUpdatedAt = snapshot.updatedAt
            }
            freeLLMDirectoryError = nil
            cloudBootstrapSourceLabel = "3012 Cloud"
            syncManagedFreeProfiles(with: snapshot.providers)
        }

        let defaults = UserDefaults.standard
        let (ver, build) = currentAppVersionAndBuild()
        let dismissedBuildVal = defaults.integer(forKey: CloudBootstrapCore.dismissedUpdateBuildDefaultsKey)
        let dismissedBuild: Int? = (!ignoreDismissedUpdate && dismissedBuildVal > 0) ? dismissedBuildVal : nil
        switch CloudBootstrapCore.evaluateUpdate(
            snapshot: snapshot,
            currentVersion: ver,
            currentBuild: build,
            dismissedBuild: dismissedBuild
        ) {
        case .upToDate:
            cloudAppUpdate = nil
            cloudUpdateRequired = false
        case .optional(let info):
            cloudAppUpdate = info
            cloudUpdateRequired = false
        case .required(let info):
            cloudAppUpdate = info
            cloudUpdateRequired = true
        }

        if let notice = snapshot.announcement {
            let dismissedID = defaults.string(forKey: CloudBootstrapCore.dismissedAnnouncementIDDefaultsKey)
            if dismissedID == notice.id && notice.level != "critical" {
                cloudAnnouncement = nil
            } else {
                cloudAnnouncement = notice
            }
        } else {
            cloudAnnouncement = nil
        }
    }

    private func syncManagedFreeProfiles(with remoteProviders: [FreeLLMProviderEntry]) {
        let bySlug = Dictionary(remoteProviders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var didMutate = false
        for index in profiles.indices {
            let presetID = profiles[index].presetID
            let slug: String
            if presetID == "builtin_free_ai" {
                slug = "kilo-gateway"
            } else if presetID == "ai_horde_free" {
                slug = "ai-horde"
            } else if presetID.hasPrefix("freellm_") {
                slug = String(presetID.dropFirst("freellm_".count))
            } else {
                continue
            }
            guard let entry = bySlug[slug],
                  !entry.models.isEmpty,
                  !entry.hasTemplatePlaceholder,
                  CloudBootstrapCore.isStrictPublicHTTPSURL(entry.baseURL) else {
                continue
            }
            let newModels = entry.models.map { AIModelInfo(id: $0) }
            if profiles[index].cachedModels.map(\.id) != entry.models {
                profiles[index].cachedModels = newModels
                didMutate = true
            }
            if profiles[index].baseURL != entry.baseURL {
                profiles[index].baseURL = entry.baseURL
                didMutate = true
            }
            if !profiles[index].fixedModelID.isEmpty && !entry.models.contains(profiles[index].fixedModelID) {
                profiles[index].fixedModelID = entry.defaultModelID
                didMutate = true
            }
        }
        if didMutate {
            persistProfiles()
        }
    }

    public func dismissOptionalCloudUpdate() {
        guard !cloudUpdateRequired, let info = cloudAppUpdate else { return }
        UserDefaults.standard.set(info.buildNumber, forKey: CloudBootstrapCore.dismissedUpdateBuildDefaultsKey)
        cloudAppUpdate = nil
    }

    public func dismissCloudAnnouncement() {
        guard let notice = cloudAnnouncement else { return }
        UserDefaults.standard.set(notice.id, forKey: CloudBootstrapCore.dismissedAnnouncementIDDefaultsKey)
        cloudAnnouncement = nil
    }

    private func clearCachedCloudBootstrapState() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: CloudBootstrapCore.cachedBootstrapETagDefaultsKey)
        defaults.removeObject(forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)
        defaults.removeObject(forKey: CloudBootstrapCore.cachedBootstrapSnapshotDefaultsKey)
        cachedCloudBootstrapSnapshot = nil
        cloudAppUpdate = nil
        cloudUpdateRequired = false
        cloudAnnouncement = nil
        cloudFeatureFlags = [:]
        cloudBootstrapStatusMessage = nil
    }

    @discardableResult
    public func updateCloudBootstrapBaseURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaults = UserDefaults.standard
        if trimmed.isEmpty {
            defaults.removeObject(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
            clearCachedCloudBootstrapState()
            cloudBootstrapBaseURL = CloudBootstrapCore.defaultBaseURL
            CloudAccountService.shared.handleBaseURLChanged()
            return true
        }
        guard CloudBootstrapCore.isValidCustomBaseURL(trimmed) else {
            return false
        }
        let normalized = CloudBootstrapCore.normalizedBaseURL(trimmed)
        defaults.set(normalized, forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        clearCachedCloudBootstrapState()
        cloudBootstrapBaseURL = normalized
        CloudAccountService.shared.handleBaseURLChanged()
        return true
    }

    /// Auto-provisions or updates the unified `3012 Cloud AI` provider profile from live Cloud Account models.
    public func syncCloudAccountAIProfile(
        models: [CloudGatewayModel],
        user: CloudUserProfile?,
        gatewayBaseURL: String
    ) {
        let existingIdx = profiles.firstIndex(where: { $0.presetID == CloudAccountCore.cloudPresetID })
        guard let user else {
            if let idx = existingIdx {
                var copy = profiles[idx]
                let manualKey = KeychainVault.loadString(forKey: copy.keychainAccount) ?? ""
                if manualKey.isEmpty {
                    copy.name = "3012 Cloud AI"
                    copy.baseURL = gatewayBaseURL
                    copy.cachedModels = []
                    copy.fixedModelID = ""
                    copy.lastModelRefresh = nil
                    updateProfile(copy)
                    if activeProfileID == copy.id {
                        if let readyFallback = profiles.first(where: {
                            $0.id != copy.id && isProfileReadyForRequest($0) && !isProfileBusinessIsolated($0)
                        }) ?? profiles.first(where: { $0.id != copy.id && isProfileReadyForRequest($0) }) {
                            setActiveProfile(readyFallback.id)
                        } else {
                            _ = ensureBuiltInFreeAIProfile(activate: true)
                        }
                    }
                }
            }
            return
        }

        let mappedModels: [AIModelInfo] = models.map { item in
            AIModelInfo(
                id: item.id,
                displayName: item.displayName,
                contextWindow: item.contextWindow > 0 ? item.contextWindow : nil
            )
        }

        if let idx = existingIdx {
            var copy = profiles[idx]
            copy.baseURL = gatewayBaseURL
            copy.name = "3012 Cloud (\(user.planName))"
            copy.brandID = AIProviderBrand.cloud3012.rawValue
            if !mappedModels.isEmpty {
                copy.cachedModels = mappedModels
                copy.lastModelRefresh = Date()
                if copy.fixedModelID.isEmpty || !mappedModels.contains(where: { $0.id == copy.fixedModelID }) {
                    copy.fixedModelID = mappedModels[0].id
                }
            }
            updateProfile(copy)
        } else if let preset = AIProviderPreset.preset(id: CloudAccountCore.cloudPresetID) {
            var created = AIProviderProfile(preset: preset)
            created.baseURL = gatewayBaseURL
            created.name = "3012 Cloud (\(user.planName))"
            created.brandID = AIProviderBrand.cloud3012.rawValue
            created.selectionMode = .fixed
            created.cachedModels = mappedModels
            created.fixedModelID = mappedModels.first?.id ?? ""
            created.lastModelRefresh = mappedModels.isEmpty ? nil : Date()
            profiles.insert(created, at: 0)
            persistProfiles()
            let currentPreset = activeProfile?.presetID ?? ""
            if activeProfile == nil || currentPreset == "builtin_free_ai" || currentPreset == "ai_horde_free" {
                setActiveProfile(created.id)
            }
        }
    }

    public func activateCloudAccountAIProfile() {
        if let existing = profiles.first(where: { $0.presetID == CloudAccountCore.cloudPresetID }) {
            setActiveProfile(existing.id)
        } else if let user = CloudAccountService.shared.user {
            syncCloudAccountAIProfile(
                models: CloudAccountService.shared.gatewayModels,
                user: user,
                gatewayBaseURL: CloudAccountService.shared.aiGatewayBaseURL
            )
            if let created = profiles.first(where: { $0.presetID == CloudAccountCore.cloudPresetID }) {
                setActiveProfile(created.id)
            }
        }
    }

    /// Syncs remote AI models, in-app update notices, announcements, and feature flags from 3012 Cloud.
    /// Returns `true` when 3012 Cloud responded cleanly (HTTP 200 or 304) and delivered providers.
    @discardableResult
    public func refreshCloudBootstrap(force: Bool = false) async -> Bool {
        guard !isCheckingCloudBootstrap else { return false }
        let requestedBaseURL = cloudBootstrapBaseURL
        let defaults = UserDefaults.standard
        if !force {
            let lastFetched = defaults.double(forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)
            let isFresh = lastFetched > 0 && (Date().timeIntervalSince1970 - lastFetched) < Self.cloudBootstrapRefreshInterval
            if isFresh, let cached = cachedCloudBootstrapSnapshot {
                applyCloudBootstrapSnapshot(cached, applyProviders: !cached.providers.isEmpty)
                return !cached.providers.isEmpty
            }
        }

        let (ver, build) = currentAppVersionAndBuild()
        guard let url = CloudBootstrapCore.bootstrapURL(
            baseURL: requestedBaseURL,
            currentVersion: ver,
            currentBuild: build,
            distribution: CloudBootstrapCore.defaultDistribution
        ),
        let host = url.host,
        !host.isEmpty else {
            if force {
                cloudBootstrapStatusMessage = L10n.tr(
                    "URL 3012 Cloud không hợp lệ (chỉ chấp nhận HTTPS công khai).",
                    "Invalid 3012 Cloud URL (public HTTPS only)."
                )
            }
            return false
        }

        isCheckingCloudBootstrap = true
        defer { isCheckingCloudBootstrap = false }

        let hostIsPublic = await Task.detached(priority: .userInitiated) {
            FreeLLMDirectoryRedirectBlocker.resolveAndValidatePublicHost(host)
        }.value
        guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
        guard hostIsPublic else {
            if force {
                cloudBootstrapStatusMessage = L10n.tr(
                    "Chưa kết nối được 3012 Cloud hoặc máy chủ không hợp lệ (đang dùng nguồn dự phòng).",
                    "3012 Cloud unreachable or non-public host (using fallback catalog)."
                )
            }
            return false
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let redirectBlocker = FreeLLMDirectoryRedirectBlocker()
        let session = URLSession(configuration: config, delegate: redirectBlocker, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        if cachedCloudBootstrapSnapshot != nil,
           let cachedETag = defaults.string(forKey: CloudBootstrapCore.cachedBootstrapETagDefaultsKey),
           !cachedETag.isEmpty {
            request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }

        let maxBytes = 2 * 1024 * 1024
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: redirectBlocker)
            guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
            guard let http = response as? HTTPURLResponse else { return false }

            if http.statusCode == 304 {
                for try await _ in bytes { break }
                let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
                guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
                guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else { return false }
                defaults.set(Date().timeIntervalSince1970, forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)
                if let cached = cachedCloudBootstrapSnapshot {
                    applyCloudBootstrapSnapshot(
                        cached,
                        applyProviders: !cached.providers.isEmpty,
                        ignoreDismissedUpdate: force
                    )
                    if force {
                        if let update = cloudAppUpdate {
                            cloudBootstrapStatusMessage = L10n.tr(
                                "Có bản mới v\(update.version) (Build \(update.buildNumber)).",
                                "New version v\(update.version) (Build \(update.buildNumber)) available."
                            )
                        } else {
                            cloudBootstrapStatusMessage = L10n.tr(
                                "Bạn đang dùng bản mới nhất (v\(ver) • Build \(build)).",
                                "You are up to date (v\(ver) • Build \(build))."
                            )
                        }
                    }
                    return !cached.providers.isEmpty
                }
                return false
            }

            guard (200...299).contains(http.statusCode) else {
                if force, self.cloudBootstrapBaseURL == requestedBaseURL {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "3012 Cloud tạm chưa phản hồi (HTTP \(http.statusCode)). Đang dùng nguồn dự phòng.",
                        "3012 Cloud unavailable (HTTP \(http.statusCode)). Using fallback catalog."
                    )
                }
                return false
            }

            if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                return false
            }

            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                if data.count >= maxBytes {
                    return false
                }
                data.append(byte)
            }

            let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
            guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
            guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else {
                return false
            }

            guard let snapshot = CloudBootstrapCore.parseBootstrapJSON(data) else {
                if force, self.cloudBootstrapBaseURL == requestedBaseURL {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "Phản hồi 3012 Cloud không đúng định dạng.",
                        "Unexpected 3012 Cloud payload format."
                    )
                }
                return false
            }

            guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
            if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                defaults.set(etag, forKey: CloudBootstrapCore.cachedBootstrapETagDefaultsKey)
            }
            if let encoded = try? JSONEncoder().encode(snapshot), encoded.count <= 512 * 1024 {
                defaults.set(encoded, forKey: CloudBootstrapCore.cachedBootstrapSnapshotDefaultsKey)
            }
            defaults.set(Date().timeIntervalSince1970, forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)

            applyCloudBootstrapSnapshot(
                snapshot,
                applyProviders: !snapshot.providers.isEmpty,
                ignoreDismissedUpdate: force
            )

            if force {
                if let update = cloudAppUpdate {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "Có bản mới v\(update.version) (Build \(update.buildNumber)).",
                        "New version v\(update.version) (Build \(update.buildNumber)) available."
                    )
                } else {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "Đã đồng bộ 3012 Cloud • Bản hiện tại v\(ver) (Build \(build)) là mới nhất.",
                        "Synced 3012 Cloud • Current v\(ver) (Build \(build)) is up to date."
                    )
                }
            }
            return !snapshot.providers.isEmpty
        } catch {
            if force, self.cloudBootstrapBaseURL == requestedBaseURL {
                cloudBootstrapStatusMessage = L10n.tr(
                    "Chưa kết nối được 3012 Cloud (đang dùng danh mục dự phòng cục bộ).",
                    "3012 Cloud unreachable right now (using fallback catalog)."
                )
            }
            return false
        }
    }

    public func refreshFreeLLMDirectory(force: Bool = false) async {
        guard !isRefreshingFreeLLMDirectory else { return }
        isRefreshingFreeLLMDirectory = true
        defer { isRefreshingFreeLLMDirectory = false }

        // 1. Prefer 3012 Cloud Control Plane first (instant remote model edits + in-app update notices).
        let cloudDeliveredProviders = await refreshCloudBootstrap(force: force)
        if cloudDeliveredProviders {
            return
        }

        let defaults = UserDefaults.standard
        if !force {
            let lastFetched = defaults.double(forKey: Self.freeLLMDirectoryFetchedAtKey)
            let isFresh = lastFetched > 0 && (Date().timeIntervalSince1970 - lastFetched) < Self.freeLLMDirectoryRefreshInterval
            if isFresh && freeLLMDirectory.count > FreeLLMDirectoryCore.builtInKeylessProviders.count {
                return
            }
        }
        guard let url = URL(string: FreeLLMDirectoryCore.feedURLString),
              url.scheme?.lowercased() == "https",
              let feedHost = url.host,
              !feedHost.isEmpty,
              AgentToolkitV3Core.isAllowedAgentHTTPURL(url.absoluteString, allowedLiveServerPort: nil) else {
            return
        }

        let feedHostPublic = await Task.detached(priority: .userInitiated) {
            FreeLLMDirectoryRedirectBlocker.resolveAndValidatePublicHost(feedHost)
        }.value
        guard feedHostPublic else {
            freeLLMDirectoryError = L10n.tr(
                "Kết nối tới nguồn Free-LLM không hợp lệ. Đang dùng danh sách cục bộ.",
                "Blocked non-public Free-LLM endpoint. Using built-in list."
            )
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let redirectBlocker = FreeLLMDirectoryRedirectBlocker()
        let session = URLSession(configuration: config, delegate: redirectBlocker, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")

        let maxBytes = 2 * 1024 * 1024
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: redirectBlocker)
            if let http = response as? HTTPURLResponse {
                if !(200...299).contains(http.statusCode) {
                    freeLLMDirectoryError = L10n.tr(
                        "Không tải được danh mục Free-LLM (HTTP \(http.statusCode)). Đang dùng danh sách cục bộ.",
                        "Could not refresh Free-LLM catalog (HTTP \(http.statusCode)). Using built-in list."
                    )
                    return
                }
                if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                    freeLLMDirectoryError = L10n.tr(
                        "Danh mục Free-LLM vượt giới hạn dung lượng (2 MB). Đang dùng danh sách cục bộ.",
                        "Free-LLM catalog exceeds 2 MiB size limit. Using built-in list."
                    )
                    return
                }
            }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                if data.count >= maxBytes {
                    freeLLMDirectoryError = L10n.tr(
                        "Danh mục Free-LLM vượt giới hạn dung lượng (2 MB). Đang dùng danh sách cục bộ.",
                        "Free-LLM catalog exceeds 2 MiB size limit. Using built-in list."
                    )
                    return
                }
                data.append(byte)
            }
            let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
            guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else {
                freeLLMDirectoryError = L10n.tr(
                    "Kết nối tới nguồn Free-LLM không hợp lệ. Đang dùng danh sách cục bộ.",
                    "Blocked non-public Free-LLM endpoint. Using built-in list."
                )
                return
            }
            guard let snapshot = FreeLLMDirectoryCore.parseDirectoryJSON(data) else {
                freeLLMDirectoryError = L10n.tr(
                    "Dữ liệu danh mục Free-LLM không hợp lệ. Đang dùng danh sách cục bộ.",
                    "Invalid Free-LLM catalog payload. Using built-in list."
                )
                return
            }
            let merged = FreeLLMDirectoryCore.mergedWithBuiltIn(snapshot.providers)
            freeLLMDirectory = merged
            freeLLMUpdatedAt = snapshot.updatedAt
            freeLLMDirectoryError = nil
            cloudBootstrapSourceLabel = "Free-LLM Fallback"

            let persistedSnapshot = FreeLLMDirectorySnapshot(
                updatedAt: snapshot.updatedAt,
                providerCount: merged.count,
                modelCount: snapshot.modelCount,
                providers: merged
            )
            let maxUserDefaultsBytes = 512 * 1024
            if let encoded = try? JSONEncoder().encode(persistedSnapshot) {
                let cacheFileURL = freeLLMDirectoryCacheFileURL
                if encoded.count <= maxUserDefaultsBytes {
                    defaults.set(encoded, forKey: Self.freeLLMDirectoryCacheKey)
                    sessionIOQueue.async {
                        try? FileManager.default.removeItem(at: cacheFileURL)
                    }
                } else {
                    defaults.removeObject(forKey: Self.freeLLMDirectoryCacheKey)
                    sessionIOQueue.async {
                        try? encoded.write(to: cacheFileURL, options: .atomic)
                    }
                }
                defaults.set(Date().timeIntervalSince1970, forKey: Self.freeLLMDirectoryFetchedAtKey)
            }
        } catch {
            freeLLMDirectoryError = L10n.tr(
                "Không thể cập nhật Free-LLM lúc này: \(error.localizedDescription)",
                "Unable to refresh Free-LLM right now: \(error.localizedDescription)"
            )
        }
    }

    @discardableResult
    public func addProfile(fromFreeLLM entry: FreeLLMProviderEntry) -> UUID {
        if entry.id == "kilo-gateway" {
            return ensureBuiltInFreeAIProfile(activate: true)
        }
        if entry.id == "ai-horde" {
            return ensureBuiltInBackupAIHordeProfile(activate: true)
        }
        let isKeyless = entry.requiresNoKeyOrSignup
        let slugPresetID = "freellm_\(entry.id)"
        let defaultModel = entry.defaultModelID
        let filterHint = defaultModel.lowercased().contains(":free") ? ":free" : ""
        let dynamicPreset = AIProviderPreset(
            id: slugPresetID,
            name: entry.name,
            format: .openAICompatible,
            baseURL: entry.baseURL,
            requiresAPIKey: !isKeyless,
            isLocal: false,
            symbol: isKeyless ? "terminal" : "cloud",
            defaultModelFilter: filterHint,
            note: entry.rateLimit
        )
        var profile = AIProviderProfile(preset: dynamicPreset)
        profile.allowKeylessAccess = isKeyless
        if let brand = AIProviderBrand.provider(entry.id) {
            profile.brandID = brand.rawValue
        }
        let sameCount = profiles.filter { $0.presetID == slugPresetID }.count
        if sameCount > 0 {
            profile.name = "\(entry.name) \(sameCount + 1)"
        }
        if !entry.models.isEmpty {
            profile.cachedModels = entry.models.map { AIModelInfo(id: $0, displayName: $0) }
        }
        if !defaultModel.isEmpty {
            profile.selectionMode = .fixed
            profile.fixedModelID = defaultModel
        }
        profiles.append(profile)
        if isKeyless,
           let anonKey = entry.anonymousKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !anonKey.isEmpty {
            KeychainVault.saveString(anonKey, forKey: profile.keychainAccount)
        }
        persistProfiles()
        setActiveProfile(profile.id)
        return profile.id
    }

    @discardableResult
    public func addProfile(preset: AIProviderPreset) -> UUID {
        var profile = AIProviderProfile(preset: preset)
        if preset.id == CloudAccountCore.cloudPresetID {
            profile.baseURL = CloudAccountCore.aiGatewayBaseURL(baseURL: cloudBootstrapBaseURL)
        }
        let sameCount = profiles.filter { $0.presetID == preset.id }.count
        if sameCount > 0 { profile.name = "\(preset.name) \(sameCount + 1)" }
        profiles.append(profile)
        saveCustomHeaderSecrets(from: profile)
        persistProfiles()
        setActiveProfile(profile.id)
        return profile.id
    }

    public func updateProfile(_ updated: AIProviderProfile) {
        guard let idx = profiles.firstIndex(where: { $0.id == updated.id }) else { return }
        saveCustomHeaderSecrets(from: updated)
        guard profiles[idx] != updated else { return }
        profiles[idx] = updated
        persistProfiles()
        if updated.id == activeProfileID {
            ensureActiveSessionMatchesBoundary(for: updated)
        }
    }

    public func deleteProfile(id: UUID) {
        let deletedProfile = self.profile(id: id)
        let previousActive = activeProfile
        let deletedWasActive = (previousActive?.id == id || activeProfileID == id)
        if let profile = deletedProfile {
            KeychainVault.delete(forKey: profile.keychainAccount)
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
        }
        profiles.removeAll { $0.id == id }
        lastRefreshMessage[id] = nil
        persistProfiles()
        if deletedWasActive || !profiles.contains(where: { $0.id == activeProfileID }) {
            let nextProfile = profiles.first
            let prevRef = previousActive ?? deletedProfile
            let prevIsolated = prevRef.map { isProfileBusinessIsolated($0) } ?? false
            let nextIsolated = nextProfile.map { isProfileBusinessIsolated($0) } ?? false
            let prevWS = prevRef?.localWorkspaceID ?? prevRef?.codexWorkspaceID
            let nextWS = nextProfile?.localWorkspaceID ?? nextProfile?.codexWorkspaceID
            let crossesBoundary = (prevIsolated != nextIsolated)
                || (prevIsolated && (prevRef?.id != nextProfile?.id || prevWS != nextWS))
                || ((prevWS != nextWS) && (prevWS != nil || nextWS != nil))
            if deletedWasActive {
                stopGenerating()
            }
            if crossesBoundary {
                clearPromptQueue()
                flushHistoryToDisk()
            }
            if let fallbackID = nextProfile?.id {
                activeProfileID = nil
                setActiveProfile(fallbackID)
            } else {
                activeProfileID = nil
            }
            if crossesBoundary {
                ensureActiveSessionMatchesBoundary()
            }
        }
    }

    public func setActiveProfile(_ id: UUID) {
        guard let next = profiles.first(where: { $0.id == id }) else { return }
        let previous = activeProfile
        var crossedBoundary = false
        if let previous, previous.id != next.id {
            let prevIsolated = isProfileBusinessIsolated(previous)
            let nextIsolated = isProfileBusinessIsolated(next)
            let prevWorkspaceID = previous.localWorkspaceID ?? previous.codexWorkspaceID
            let nextWorkspaceID = next.localWorkspaceID ?? next.codexWorkspaceID
            let crossesWorkspace = (prevWorkspaceID != nextWorkspaceID)
                && (prevWorkspaceID != nil || nextWorkspaceID != nil)
            let crossesIsolationBoundary = (prevIsolated != nextIsolated)
                || (prevIsolated && nextIsolated && (previous.id != next.id || prevWorkspaceID != nextWorkspaceID))
                || crossesWorkspace
            if crossesIsolationBoundary {
                crossedBoundary = true
                stopGenerating()
                clearPromptQueue()
                flushHistoryToDisk()
            }
        }

        activeProfileID = id
        quotaFallbackRecommendation = nil

        if next.format == .chatgptLocalOAuth,
           let acctID = next.localAccountID,
           let wsID = next.localWorkspaceID,
           !wsID.isEmpty,
           localAuth.account(id: acctID)?.selectedWorkspaceID != wsID {
            do {
                _ = try localAuth.switchChatGPTWorkspace(accountID: acctID, toWorkspaceID: wsID)
            } catch {
                localAuth.errorMessage = error.localizedDescription
            }
        }
        if crossedBoundary {
            ensureActiveSessionMatchesBoundary(for: next)
        }
        prewarmActiveProviderConnection()
    }

    public func prewarmActiveProviderConnection() {
        guard let active = activeProfile else { return }
        switch active.format {
        case .chatgptLocalOAuth:
            AIProviderClient.prewarmConnection(baseURLString: "https://chatgpt.com")
        case .githubCopilot:
            let base = active.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            AIProviderClient.prewarmConnection(baseURLString: base.isEmpty ? "https://api.githubcopilot.com" : base)
        case .customPost:
            let endpoint = active.customPostConfig?.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let target = endpoint.isEmpty ? active.baseURL : endpoint
            AIProviderClient.prewarmConnection(baseURLString: target)
        case .appleOnDevice, .codexAccount:
            return
        case .openAICompatible, .openAIResponses, .anthropic, .gemini:
            AIProviderClient.prewarmConnection(baseURLString: active.baseURL)
        }
    }

    public func selectFixedModel(_ modelID: String, for profileID: UUID) {
        guard var profile = self.profile(id: profileID) else { return }
        profile.selectionMode = .fixed
        profile.fixedModelID = modelID
        updateProfile(profile)
    }

    // MARK: - Live Model Discovery (auto-tracks newest releases)

    @discardableResult
    public func refreshModels(for profileID: UUID, announceChanges: Bool = true) async -> Bool {
        guard let profile = self.profile(id: profileID), !refreshingProfileIDs.contains(profileID) else { return false }
        let isLocalManaged = (profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot)
            || profile.presetID == CloudAccountCore.cloudPresetID
            || (profile.localAccountID != nil && apiKey(for: profile).isEmpty)
        let key = apiKey(for: profile)
        if !isLocalManaged && profile.requiresAPIKey && key.isEmpty {
            lastRefreshMessage[profileID] = "Chưa nhập API Key."
            return false
        }

        let discoveryBaseURL: String
        if profile.format == .customPost {
            let trimmedBase = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackEndpoint = profile.customPostConfig?.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            discoveryBaseURL = !trimmedBase.isEmpty && trimmedBase != "https://" ? trimmedBase : fallbackEndpoint
        } else {
            discoveryBaseURL = profile.baseURL
        }

        refreshingProfileIDs.insert(profileID)
        defer { refreshingProfileIDs.remove(profileID) }
        let previousModel = profile.resolvedModelID

        do {
            let models: [AIModelInfo]
            if profile.format == .codexAccount {
                models = try await codexAccount.models(boundHost: profile.codexHostKey, workspaceID: profile.codexWorkspaceID)
            } else if isLocalManaged {
                let auth = try await resolveOutboundAuth(for: profile)
                models = try await AIProviderClient.listModels(
                    format: profile.format,
                    baseURL: discoveryBaseURL,
                    apiKey: auth.apiKey,
                    extraHeaders: auth.extraHeaders
                )
            } else {
                models = try await AIProviderClient.listModels(format: profile.format, baseURL: discoveryBaseURL, apiKey: key)
            }
            guard var latest = self.profile(id: profileID) else { return false }
            if latest.presetID == "builtin_free_ai" && models.isEmpty {
                latest.cachedModels = FreeLLMDirectoryCore.kiloFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
            } else if latest.presetID == "ai_horde_free" && models.isEmpty {
                latest.cachedModels = FreeLLMDirectoryCore.aiHordeFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
            } else {
                latest.cachedModels = models
            }
            latest.lastModelRefresh = Date()
            if latest.format == .codexAccount {
                latest.selectionMode = .fixed
                if !models.contains(where: { $0.id == latest.fixedModelID }) {
                    latest.fixedModelID = codexAccount.preferredModelID ?? models.first?.id ?? ""
                }
            } else if latest.format == .chatgptLocalOAuth || latest.format == .githubCopilot {
                if latest.selectionMode == .fixed && !models.contains(where: { $0.id == latest.fixedModelID }) {
                    latest.fixedModelID = models.first?.id ?? ""
                }
            }
            updateProfile(latest)

            let resolved = latest.resolvedModelID
            let chatCount = AIModelRanker.rankedCandidates(
                from: models,
                presetID: latest.presetID,
                filter: latest.modelFilter,
                format: latest.format
            ).count
            lastRefreshMessage[profileID] = "Đã tải \(models.count) model (\(chatCount) model chat). Đang dùng: \(resolved.isEmpty ? "chưa chọn" : resolved)"

            if announceChanges, latest.selectionMode != .fixed, !previousModel.isEmpty,
               previousModel != resolved, !resolved.isEmpty, profileID == activeProfile?.id,
               hasActiveUserMessages {
                messages.append(AIChatMessage(
                    role: .system,
                    text: "\(latest.name) có model mới hơn: \(resolved) — đã tự động chuyển từ \(previousModel)."
                ))
            }
            return true
        } catch {
            if var latest = self.profile(id: profileID), latest.cachedModels.isEmpty {
                if latest.presetID == "builtin_free_ai" {
                    latest.cachedModels = FreeLLMDirectoryCore.kiloFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
                    updateProfile(latest)
                } else if latest.presetID == "ai_horde_free" {
                    latest.cachedModels = FreeLLMDirectoryCore.aiHordeFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
                    updateProfile(latest)
                }
            }
            lastRefreshMessage[profileID] = "Không tải được danh sách model: \(error.localizedDescription)"
            return false
        }
    }

    /// Called when the agent panel appears; re-fetches the catalogue if it is older than the refresh interval.
    public func refreshStaleModelsIfNeeded() async {
        guard let profile = activeProfile,
              profile.format != .customPost,
              profile.format != .appleOnDevice else { return }
        let isStale = profile.lastModelRefresh.map { Date().timeIntervalSince($0) > Self.modelRefreshInterval } ?? true
        if isStale {
            await refreshModels(for: profile.id)
        }
    }

    // MARK: - Conversation

    public func clearConversation() {
        stopGenerating()
        if let activeID = activeSessionID {
            clearDraft(for: activeID)
            sessions.removeAll { $0.id == activeID }
        }
        enterDraftState()
        persistSessions()
    }

    public func stopGenerating() {
        let previousID = activeGenerationID
        activeGenerationID = UUID()
        AgentBackgroundCoordinator.shared.endJob(id: previousID)
        generationTask?.cancel()
        generationTask = nil
        isThinking = false
        streamState.flushNow()
        let activeStreamID = streamState.activeMessageID
        let liveText = streamState.streamingText
        let liveReasoning = streamState.streamingReasoning
        for idx in messages.indices where messages[idx].isStreaming {
            let existing: String
            if messages[idx].id == activeStreamID && liveText.count >= messages[idx].text.count {
                existing = liveText
            } else {
                existing = messages[idx].text
            }
            if messages[idx].id == activeStreamID && !liveReasoning.isEmpty {
                messages[idx].thinkingText = liveReasoning
            }
            messages[idx].text = (existing.isEmpty ? "" : existing + "\n\n") + "_(Đã dừng)_"
            messages[idx].isStreaming = false
            messages[idx].pendingCodexOperationID = nil
            messages[idx].pendingCodexProfileID = nil
        }
        streamState.finish()
        streamRevision &+= 1
    }

    public func markEditState(messageID: UUID, editID: UUID, newState: AgentProposedEdit.DecisionState) {
        var didMutateMessages = false
        if let mIdx = messages.firstIndex(where: { $0.id == messageID }),
           let eIdx = messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }) {
            messages[mIdx].proposedEdits[eIdx].state = newState
            didMutateMessages = true
        }
        var didMutateSessions = false
        for sIdx in sessions.indices {
            if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageID }),
               let eIdx = sessions[sIdx].messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }) {
                sessions[sIdx].messages[mIdx].proposedEdits[eIdx].state = newState
                didMutateSessions = true
            }
        }
        if didMutateSessions && !didMutateMessages {
            persistSessions()
        }
    }

    public func acceptAllEdits(in messageID: UUID, applyHandler: (AgentProposedEdit) -> Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var editsCopy = messages[mIdx].proposedEdits
        var changed = false
        for eIdx in editsCopy.indices where editsCopy[eIdx].state == .pending {
            let edit = editsCopy[eIdx]
            guard applyHandler(edit) else { continue }
            editsCopy[eIdx].state = .applied
            changed = true
        }
        if changed {
            messages[mIdx].proposedEdits = editsCopy
        }
    }

    public func rejectAllEdits(in messageID: UUID) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var editsCopy = messages[mIdx].proposedEdits
        var changed = false
        for eIdx in editsCopy.indices where editsCopy[eIdx].state == .pending {
            editsCopy[eIdx].state = .rejected
            changed = true
        }
        if changed {
            messages[mIdx].proposedEdits = editsCopy
        }
    }

    public func revertAppliedEdit(messageID: UUID, editID: UUID,
                                  restoreHandler: (AgentProposedEdit) -> Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let eIdx = messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }),
              messages[mIdx].proposedEdits[eIdx].state == .applied else { return }
        guard restoreHandler(messages[mIdx].proposedEdits[eIdx]) else { return }
        messages[mIdx].proposedEdits[eIdx].state = .pending
    }

    public func sendPrompt(
        userPrompt: String,
        workspaceTree: String,
        activeFilePath: String?,
        activeFileContent: String?,
        selectedSnippet: String?,
        lastConsoleOutput: String,
        attachedImages: [AIAttachmentImage] = [],
        diagnosticsSummary: String = "",
        gitDiffSummary: String = "",
        workspaceRootPath: String? = nil,
        projectMemoryContext: String = "",
        includeWorkspaceContext: Bool? = nil,
        existingFileReader: @escaping (String) -> String?
    ) async {
        let cleanPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!cleanPrompt.isEmpty || !attachedImages.isEmpty), !isThinking else { return }

        if let workspaceRootPath { activateProject(workspaceRootPath) }
        let routeIntent: SmartModelRouter.RouteIntent = (activeChatMode == .ask) ? .fastLookupOrCompact : .deepCoding
        let selectedProfile = resolvedProfileForIntent(routeIntent) ?? activeProfile
        ensureActiveSessionMatchesBoundary(for: selectedProfile)
        let userText = cleanPrompt.isEmpty ? "Hãy phân tích hình ảnh đính kèm và đề xuất chỉnh sửa." : cleanPrompt
        _ = ensureActiveSessionForUserMessage(for: selectedProfile, firstUserText: userText)
        messages.append(AIChatMessage(role: .user, text: userText, attachedImages: attachedImages, modeRaw: activeChatMode.rawValue))

        guard let profile = selectedProfile else {
            messages.append(AIChatMessage(
                role: .assistant,
                text: "Chưa có nhà cung cấp AI nào. Bấm vào tên model ở đầu khung Agent > **Cấu hình AI** để thêm OpenAI, Claude, Gemini, DeepSeek, OpenRouter, Ollama, Apple On-Device hoặc endpoint riêng của bạn.",
                isErrorReply: true
            ))
            return
        }
        if currentContextUsage(systemPromptChars: 6000).shouldAutoCompact {
            _ = compactActiveConversation(keepRecent: 6)
        }
        let key = apiKey(for: profile)
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            if !localAuth.hasCredentials(for: profile) {
                messages.append(AIChatMessage(
                    role: .assistant,
                    text: "Tài khoản **\(profile.name)** chưa được đăng nhập trên iPhone. Mở **Cấu hình AI** để đăng nhập trực tiếp (không cần VPS).",
                    isErrorReply: true
                ))
                return
            }
        } else if (profile.requiresAPIKey || profile.presetID == "github_models") && key.isEmpty && !(profile.localAccountID != nil && localAuth.hasCredentials(for: profile)) {
            let msg = profile.presetID == "github_models"
                ? "Cấu hình **GitHub Models (Free)** cần bạn đăng nhập GitHub trong 3012 (menu GitHub) hoặc nhập GitHub PAT vào **Cấu hình AI**."
                : "Cấu hình **\(profile.name)** chưa có API Key. Mở **Cấu hình AI** để nhập key (được lưu an toàn trong iOS Keychain)."
            messages.append(AIChatMessage(role: .assistant, text: msg, isErrorReply: true))
            return
        }

        // Resolve @mentions & /skills cleanly before invoking provider
        var fileSnapshots: [String: String] = [:]
        var missingFiles = Set<String>()
        if let activeFilePath, let activeFileContent { fileSnapshots[activeFilePath] = activeFileContent }
        let snapshotReader: (String) -> String? = { path in
            if let captured = fileSnapshots[path] { return captured }
            if missingFiles.contains(path) { return nil }
            if let content = existingFileReader(path) {
                fileSnapshots[path] = content
                return content
            }
            missingFiles.insert(path)
            return nil
        }
        let activeSkillInstructions = resolveActiveSkills(in: userText)
        let mentionedFilesBlock = resolveMentionedFiles(in: userText, activeFilePath: activeFilePath, existingFileReader: snapshotReader)
        let hasExplicitWorkspaceMention = hasExplicitContextMention(in: userText)
            || !mentionedFilesBlock.isEmpty
            || !activeSkillInstructions.isEmpty

        let isPlainChatMode: Bool
        if activeChatMode == .ask {
            if includeWorkspaceContext == true {
                isPlainChatMode = false
            } else {
                isPlainChatMode = !hasExplicitWorkspaceMention
            }
        } else {
            isPlainChatMode = false
        }

        let allowCodeEdits = (activeChatMode == .agent) || !activeSkillInstructions.isEmpty
        let memoryRootURL = workspaceRootPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let savedMemoryBlock = AIMemoryService.shared.memoryPromptContext(workspaceRoot: isPlainChatMode ? nil : memoryRootURL)
        let workspaceRulesBlock: String = {
            guard !isPlainChatMode, let workspaceRootPath, !workspaceRootPath.isEmpty else { return "" }
            let rootURL = URL(fileURLWithPath: workspaceRootPath, isDirectory: true)
            let rawDocs = WorkspaceRulesLoader.load(from: rootURL, maxTotalChars: 4000)
            let ruleDocs: [WorkspaceRuleDocument] = savedMemoryBlock.isEmpty ? rawDocs : rawDocs.compactMap { doc in
                let stripped = AIMemoryCore.stripManagedRulesBlock(doc.content)
                return stripped.isEmpty ? nil : WorkspaceRuleDocument(fileName: doc.fileName, content: stripped)
            }
            return WorkspaceRulesLoader.mergedPromptBlock(from: ruleDocs)
        }()

        isThinking = true
        let generationID = UUID()
        activeGenerationID = generationID
        let context = PromptContext(
            workspaceTree: workspaceTree,
            activeFilePath: activeFilePath,
            activeFileContent: activeFileContent,
            selectedSnippet: selectedSnippet,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: diagnosticsSummary,
            gitDiffSummary: gitDiffSummary,
            mentionedFilesBlock: mentionedFilesBlock,
            activeSkillInstructions: activeSkillInstructions,
            projectMemoryContext: projectMemoryContext,
            workspaceRulesBlock: workspaceRulesBlock,
            savedMemoryContext: savedMemoryBlock,
            isPlainChatMode: isPlainChatMode,
            allowCodeEdits: allowCodeEdits
        )
        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            await self.runGeneration(
                generationID: generationID,
                profileID: profile.id,
                apiKey: key,
                context: context,
                workspaceRootPath: workspaceRootPath,
                existingFileReader: snapshotReader
            )
        }
        generationTask = task
        await task.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private func hasExplicitContextMention(in prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let ns = lower as NSString
        let tokens = ["@active", "@selection", "@problems", "@terminal", "@git"]
        for tok in tokens {
            let escaped = NSRegularExpression.escapedPattern(for: tok)
            let pattern = "(?:^|\\s)\(escaped)(?=$|[\\s.,!?;:)])"
            if let rx = try? NSRegularExpression(pattern: pattern, options: []),
               rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)) != nil {
                return true
            }
        }
        return false
    }

    public func resolveActiveSkills(in prompt: String) -> String {
        let lower = prompt.lowercased()
        let ns = lower as NSString
        let matched = allSkills.filter { skill in
            let escaped = NSRegularExpression.escapedPattern(for: skill.slashCommand.lowercased())
            let pattern = "(?:^|\\s)\(escaped)(?=$|[\\s.,!?;:)])"
            guard let rx = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
            return rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)) != nil
        }
        guard !matched.isEmpty else { return "" }
        return matched.map { "Skill \($0.slashCommand) (\($0.title)): \($0.instruction)" }.joined(separator: "\n")
    }

    public func resolveMentionedFiles(
        in prompt: String,
        activeFilePath: String?,
        existingFileReader: (String) -> String?
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"@([A-Za-z0-9_\-./]+)"#) else { return "" }
        let ns = prompt as NSString
        let matches = regex.matches(in: prompt, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var sections: [String] = []
        let reserved: Set<String> = ["active", "selection", "problems", "terminal", "git"]

        for m in matches where sections.count < 5 {
            let rawToken = ns.substring(with: m.range(at: 1))
            var token = rawToken.hasPrefix("./") ? String(rawToken.dropFirst(2)) : rawToken
            while let last = token.last, [".", ",", ";", ":", ")", "]", "!", "?"].contains(last) {
                token.removeLast()
            }
            guard !token.isEmpty else { continue }
            let low = token.lowercased()
            if reserved.contains(low) || seen.contains(token) { continue }
            guard !rawToken.hasPrefix("/"), WorkspaceManager.isSafeRelativeSyncPath(token) else { continue }
            if AgentContextSecretGuard.isSensitivePath(token) {
                seen.insert(token)
                sections.append("=== @\(token) ===\n[Skipped automatically by Secret Guard — do not send secret/key/env files to AI models]")
                continue
            }
            if token == activeFilePath { continue }
            seen.insert(token)
            if let body = existingFileReader(token) {
                let clipped = String(body.prefix(4500))
                sections.append("=== @\(token) ===\n\(clipped)")
            }
        }
        return sections.joined(separator: "\n\n")
    }

    // MARK: - Terminal Coding Agent CLI (claude / opencode / ai)
    public func runTerminalAgentCLI(
        cliName: String,
        rawArgs: String,
        cwd: URL,
        workspace: WorkspaceManager,
        lastConsoleOutput: String,
        onPrint: @escaping @MainActor (String) -> Void
    ) async {
        let generationRoot = workspace.rootURL
        let trimmed = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let firstCmd = tokens.first.map { String($0).lowercased() } ?? ""
        let restArg = tokens.count > 1 ? String(tokens[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        if firstCmd == "help" || firstCmd == "--help" || firstCmd == "-h" {
            onPrint("""
            \(cliName) — 3012 On-Device AI Coding CLI (Full Workspace Sandbox Access)
            Usage:
              \(cliName) "<prompt>"        Run AI task reading/writing files directly in current folder
              \(cliName)                   Enter interactive \(cliName) REPL mode
              \(cliName) auth <API_KEY>    Save API key to iOS Keychain (auto-detects Claude/OpenAI/Gemini/OpenRouter/DeepSeek)
              \(cliName) models            List configured AI provider profiles & active model
              \(cliName) model <model_id>  Pin specific model ID (or switch profile by name)
              \(cliName) clear             Reset conversation context
            \n
            """)
            return
        }

        if firstCmd == "clear" || firstCmd == "/clear" {
            clearConversation()
            onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Cleared conversation history.\n")
            return
        }

        if firstCmd == "models" || firstCmd == "/models" {
            if profiles.isEmpty {
                onPrint("No AI profiles configured yet. Run: \(cliName) auth <YOUR_API_KEY>\n")
                return
            }
            onPrint("Configured AI Profiles (active: *):\n")
            for p in profiles {
                let mark = (p.id == activeProfile?.id) ? "*" : " "
                let mod = p.resolvedModelID.isEmpty ? "(auto-latest)" : p.resolvedModelID
                let hasCreds = !p.needsAuthToken
                    || !apiKey(for: p).isEmpty
                    || (p.localAccountID != nil && localAuth.hasCredentials(for: p))
                onPrint("  \(mark) \(p.name) | model: \(mod) | key: \(hasCreds ? "OK" : "MISSING")\n")
            }
            return
        }

        if firstCmd == "model" || firstCmd == "/model" {
            if restArg.isEmpty {
                onPrint("Active: \(activeProfile?.name ?? "None") -> \(modelName)\n")
                return
            }
            if let matchedProfile = profiles.first(where: { $0.name.localizedCaseInsensitiveContains(restArg) || $0.presetID.localizedCaseInsensitiveContains(restArg) }) {
                setActiveProfile(matchedProfile.id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Switched profile to \(matchedProfile.name) (\(modelName)).\n")
            } else if let current = activeProfile {
                selectFixedModel(restArg, for: current.id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Pinned model to \(restArg) on \(current.name).\n")
            } else {
                onPrint("No active profile. Run: \(cliName) auth <YOUR_API_KEY>\n")
            }
            return
        }

        if firstCmd == "auth" || firstCmd == "/key" || firstCmd == "login" {
            guard !restArg.isEmpty else {
                onPrint("Usage: \(cliName) auth <YOUR_API_KEY>\n")
                return
            }
            var targetID = activeProfile?.id
            if targetID == nil {
                let detectedPresetID: String = {
                    if restArg.hasPrefix("sk-ant-") { return "anthropic" }
                    if restArg.hasPrefix("AIza") { return "gemini" }
                    if restArg.hasPrefix("sk-or-") { return "openrouter" }
                    if restArg.hasPrefix("gsk_") { return "groq" }
                    if cliName == "claude" { return "anthropic" }
                    return "openai"
                }()
                if let preset = AIProviderPreset.preset(id: detectedPresetID) {
                    targetID = addProfile(preset: preset)
                }
            }
            if let id = targetID, let p = profile(id: id) {
                setAPIKey(restArg, for: id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Saved API key securely in iOS Keychain for \(p.name).\n")
                let ok = await refreshModels(for: id, announceChanges: false)
                if ok {
                    onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Active model ready: \(modelName)\n")
                }
            }
            return
        }

        let promptText = stripSurroundingQuotes(trimmed)
        guard !promptText.isEmpty else { return }
        guard !isThinking else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Agent is already generating a response. Stop it first before starting another CLI request.\n")
            return
        }
        if activeProfile?.format == .codexAccount {
            onPrint("ChatGPT/Codex account: mở AI Chat để gửi yêu cầu và duyệt diff. Terminal Agent dùng cấu hình API riêng.\n")
            return
        }

        let relCWD = workspace.relativePath(for: cwd)
        let displayDir = (WorkspaceManager.canonicalPath(cwd) == WorkspaceManager.canonicalPath(workspace.rootURL)) ? "." : relCWD
        onPrint("\u{001B}[36m[SCAN]\u{001B}[0m Reading files in \(displayDir) (Full Sandbox Access)...\n")

        let (scannedTree, scannedSnapshot) = collectDirectoryContext(cwd: cwd, workspace: workspace)

        guard var active = activeProfile, isProfileReadyForRequest(active) else {
            await offlineSynthesizeCLIResponse(cliName: cliName, prompt: promptText, cwd: cwd, workspace: workspace, scannedTree: scannedTree, onPrint: onPrint)
            return
        }

        var hydratedActive = hydratedProfile(active)
        let cliAuth: (apiKey: String, extraHeaders: [String: String])
        do {
            cliAuth = try await resolveOutboundAuth(for: hydratedActive)
        } catch {
            onPrint("\u{001B}[31m[\(cliName.uppercased()) AUTH]\u{001B}[0m \(error.localizedDescription)\n")
            return
        }
        var model = hydratedActive.resolvedModelID
        if model.isEmpty && hydratedActive.format != .customPost {
            _ = await refreshModels(for: hydratedActive.id, announceChanges: false)
            if let refreshed = profile(id: hydratedActive.id) {
                active = hydratedProfile(refreshed)
                hydratedActive = active
                model = active.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydratedActive.format == .customPost) && (hydratedActive.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Could not resolve model ID. Switching to built-in offline scaffolder...\n")
            await offlineSynthesizeCLIResponse(cliName: cliName, prompt: promptText, cwd: cwd, workspace: workspace, scannedTree: scannedTree, onPrint: onPrint)
            return
        }
        guard !isThinking else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Another agent request started while preparing models. Please try again.\n")
            return
        }

        let displayModel = model.isEmpty ? "custom-post" : model
        onPrint("\u{001B}[1;35m[\(cliName.uppercased()) • \(displayModel)]\u{001B}[0m Thinking & editing files...\n")
        activateProject(WorkspaceManager.canonicalPath(workspace.rootURL))
        ensureActiveSessionMatchesBoundary(for: hydratedActive)
        let cliUserText = "[\(cliName) CLI @ \(displayDir)] \(promptText)"
        _ = ensureActiveSessionForUserMessage(for: hydratedActive, firstUserText: cliUserText)
        messages.append(AIChatMessage(role: .user, text: cliUserText))

        let cliSavedMemoryBlock = AIMemoryService.shared.memoryPromptContext(workspaceRoot: workspace.rootURL)
        let cliRawRuleDocs = WorkspaceRulesLoader.load(from: workspace.rootURL, maxTotalChars: 3000)
        let cliRuleDocs: [WorkspaceRuleDocument] = cliSavedMemoryBlock.isEmpty ? cliRawRuleDocs : cliRawRuleDocs.compactMap { doc in
            let stripped = AIMemoryCore.stripManagedRulesBlock(doc.content)
            return stripped.isEmpty ? nil : WorkspaceRuleDocument(fileName: doc.fileName, content: stripped)
        }
        let cliRulesBlock = WorkspaceRulesLoader.mergedPromptBlock(from: cliRuleDocs)
        let activeTabInfo: (relPath: String?, contentAppend: String) = {
            guard let tab = workspace.activeTab else { return (nil, "") }
            let rel = workspace.relativePath(for: tab.fileURL)
            let logicalRel = Self.logicalRelativePath(of: tab.fileURL, under: workspace.rootURL)
            let tabCanon = WorkspaceManager.canonicalPath(tab.fileURL)
            if AgentContextSecretGuard.isSensitivePath(rel)
                || (logicalRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false)
                || AgentContextSecretGuard.isSensitivePath(tabCanon)
                || (logicalRel.map { WorkspaceManager.hasSymlinkInRelativeChain($0, under: workspace.rootURL) } ?? false)
                || tab.isReadOnlyLargeFile {
                return (rel, "")
            }
            return (rel, "\n--- ACTIVE TAB ---\n\(String(tab.content.prefix(12_000)))")
        }()
        let cliContext = PromptContext(
            workspaceTree: scannedTree,
            activeFilePath: activeTabInfo.relPath,
            activeFileContent: scannedSnapshot + activeTabInfo.contentAppend,
            selectedSnippet: nil,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: "",
            gitDiffSummary: "",
            mentionedFilesBlock: "",
            activeSkillInstructions: resolveActiveSkills(in: promptText),
            workspaceRulesBlock: cliRulesBlock,
            savedMemoryContext: cliSavedMemoryBlock
        )
        let systemPrompt = hydratedActive.format == .appleOnDevice
            ? buildCompactSystemPrompt(cliContext)
            : buildSystemPrompt(cliContext)

        let finalProfile = hydratedActive
        let finalModel = model
        let generationID = UUID()
        activeGenerationID = generationID
        isThinking = true
        AgentBackgroundCoordinator.shared.beginJob(id: generationID, label: "Terminal CLI Agent")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: generationID)
        }

        let cliTask = Task { [weak self] () -> Void in
            guard let self else { return }
            let stream = AIProviderClient.streamChat(
                format: finalProfile.format,
                baseURL: finalProfile.baseURL,
                apiKey: cliAuth.apiKey,
                model: finalModel,
                systemPrompt: systemPrompt,
                history: [AIChatTurn(role: .user, text: promptText)],
                temperature: finalProfile.useCustomTemperature ? finalProfile.temperature : nil,
                maxOutputTokens: finalProfile.maxOutputTokens,
                customConfig: finalProfile.customPostConfig,
                extraHeaders: cliAuth.extraHeaders,
                enablePromptCaching: finalProfile.enablePromptCaching,
                reasoningEffort: self.reasoningEffort,
                quotaAccountKey: AIQuotaTrackerService.shared.accountKey(for: finalProfile)
            )

            var accumulated = ""
            do {
                for try await chunk in stream {
                    guard self.activeGenerationID == generationID else { return }
                    accumulated += chunk
                    onPrint(chunk)
                }
                guard self.activeGenerationID == generationID else { return }
                guard workspace.rootURL == generationRoot else {
                    onPrint("\n[3012] Workspace changed; skipped applying the response.\n")
                    return
                }
                let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
                let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
                let (cleaned, rawEdits) = Self.extractFileEdits(from: accumulated) { rel in
                    let resolvedRel = self.resolveWorkspaceRelativePath(rel, cwd: cwd, workspace: workspace)
                    guard WorkspaceManager.isSafeRelativeSyncPath(resolvedRel),
                          !WorkspaceManager.hasSymlinkInRelativeChain(resolvedRel, under: workspace.rootURL),
                          !AgentContextSecretGuard.isSensitivePath(resolvedRel) else { return nil }
                    let targetURL = workspace.rootURL.appendingPathComponent(resolvedRel)
                    let targetCanon = WorkspaceManager.canonicalPath(targetURL)
                    guard targetCanon.hasPrefix(rootPrefix) else { return nil }
                    let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
                    guard !AgentContextSecretGuard.isSensitivePath(canonicalRel),
                          !AgentContextSecretGuard.isSensitivePath(targetCanon) else { return nil }
                    return TextFileTransaction.readSnapshot(at: targetURL, maxBytes: 256 * 1024)
                }

                var finalEdits = rawEdits
                if !finalEdits.isEmpty {
                    onPrint("\n")
                    for idx in finalEdits.indices {
                        let finalRel = self.resolveWorkspaceRelativePath(finalEdits[idx].relativePath, cwd: cwd, workspace: workspace)
                        let safeTargetURL = try? ProjectFileAccess.target(finalRel, root: workspace.rootURL)
                        let targetCanon = safeTargetURL.map { WorkspaceManager.canonicalPath($0) }
                        let canonicalRel = targetCanon.flatMap { $0.hasPrefix(rootPrefix) ? String($0.dropFirst(rootPrefix.count)) : nil }
                        guard WorkspaceManager.isSafeRelativeSyncPath(finalRel),
                              !WorkspaceManager.hasSymlinkInRelativeChain(finalRel, under: workspace.rootURL),
                              !AgentContextSecretGuard.isSensitivePath(finalRel),
                              let targetCanon,
                              let canonicalRel,
                              !AgentContextSecretGuard.isSensitivePath(canonicalRel),
                              !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                            finalEdits[idx].state = .rejected
                            onPrint("\u{001B}[31m[SKIP]\u{001B}[0m Unsafe or sensitive path rejected: \(finalEdits[idx].relativePath)\n")
                            continue
                        }
                        var resolvedEdit = AgentProposedEdit(
                            relativePath: finalRel,
                            oldContent: finalEdits[idx].previousContent,
                            newContent: finalEdits[idx].newContent
                        )
                        resolvedEdit.workspacePath = rootCanon
                        resolvedEdit.state = .pending
                        finalEdits[idx] = resolvedEdit
                        if workspace.isApplyingAgentCheckpoint {
                            onPrint("\u{001B}[33m[PENDING]\u{001B}[0m Checkpoint busy; kept \(finalRel) pending.\n")
                            continue
                        }
                        guard workspace.applyProposedAgentEdit(resolvedEdit) else {
                            onPrint("[3012] Could not save \(finalRel); kept the proposal pending.\n")
                            continue
                        }
                        resolvedEdit.state = .applied
                        finalEdits[idx] = resolvedEdit
                        let lines = finalEdits[idx].newContent.components(separatedBy: "\n").count
                        onPrint("\u{001B}[1;32m[WRITE]\u{001B}[0m \(finalRel) (\(lines) lines) -> opened in Editor.\n")
                    }
                } else {
                    onPrint("\n")
                }
                guard self.currentProjectPath == rootCanon else { return }
                self.ensureActiveSessionMatchesBoundary(for: finalProfile)
                self.messages.append(AIChatMessage(role: .assistant, text: cleaned.isEmpty ? accumulated : cleaned, proposedEdits: finalEdits, modelLabel: finalModel))
                self.recordTokenTelemetry(
                    projectPath: workspace.rootURL.path,
                    providerName: finalProfile.name,
                    modelID: displayModel,
                    promptText: systemPrompt + "\n" + promptText,
                    outputText: accumulated,
                    profileID: finalProfile.id
                )
                self.persistSessions()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    onPrint("\n\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Stopped.\n")
                } else {
                    onPrint("\n\u{001B}[31m[\(cliName.uppercased()) ERROR]\u{001B}[0m \(error.localizedDescription)\n")
                }
            }
        }
        generationTask = cliTask
        await cliTask.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private static func logicalRelativePath(of url: URL, under root: URL) -> String? {
        func normalizePrivatePrefix(_ raw: String) -> String {
            var p = raw
            if p.hasPrefix("/private/var/") || p.hasPrefix("/private/tmp/") {
                p = String(p.dropFirst("/private".count))
            }
            while p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            return p
        }
        let rootPath = normalizePrivatePrefix(root.standardizedFileURL.path)
        let targetPath = normalizePrivatePrefix(url.standardizedFileURL.path)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard targetPath.hasPrefix(prefix) else { return nil }
        let rel = String(targetPath.dropFirst(prefix.count))
        return rel.isEmpty ? nil : rel
    }

    private func collectDirectoryContext(cwd: URL, workspace: WorkspaceManager) -> (tree: String, contents: String) {
        let tree = workspace.workspaceSummaryTree()
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        var urls: [URL] = []
        if let items = try? FileManager.default.contentsOfDirectory(
            at: cwd,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for u in items {
                let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if vals?.isSymbolicLink == true { continue }
                if vals?.isDirectory != true { urls.append(u) }
            }
        }
        if urls.count < 8 {
            for u in workspace.flattenFiles(in: workspace.fileTree) where !urls.contains(u) {
                urls.append(u)
            }
        }
        var budget = 22_000
        var blocks: [String] = []
        for url in urls.prefix(12) {
            guard let logicalRel = Self.logicalRelativePath(of: url, under: workspace.rootURL),
                  !WorkspaceManager.hasSymlinkInRelativeChain(logicalRel, under: workspace.rootURL) else {
                continue
            }
            let targetCanon = WorkspaceManager.canonicalPath(url)
            guard targetCanon.hasPrefix(rootPrefix) else { continue }
            let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
            if AgentContextSecretGuard.isSensitivePath(logicalRel)
                || AgentContextSecretGuard.isSensitivePath(canonicalRel)
                || AgentContextSecretGuard.isSensitivePath(targetCanon) {
                continue
            }
            guard budget > 0,
                  let text = TextFileTransaction.readSnapshot(at: url, maxBytes: 64 * 1024),
                  !text.isEmpty else { continue }
            let clipped = String(text.prefix(min(budget, 4_000)))
            budget -= clipped.count
            blocks.append("=== FILE: \(canonicalRel) ===\n\(clipped)")
        }
        return (tree, blocks.joined(separator: "\n\n"))
    }

    private func resolveWorkspaceRelativePath(_ rawPath: String, cwd: URL, workspace: WorkspaceManager) -> String {
        let cleaned = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if WorkspaceManager.canonicalPath(cwd) == WorkspaceManager.canonicalPath(workspace.rootURL) {
            return cleaned
        }
        let relCWD = workspace.relativePath(for: cwd)
        let rootCandidate = workspace.rootURL.appendingPathComponent(cleaned)
        if cleaned.hasPrefix(relCWD + "/") || FileManager.default.fileExists(atPath: rootCandidate.path) {
            return cleaned
        }
        return "\(relCWD)/\(cleaned)"
    }

    private func stripSurroundingQuotes(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    private func offlineSynthesizeCLIResponse(
        cliName: String,
        prompt: String,
        cwd: URL,
        workspace: WorkspaceManager,
        scannedTree: String,
        onPrint: @escaping @MainActor (String) -> Void
    ) async {
        let lower = prompt.lowercased()
        let explicitFile = extractFilename(from: prompt)
        onPrint("\u{001B}[1;33m[\(cliName.uppercased()) LOCAL]\u{001B}[0m Running offline workspace assistant (no API key required)...\n")

        if let fileName = explicitFile {
            let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
            let codeBody: String = {
                switch ext {
                case "html", "htm":
                    return "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"UTF-8\" />\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\" />\n  <title>\(fileName)</title>\n</head>\n<body>\n  <h1>Generated by 3012 \(cliName) CLI</h1>\n  <p>Prompt: \(prompt)</p>\n</body>\n</html>\n"
                case "js", "mjs":
                    if lower.contains("bot") || lower.contains("telegram") {
                        return "const token = process.env.TELEGRAM_BOT_TOKEN || '';\nconst bot = new TelegramBot(token);\nbot.onCommand('start', async (msg) => {\n  await bot.sendMessage(msg.chat.id, 'Hello from 3012 \(cliName) CLI!');\n});\nbot.startPolling(1200);\n"
                    }
                    return "// Generated by 3012 \(cliName) CLI\nconsole.log('Running \(fileName) on 3012!');\n"
                case "py":
                    return "# Generated by 3012 \(cliName) CLI\ndef main():\n    print(\"Hello from \(fileName)!\")\n\nif __name__ == \"__main__\":\n    main()\n"
                case "cpp", "cc":
                    return "#include <iostream>\nusing namespace std;\nint main() {\n    cout << \"Hello from \(fileName)!\" << endl;\n    return 0;\n}\n"
                case "c":
                    return "#include <stdio.h>\nint main(void) {\n    printf(\"Hello from \(fileName)!\\n\");\n    return 0;\n}\n"
                default:
                    return "// \(fileName) — generated by 3012 \(cliName) CLI\n// Task: \(prompt)\n"
                }
            }()
            let finalRel = resolveWorkspaceRelativePath(fileName, cwd: cwd, workspace: workspace)
            let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
            let targetURL = workspace.rootURL.appendingPathComponent(finalRel)
            let targetCanon = WorkspaceManager.canonicalPath(targetURL)
            let canonicalRel = targetCanon.hasPrefix(rootPrefix) ? String(targetCanon.dropFirst(rootPrefix.count)) : nil
            guard WorkspaceManager.isSafeRelativeSyncPath(finalRel),
                  !WorkspaceManager.hasSymlinkInRelativeChain(finalRel, under: workspace.rootURL),
                  !AgentContextSecretGuard.isSensitivePath(finalRel),
                  let canonicalRel,
                  !AgentContextSecretGuard.isSensitivePath(canonicalRel),
                  !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                onPrint("\u{001B}[31m[SKIP]\u{001B}[0m Unsafe or sensitive path rejected: \(finalRel)\n")
                onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
                return
            }
            guard !FileManager.default.fileExists(atPath: targetURL.path) else {
                onPrint("\u{001B}[33m[\(cliName.uppercased()) LOCAL]\u{001B}[0m Refused to overwrite existing file '\(finalRel)' in offline mode. Configure an AI provider to edit existing files safely.\n")
                onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
                return
            }
            guard workspace.applyAgentFileEdit(relativePath: finalRel, newContent: codeBody) else {
                onPrint("[3012] Could not save \(finalRel).\n")
                return
            }
            onPrint("\u{001B}[1;32m[WRITE]\u{001B}[0m Created \(finalRel) and opened it in 3012 Editor.\n")
        } else {
            onPrint("Workspace files scanned:\n\(scannedTree)\n")
        }
        onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
    }

    private func extractFilename(from text: String) -> String? {
        let pattern = #"\b([A-Za-z0-9_\-./]+\.(?:html|htm|css|js|ts|py|c|cpp|h|hpp|swift|json|md|txt|sh|xm|x|lua|go|rs))\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    // MARK: - Generation Pipeline

    private struct PromptContext {
        let workspaceTree: String
        let activeFilePath: String?
        let activeFileContent: String?
        let selectedSnippet: String?
        let lastConsoleOutput: String
        let diagnosticsSummary: String
        let gitDiffSummary: String
        let mentionedFilesBlock: String
        let activeSkillInstructions: String
        var projectMemoryContext: String = ""
        var workspaceRulesBlock: String = ""
        var savedMemoryContext: String = ""
        var isPlainChatMode: Bool = false
        var allowCodeEdits: Bool = true
    }

    private func runGeneration(
        generationID: UUID,
        profileID: UUID,
        apiKey: String,
        context: PromptContext,
        workspaceRootPath: String?,
        existingFileReader: @escaping (String) -> String?
    ) async {
        guard let rawProfile = self.profile(id: profileID), self.activeGenerationID == generationID else { return }
        AgentBackgroundCoordinator.shared.beginJob(id: generationID, label: "AI Chat")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: generationID)
        }

        var profile = hydratedProfile(rawProfile)
        let initialModel = profile.resolvedModelID
        let initialDisplayModel = initialModel.isEmpty
            ? (profile.format == .customPost ? "custom-post" : profile.name)
            : initialModel
        let currentMode = activeChatMode

        var placeholder = AIChatMessage(
            role: .assistant,
            text: "",
            isStreaming: true,
            modelLabel: initialDisplayModel,
            modeRaw: currentMode.rawValue
        )
        placeholder.providerBrandID = profile.chatBrand?.rawValue
        placeholder.providerLabel = profile.name
        placeholder.workspacePath = workspaceRootPath
        if profile.format == .codexAccount {
            placeholder.pendingCodexOperationID = placeholder.id
            placeholder.pendingCodexProfileID = profile.id
        }
        messages.append(placeholder)
        let messageID = placeholder.id
        streamState.begin(messageID: messageID)
        streamState.setStatus(L10n.tr("Đang kết nối…", "Connecting…"))
        streamRevision &+= 1
        defer {
            if self.activeGenerationID == generationID && self.streamState.activeMessageID == messageID {
                self.streamState.finish()
            }
        }

        var model = initialModel
        if model.isEmpty && profile.format != .customPost {
            streamState.setStatus(L10n.tr("Đang tải danh sách model…", "Loading models…"))
            await refreshModels(for: profileID, announceChanges: false)
            guard self.activeGenerationID == generationID else { return }
            if let refreshed = self.profile(id: profileID) {
                profile = hydratedProfile(refreshed)
                model = profile.resolvedModelID
            }
            streamState.setStatus(L10n.tr("Đang kết nối…", "Connecting…"))
        }
        guard self.activeGenerationID == generationID else { return }
        let allowsEmptyModel = (profile.format == .customPost) && (profile.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            let detail = lastRefreshMessage[profileID].map { "\n\n\($0)" } ?? ""
            updateMessage(messageID) {
                $0.text = "Chưa xác định được model cho **\(profile.name)**. Mở **Cấu hình AI** để làm mới danh sách model hoặc nhập tay model ID.\(detail)"
                $0.isErrorReply = true
                $0.isStreaming = false
                $0.pendingCodexOperationID = nil
                $0.pendingCodexProfileID = nil
            }
            streamState.finish()
            streamRevision &+= 1
            return
        }

        let displayModel = model.isEmpty ? "custom-post" : model
        if displayModel != initialDisplayModel {
            updateMessage(messageID) {
                $0.modelLabel = displayModel
            }
        }

        let systemPrompt = profile.format == .appleOnDevice
            ? buildCompactSystemPrompt(context)
            : buildSystemPrompt(context)
        let history = buildHistory()

        var accumulated = ""
        var accumulatedThinking = ""
        var thinkingStartDate: Date? = nil
        var thinkingDurationSec: Double? = nil
        var reportedInputTokens: Int? = nil
        var reportedOutputTokens: Int? = nil
        var lastCheckpointAt = CFAbsoluteTimeGetCurrent()

        do {
            if profile.format == .codexAccount {
                let codexStream = codexAccount.stream(profile: profile, system: systemPrompt, history: history, operation: messageID)
                var reasoningParser = AgentReasoningParser()
                for try await chunk in codexStream {
                    guard self.activeGenerationID == generationID else { return }
                    let parsed = reasoningParser.ingest(chunk)
                    if !parsed.thinkingText.isEmpty {
                        if thinkingStartDate == nil {
                            thinkingStartDate = Date()
                            if accumulated.isEmpty {
                                streamState.setStatus(L10n.tr("Đang suy luận…", "Thinking…"))
                            }
                        }
                        accumulatedThinking += parsed.thinkingText
                    }
                    if !parsed.visibleText.isEmpty {
                        if let start = thinkingStartDate, thinkingDurationSec == nil {
                            thinkingDurationSec = max(0.1, Date().timeIntervalSince(start))
                        }
                        accumulated += parsed.visibleText
                    }
                    if !parsed.visibleText.isEmpty || !parsed.thinkingText.isEmpty {
                        streamState.appendBuffered(text: parsed.visibleText, reasoning: parsed.thinkingText)
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastCheckpointAt >= 2.5 {
                        let liveThinking = accumulatedThinking.isEmpty ? nil : accumulatedThinking
                        let liveDur = thinkingDurationSec ?? thinkingStartDate.map { max(0.1, Date().timeIntervalSince($0)) }
                        updateMessage(messageID) {
                            $0.text = accumulated
                            $0.thinkingText = liveThinking
                            $0.thinkingDurationSec = liveDur
                        }
                        lastCheckpointAt = now
                    }
                }
                let tail = reasoningParser.flush()
                accumulatedThinking += tail.thinkingText
                accumulated += tail.visibleText
                if !tail.visibleText.isEmpty || !tail.thinkingText.isEmpty {
                    streamState.appendBuffered(text: tail.visibleText, reasoning: tail.thinkingText)
                }
            } else {
                let outboundAuth: (apiKey: String, extraHeaders: [String: String])
                if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot || profile.presetID == CloudAccountCore.cloudPresetID || (profile.localAccountID != nil && apiKey.isEmpty) {
                    do {
                        outboundAuth = try await resolveOutboundAuth(for: profile)
                    } catch {
                        guard self.activeGenerationID == generationID else { return }
                        updateMessage(messageID) {
                            $0.text = error.localizedDescription
                            $0.isErrorReply = true
                            $0.isStreaming = false
                        }
                        evaluateQuotaFallback(
                            errorText: quotaErrorContext(for: error, fallbackText: error.localizedDescription),
                            for: profile
                        )
                        streamState.finish()
                        streamRevision &+= 1
                        return
                    }
                } else {
                    outboundAuth = (apiKey, [:])
                }
                guard self.activeGenerationID == generationID, !Task.isCancelled else { return }
                let eventStream = AIProviderClient.streamAgentEvents(
                    profile: profile,
                    apiKey: outboundAuth.apiKey,
                    systemPrompt: systemPrompt,
                    history: history,
                    tools: [],
                    extraHeaders: outboundAuth.extraHeaders,
                    reasoningEffort: self.reasoningEffort
                )
                for try await event in eventStream {
                    guard self.activeGenerationID == generationID else { return }
                    switch event {
                    case .thinking(let t):
                        if thinkingStartDate == nil {
                            thinkingStartDate = Date()
                            if accumulated.isEmpty {
                                streamState.setStatus(L10n.tr("Đang suy luận…", "Thinking…"))
                            }
                        }
                        accumulatedThinking += t
                        streamState.appendBuffered(text: "", reasoning: t)
                    case .text(let s):
                        if let start = thinkingStartDate, thinkingDurationSec == nil {
                            thinkingDurationSec = max(0.1, Date().timeIntervalSince(start))
                        }
                        accumulated += s
                        streamState.appendBuffered(text: s, reasoning: "")
                    case .usage(let inTok, let outTok):
                        if inTok > 0 { reportedInputTokens = inTok }
                        if outTok > 0 { reportedOutputTokens = outTok }
                    case .toolCall, .reasoningSignature:
                        break
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastCheckpointAt >= 2.5 {
                        let liveThinking = accumulatedThinking.isEmpty ? nil : accumulatedThinking
                        let liveDur = thinkingDurationSec ?? thinkingStartDate.map { max(0.1, Date().timeIntervalSince($0)) }
                        updateMessage(messageID) {
                            $0.text = accumulated
                            $0.thinkingText = liveThinking
                            $0.thinkingDurationSec = liveDur
                        }
                        lastCheckpointAt = now
                    }
                }
            }
            guard self.activeGenerationID == generationID else { return }
            if Task.isCancelled {
                finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
            } else {
                let (cleaned, parsedEdits) = Self.extractFileEdits(from: accumulated, existingFileReader: existingFileReader)
                let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                    var edit = parsed
                    edit.workspacePath = workspaceRootPath
                    return edit
                }
                let extractedPlan = (currentMode == .plan || cleaned.contains("<execution_plan"))
                    ? AgentPlanParser.extract(from: cleaned)
                    : nil
                let withoutPlanTag = extractedPlan != nil ? AgentPlanParser.stripPlanTags(from: cleaned) : cleaned
                let testProposal = AgentTestProposal.extract(from: withoutPlanTag)
                let finalThinking = accumulatedThinking.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalDur = thinkingDurationSec ?? thinkingStartDate.map { max(0.1, Date().timeIntervalSince($0)) }
                updateMessage(messageID) {
                    $0.text = testProposal.text.isEmpty
                        ? (extractedPlan != nil ? L10n.tr("Đã lập kế hoạch bên dưới — bấm duyệt để chạy.", "Execution plan ready below — approve to run.") : "(Xem đề xuất bên dưới / Review proposals below.)")
                        : testProposal.text
                    $0.proposedTestCommand = testProposal.command
                    $0.proposedEdits = edits
                    $0.thinkingText = finalThinking.isEmpty ? nil : finalThinking
                    $0.thinkingDurationSec = finalThinking.isEmpty ? nil : finalDur
                    $0.executionPlan = extractedPlan
                    $0.isStreaming = false
                    $0.pendingCodexOperationID = nil
                    $0.pendingCodexProfileID = nil
                }
                streamState.finish()
                let historyPromptText = history.map(\.text).joined(separator: "\n")
                recordTokenTelemetry(
                    projectPath: workspaceRootPath,
                    providerName: profile.name,
                    modelID: displayModel,
                    promptText: systemPrompt + "\n" + historyPromptText,
                    outputText: accumulated.isEmpty ? finalThinking : accumulated,
                    exactInputTokens: reportedInputTokens,
                    exactOutputTokens: reportedOutputTokens,
                    profileID: profile.id
                )
                let completedPreview = testProposal.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let notifyBody = completedPreview.isEmpty
                    ? L10n.tr("Phản hồi đã hoàn tất.", "Response is ready.")
                    : String(completedPreview.prefix(120))
                AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                    title: displayModel,
                    body: notifyBody
                )
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
            }
        } catch {
            guard self.activeGenerationID == generationID else { return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
            } else if enableAutoFallback && accumulated.isEmpty && profile.format != .codexAccount
                        && !isProfileBusinessIsolated(profile) &&
                        AIFallbackPolicy.shouldFallback(
                            statusCode: (error as? AIProviderError)?.statusCode,
                            errorMessage: error.localizedDescription
                        ) {
                let primaryError = error
                let primaryErrorText = friendlyErrorText(primaryError, profile: profile, model: model)
                let backups = AIFallbackPolicy.fallbackCandidates(
                    excluding: profile.id,
                    available: profiles.map { (id: $0.id, isEligible: isProfileReadyForRequest($0) && !isProfileBusinessIsolated($0)) }
                )
                let fallbackCandidates = Array(backups.prefix(3))
                var failedFallbackIDs: Set<UUID> = []
                var fallbackSucceeded = false
                var handledTerminalFallbackFailure = false

                for (backupIdx, backupID) in fallbackCandidates.enumerated() {
                    guard self.activeGenerationID == generationID else { return }
                    if Task.isCancelled {
                        finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
                        return
                    }
                    let credsResult = await resolveOutboundCredentials(for: backupID)
                    guard self.activeGenerationID == generationID else { return }
                    if Task.isCancelled {
                        finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
                        return
                    }
                    guard case .success(let backupCreds) = credsResult,
                          backupCreds.profile.format != .codexAccount,
                          !isProfileBusinessIsolated(backupCreds.profile) else {
                        failedFallbackIDs.insert(backupID)
                        continue
                    }

                    let backupProfile = backupCreds.profile
                    let backupModel = backupCreds.model
                    let liveBanner = "_[Auto-Fallback] → **\(backupProfile.name)** (`\(backupModel)`)_\n\n"
                    updateMessage(messageID) {
                        $0.modelLabel = backupModel
                        $0.providerLabel = "\(backupProfile.name) (Fallback)"
                        $0.providerBrandID = backupProfile.chatBrand?.rawValue
                        $0.text = "_[Auto-Fallback] \(profile.name) chạm giới hạn — tự chuyển sang **\(backupProfile.name)** (`\(backupModel)`)..._\n\n"
                    }
                    streamState.begin(messageID: messageID)
                    streamState.appendBuffered(text: liveBanner, reasoning: "")

                    var fallbackAccumulated = ""
                    var fallbackThinking = ""
                    var fbThinkingStart: Date? = nil
                    var fbThinkingDuration: Double? = nil
                    var fbInputTokens: Int? = nil
                    var fbOutputTokens: Int? = nil
                    var fbCheckpointAt = CFAbsoluteTimeGetCurrent()

                    do {
                        let fallbackEvents = AIProviderClient.streamAgentEvents(
                            profile: backupProfile,
                            apiKey: backupCreds.apiKey,
                            systemPrompt: systemPrompt,
                            history: history,
                            tools: [],
                            extraHeaders: backupCreds.extraHeaders,
                            reasoningEffort: self.reasoningEffort
                        )
                        for try await event in fallbackEvents {
                            guard self.activeGenerationID == generationID else { return }
                            if Task.isCancelled {
                                finishStopped(messageID, accumulated: fallbackAccumulated, reasoning: fallbackThinking)
                                return
                            }
                            switch event {
                            case .thinking(let t):
                                if fbThinkingStart == nil {
                                    fbThinkingStart = Date()
                                    if fallbackAccumulated.isEmpty {
                                        streamState.setStatus(L10n.tr("Đang suy luận…", "Thinking…"))
                                    }
                                }
                                fallbackThinking += t
                                streamState.appendBuffered(text: "", reasoning: t)
                            case .text(let s):
                                if let start = fbThinkingStart, fbThinkingDuration == nil {
                                    fbThinkingDuration = max(0.1, Date().timeIntervalSince(start))
                                }
                                fallbackAccumulated += s
                                streamState.appendBuffered(text: s, reasoning: "")
                            case .usage(let inTok, let outTok):
                                if inTok > 0 { fbInputTokens = inTok }
                                if outTok > 0 { fbOutputTokens = outTok }
                            case .toolCall, .reasoningSignature:
                                break
                            }
                            let now = CFAbsoluteTimeGetCurrent()
                            if now - fbCheckpointAt >= 2.5 {
                                let liveThinking = fallbackThinking.isEmpty ? nil : fallbackThinking
                                let liveDur = fbThinkingDuration ?? fbThinkingStart.map { max(0.1, Date().timeIntervalSince($0)) }
                                updateMessage(messageID) {
                                    $0.text = liveBanner + fallbackAccumulated
                                    $0.thinkingText = liveThinking
                                    $0.thinkingDurationSec = liveDur
                                }
                                fbCheckpointAt = now
                            }
                        }
                        guard self.activeGenerationID == generationID else { return }
                        if Task.isCancelled {
                            finishStopped(messageID, accumulated: fallbackAccumulated, reasoning: fallbackThinking)
                            return
                        }
                        let (cleaned, parsedEdits) = Self.extractFileEdits(from: fallbackAccumulated, existingFileReader: existingFileReader)
                        let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                            var edit = parsed
                            edit.workspacePath = workspaceRootPath
                            return edit
                        }
                        let extractedPlan = (currentMode == .plan || cleaned.contains("<execution_plan"))
                            ? AgentPlanParser.extract(from: cleaned)
                            : nil
                        let withoutPlanTag = extractedPlan != nil ? AgentPlanParser.stripPlanTags(from: cleaned) : cleaned
                        let testProposal = AgentTestProposal.extract(from: withoutPlanTag)
                        let finalThinking = fallbackThinking.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalDur = fbThinkingDuration ?? fbThinkingStart.map { max(0.1, Date().timeIntervalSince($0)) }
                        let banner = "_[Auto-Fallback] \(profile.name) → **\(backupProfile.name)** (`\(backupModel)`)_\n\n"
                        let bodyText = testProposal.text.isEmpty
                            ? (extractedPlan != nil
                                ? L10n.tr("Đã lập kế hoạch bên dưới — bấm duyệt để chạy.", "Execution plan ready below — approve to run.")
                                : "(Xem đề xuất bên dưới / Review proposals below.)")
                            : testProposal.text
                        updateMessage(messageID) {
                            $0.text = banner + bodyText
                            $0.proposedTestCommand = testProposal.command
                            $0.proposedEdits = edits
                            $0.thinkingText = finalThinking.isEmpty ? nil : finalThinking
                            $0.thinkingDurationSec = finalThinking.isEmpty ? nil : finalDur
                            $0.executionPlan = extractedPlan
                            $0.isStreaming = false
                        }
                        streamState.finish()
                        let historyPromptText = history.map(\.text).joined(separator: "\n")
                        recordTokenTelemetry(
                            projectPath: workspaceRootPath,
                            providerName: backupProfile.name,
                            modelID: backupModel,
                            promptText: systemPrompt + "\n" + historyPromptText,
                            outputText: fallbackAccumulated.isEmpty ? finalThinking : fallbackAccumulated,
                            exactInputTokens: fbInputTokens,
                            exactOutputTokens: fbOutputTokens,
                            profileID: backupProfile.id
                        )
                        let fallbackPreview = testProposal.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let fallbackBody = fallbackPreview.isEmpty
                            ? L10n.tr("Phản hồi đã hoàn tất.", "Response is ready.")
                            : String(fallbackPreview.prefix(120))
                        AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                            title: backupModel,
                            body: fallbackBody
                        )
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        fallbackSucceeded = true
                        break
                    } catch let fbError {
                        guard self.activeGenerationID == generationID else { return }
                        if Task.isCancelled || fbError is CancellationError || (fbError as? URLError)?.code == .cancelled {
                            finishStopped(messageID, accumulated: fallbackAccumulated, reasoning: fallbackThinking)
                            return
                        }
                        failedFallbackIDs.insert(backupID)
                        let nothingEmitted = fallbackAccumulated.isEmpty && fallbackThinking.isEmpty
                        let hasMoreBackups = (backupIdx + 1) < fallbackCandidates.count
                        if nothingEmitted && hasMoreBackups {
                            continue
                        }
                        if nothingEmitted {
                            break
                        }
                        let errorText = friendlyErrorText(fbError, profile: backupProfile, model: backupModel)
                        let finalThinking = fallbackThinking.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalDur = fbThinkingDuration ?? fbThinkingStart.map { max(0.1, Date().timeIntervalSince($0)) }
                        updateMessage(messageID) {
                            $0.text = fallbackAccumulated.isEmpty ? errorText : fallbackAccumulated + "\n\n" + errorText
                            if !finalThinking.isEmpty {
                                $0.thinkingText = finalThinking
                                $0.thinkingDurationSec = finalDur
                            }
                            $0.isErrorReply = true
                            $0.isStreaming = false
                        }
                        evaluateQuotaFallback(
                            errorText: quotaErrorContext(for: primaryError, fallbackText: primaryErrorText),
                            for: profile,
                            excluding: failedFallbackIDs
                        )
                        streamState.finish()
                        handledTerminalFallbackFailure = true
                        break
                    }
                }

                if !fallbackSucceeded && !handledTerminalFallbackFailure {
                    guard self.activeGenerationID == generationID else { return }
                    updateMessage(messageID) {
                        $0.modelLabel = displayModel
                        $0.providerLabel = profile.name
                        $0.providerBrandID = profile.chatBrand?.rawValue
                        $0.text = primaryErrorText
                        $0.isErrorReply = true
                        $0.isStreaming = false
                    }
                    evaluateQuotaFallback(
                        errorText: quotaErrorContext(for: primaryError, fallbackText: primaryErrorText),
                        for: profile,
                        excluding: failedFallbackIDs
                    )
                    streamState.finish()
                }
            } else {
                let errorText = friendlyErrorText(error, profile: profile, model: model)
                updateMessage(messageID) {
                    $0.text = accumulated.isEmpty ? errorText : accumulated + "\n\n" + errorText
                    $0.isErrorReply = true
                    $0.isStreaming = false
                }
                evaluateQuotaFallback(
                    errorText: quotaErrorContext(for: error, fallbackText: errorText),
                    for: profile
                )
                streamState.finish()
            }
        }
        if self.activeGenerationID == generationID {
            streamState.finish()
            streamRevision &+= 1
        }
    }

    /// Re-attaches to an interrupted Codex VPS operation (`recoverOnly: true`) after app suspension or transient SSH loss.
    public func resumeCodexStream(
        messageID: UUID,
        existingFileReader: @escaping (String) -> String?
    ) async {
        guard !isThinking,
              let msg = messages.first(where: { $0.id == messageID }),
              let operationID = msg.pendingCodexOperationID else { return }
        guard let boundProfileID = msg.pendingCodexProfileID,
              let profile = self.profile(id: boundProfileID),
              profile.format == .codexAccount else {
            updateMessage(messageID) {
                $0.text += "\n\n_(Không thể khôi phục phiên Codex vì thiếu hoặc đã xoá hồ sơ Codex gốc gắn với yêu cầu này / Cannot resume Codex stream: original bound Codex profile is missing.)_"
                $0.isErrorReply = true
                $0.isStreaming = false
                $0.pendingCodexOperationID = nil
                $0.pendingCodexProfileID = nil
            }
            return
        }

        let workspaceRootPath = msg.workspacePath ?? currentProjectPath
        isThinking = true
        let generationID = UUID()
        activeGenerationID = generationID
        AgentBackgroundCoordinator.shared.beginJob(id: generationID, label: "Resume Codex")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: generationID)
        }
        updateMessage(messageID) {
            $0.isStreaming = true
        }
        streamState.begin(messageID: messageID)

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeGenerationID == generationID && self.streamState.activeMessageID == messageID {
                    self.streamState.finish()
                }
            }
            let stream = self.codexAccount.stream(
                profile: profile,
                system: "",
                history: [],
                operation: operationID,
                recoverOnly: true
            )
            var accumulated = ""
            var lastCheckpointAt = CFAbsoluteTimeGetCurrent()
            do {
                for try await chunk in stream {
                    guard self.activeGenerationID == generationID else { return }
                    accumulated += chunk
                    self.streamState.appendBuffered(text: chunk, reasoning: "")
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastCheckpointAt >= 2.5 {
                        self.updateMessage(messageID) { $0.text = accumulated }
                        lastCheckpointAt = now
                    }
                }
                guard self.activeGenerationID == generationID else { return }
                let (cleaned, parsedEdits) = Self.extractFileEdits(from: accumulated, existingFileReader: existingFileReader)
                let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                    var edit = parsed
                    edit.workspacePath = workspaceRootPath
                    return edit
                }
                let testProposal = AgentTestProposal.extract(from: cleaned)
                self.updateMessage(messageID) {
                    $0.text = testProposal.text.isEmpty ? "(Xem đề xuất bên dưới / Review proposals below.)" : testProposal.text
                    $0.proposedTestCommand = testProposal.command
                    $0.proposedEdits = edits
                    $0.isStreaming = false
                    $0.pendingCodexOperationID = nil
                    $0.pendingCodexProfileID = nil
                }
                self.streamState.finish()
            } catch {
                guard self.activeGenerationID == generationID else { return }
                if Task.isCancelled || error is CancellationError {
                    self.finishStopped(messageID, accumulated: accumulated)
                } else {
                    let errMsg = error.localizedDescription
                    self.updateMessage(messageID) {
                        if !accumulated.isEmpty { $0.text = accumulated }
                        $0.text += "\n\n_(Khôi phục Codex thất bại: \(errMsg))_"
                        $0.isErrorReply = true
                        $0.isStreaming = false
                    }
                    self.evaluateQuotaFallback(
                        errorText: self.quotaErrorContext(for: error, fallbackText: errMsg),
                        for: profile
                    )
                    self.streamState.finish()
                }
            }
            if self.activeGenerationID == generationID {
                self.streamState.finish()
                self.streamRevision &+= 1
            }
        }
        generationTask = task
        await task.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private func finishStopped(_ id: UUID, accumulated: String, reasoning: String = "") {
        updateMessage(id) {
            $0.text = (accumulated.isEmpty ? "" : accumulated + "\n\n") + "_(Đã dừng)_"
            if !reasoning.isEmpty {
                $0.thinkingText = reasoning
            }
            $0.isStreaming = false
            $0.pendingCodexOperationID = nil
            $0.pendingCodexProfileID = nil
        }
        streamState.finish()
    }

    private func updateMessage(_ id: UUID, _ mutate: (inout AIChatMessage) -> Void) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        mutate(&messages[idx])
    }

    private func friendlyErrorText(_ error: Error, profile: AIProviderProfile, model: String) -> String {
        let raw = error.localizedDescription
        switch (error as? AIProviderError)?.statusCode {
        case 401, 403:
            return "Lỗi xác thực với \(profile.name): API Key không hợp lệ hoặc không có quyền dùng model `\(model)`.\n\n\(raw)"
        case 404:
            return "Model `\(model)` không tồn tại hoặc không hỗ trợ endpoint này. Hãy làm mới danh sách model hoặc chọn model khác.\n\n\(raw)"
        case 429:
            return "\(profile.name) báo vượt hạn mức (rate limit / hết credit). Thử lại sau hoặc chuyển sang cấu hình khác.\n\n\(raw)"
        default:
            if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .networkConnectionLost:
                    return "Không có kết nối mạng. Bạn có thể chuyển sang Apple On-Device hoặc Ollama/LM Studio trong mạng LAN để dùng offline."
                case .cannotConnectToHost, .cannotFindHost, .timedOut:
                    return "Không kết nối được tới \(profile.baseURL). Kiểm tra Base URL" + (profile.isLocal ? ", máy chủ local đang chạy và iPhone cùng mạng Wi-Fi." : ".")
                default:
                    break
                }
            }
            return "Lỗi khi gọi \(profile.name): \(raw)"
        }
    }

    private func buildHistory(maxTurns: Int = 12) -> [AIChatTurn] {
        let nonStreaming = messages.filter { !$0.isStreaming }
        var compactionPrefix: String? = nil
        var conversational: [AIChatMessage] = []
        for msg in nonStreaming {
            if msg.role == .system {
                if msg.text.hasPrefix("[Compacted Conversation Memory") {
                    compactionPrefix = msg.text
                }
                continue
            }
            conversational.append(msg)
        }

        var turns: [AIChatTurn] = []
        for (idx, msg) in conversational.enumerated() {
            var text = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if idx < conversational.count - 1 {
                text = Self.compactFileEditBlocks(in: text)
            }
            if msg.role == .assistant && !msg.toolSteps.isEmpty {
                let toolAudit = msg.toolSteps.prefix(6).map { step -> String in
                    let cleanSummary = step.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    return cleanSummary.isEmpty ? step.toolName : "\(step.toolName)(\(String(cleanSummary.prefix(40))))"
                }.joined(separator: ", ")
                let extra = msg.toolSteps.count > 6 ? " +\(msg.toolSteps.count - 6)" : ""
                let auditLine = "[Tools used: \(toolAudit)\(extra)]"
                if !text.contains("[Tools used:") {
                    text = text.isEmpty ? auditLine : text + "\n" + auditLine
                }
            }
            guard !text.isEmpty || !msg.attachedImages.isEmpty else { continue }
            let role: AIChatTurn.Role = msg.role == .user ? .user : .assistant
            if let last = turns.last, last.role == role {
                turns[turns.count - 1] = AIChatTurn(
                    role: role,
                    text: last.text + (text.isEmpty ? "" : "\n\n" + text),
                    attachments: last.attachments + msg.attachedImages
                )
            } else {
                turns.append(AIChatTurn(role: role, text: text, attachments: msg.attachedImages))
            }
        }
        var recent = Array(turns.suffix(max(2, maxTurns)))
        while let first = recent.first, first.role == .assistant {
            recent.removeFirst()
        }
        // Only attach heavy image payloads on the last 2 turns so older images are never re-uploaded repeatedly.
        let keepImagesFrom = max(0, recent.count - 2)
        for i in 0..<keepImagesFrom where !recent[i].attachments.isEmpty {
            let count = recent[i].attachments.count
            let note = recent[i].text.isEmpty ? "[Attached \(count) image(s)]" : recent[i].text
            recent[i] = AIChatTurn(role: recent[i].role, text: note, attachments: [])
        }
        if let summary = compactionPrefix, !summary.isEmpty {
            if let firstUserIdx = recent.firstIndex(where: { $0.role == .user }) {
                let original = recent[firstUserIdx]
                recent[firstUserIdx] = AIChatTurn(
                    role: .user,
                    text: summary + "\n\n" + original.text,
                    attachments: original.attachments
                )
            }
        }
        return recent
    }

    private static func compactFileEditBlocks(in text: String) -> String {
        var output = text
        for tag in ["file_edit", "file_patch"] {
            guard output.contains("<\(tag)"),
                  let regex = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*path\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>[\\s\\S]*?</\(tag)>", options: []) else {
                continue
            }
            let ns = output as NSString
            let matches = regex.matches(in: output, options: [], range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let path = ns.substring(with: match.range(at: 1))
                if let swiftRange = Range(match.range, in: output) {
                    output.replaceSubrange(swiftRange, with: "[\(tag): \(path)]")
                }
            }
        }
        return output
    }

    private func buildSystemPrompt(_ ctx: PromptContext) -> String {
        let userInstructions = customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedMemory = ctx.savedMemoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if ctx.isPlainChatMode {
            var plainParts: [String] = []
            if !userInstructions.isEmpty { plainParts.append(userInstructions) }
            if !savedMemory.isEmpty { plainParts.append(savedMemory) }
            return plainParts.joined(separator: "\n\n")
        }

        var sections: [String] = []
        if !userInstructions.isEmpty {
            sections.append(userInstructions)
        }
        if !savedMemory.isEmpty {
            sections.append(savedMemory)
        }
        sections.append("Workspace context attached below. Reply in the user's language and keep explanations concise.")

        if ctx.allowCodeEdits {
            sections.append("""
            When proposing edits to an existing file, prefer surgical SEARCH/REPLACE patches:
            <file_patch path="relative/path/to/file.ext">
            <<<<<<< SEARCH
            exact existing lines with enough surrounding context to match uniquely
            =======
            replacement lines
            >>>>>>> REPLACE
            </file_patch>
            To create a new file or replace a short file completely, output the complete file content inside:
            <file_edit path="relative/path/to/file.ext">
            ...full file content...
            </file_edit>
            Do NOT wrap <file_patch> or <file_edit> inside markdown code fences. You may output multiple blocks in one reply.
            To propose an SSH test command for user approval, emit one <test_command>shell command</test_command> outside file edits. Never claim tests passed without actual exit-code/log evidence.
            """)
        }

        let effectiveWorkspaceRules = savedMemory.isEmpty
            ? ctx.workspaceRulesBlock
            : AIMemoryCore.stripManagedRulesBlock(ctx.workspaceRulesBlock)
        if !effectiveWorkspaceRules.isEmpty { sections.append(effectiveWorkspaceRules) }
        sections.append(activeChatMode.systemInstruction)
        if !ctx.projectMemoryContext.isEmpty { sections.append(ctx.projectMemoryContext) }
        if !ctx.activeSkillInstructions.isEmpty {
            sections.append("Active Slash Skills:\n\(ctx.activeSkillInstructions)")
        }
        if !ctx.workspaceTree.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("Workspace files:\n\(ctx.workspaceTree)")
        }
        if let activePath = ctx.activeFilePath, !activePath.isEmpty {
            sections.append("Active file: \(activePath)")
        }
        if let snippet = ctx.selectedSnippet, !snippet.isEmpty {
            sections.append("Selected snippet:\n\(snippet)")
        }
        if let activeContent = ctx.activeFileContent, !activeContent.isEmpty {
            sections.append("Active file content:\n\(activeContent)")
        }
        if !ctx.mentionedFilesBlock.isEmpty {
            sections.append("Referenced @files:\n\(ctx.mentionedFilesBlock)")
        }
        if !ctx.diagnosticsSummary.isEmpty {
            sections.append("Current @problems diagnostics:\n\(ctx.diagnosticsSummary)")
        }
        if !ctx.gitDiffSummary.isEmpty {
            sections.append("Current @git status/diff:\n\(ctx.gitDiffSummary)")
        }
        let consoleTail = String(ctx.lastConsoleOutput.suffix(1800)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !consoleTail.isEmpty {
            sections.append("Latest @terminal / console output:\n\(consoleTail)")
        }

        return sections.joined(separator: "\n\n")
    }

    /// The on-device model has a small context window, so the context is trimmed aggressively.
    private func buildCompactSystemPrompt(_ ctx: PromptContext) -> String {
        let userInstructions = customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedMemory = ctx.savedMemoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if ctx.isPlainChatMode {
            var plainParts: [String] = []
            if !userInstructions.isEmpty { plainParts.append(String(userInstructions.prefix(1500))) }
            if !savedMemory.isEmpty { plainParts.append(String(savedMemory.prefix(1200))) }
            return plainParts.joined(separator: "\n\n")
        }

        var parts: [String] = []
        if !userInstructions.isEmpty {
            parts.append(String(userInstructions.prefix(1000)))
        }
        if !savedMemory.isEmpty {
            parts.append(String(savedMemory.prefix(1200)))
        }
        parts.append("Workspace context attached below. Reply concisely in the user's language.")
        if ctx.allowCodeEdits {
            parts.append("""
            To edit a file, output the complete file inside <file_edit path="relative/path">...</file_edit>.
            To propose an SSH test for approval: <test_command>shell command</test_command>. Never claim it ran without evidence.
            """)
        }
        let effectiveWorkspaceRules = savedMemory.isEmpty
            ? ctx.workspaceRulesBlock
            : AIMemoryCore.stripManagedRulesBlock(ctx.workspaceRulesBlock)
        if !effectiveWorkspaceRules.isEmpty {
            parts.append("Rules:\n\(String(effectiveWorkspaceRules.prefix(1200)))")
        }
        if let activePath = ctx.activeFilePath, !activePath.isEmpty {
            parts.append("Active file: \(activePath)")
        }
        if let snippet = ctx.selectedSnippet, !snippet.isEmpty {
            parts.append("Selection:\n\(String(snippet.prefix(1200)))")
        }
        if let file = ctx.activeFileContent, !file.isEmpty {
            parts.append("File content:\n\(String(file.prefix(4000)))")
        }
        if !ctx.projectMemoryContext.isEmpty {
            parts.append("Project memory: \(String(ctx.projectMemoryContext.prefix(2000)))")
        }
        let consoleTail = String(ctx.lastConsoleOutput.suffix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !consoleTail.isEmpty {
            parts.append("Console: \(consoleTail)")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Persistence & Migration

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
    }

    private func loadProfiles() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.profilesKey),
           let decoded = try? JSONDecoder().decode([AIProviderProfile].self, from: data) {
            profiles = decoded.map { hydratedProfile($0) }
        } else {
            profiles = migrateLegacyConfiguration()
            persistProfiles()
        }
        if let raw = defaults.string(forKey: Self.activeProfileKey),
           let id = UUID(uuidString: raw),
           profiles.contains(where: { $0.id == id }) {
            activeProfileID = id
        } else {
            activeProfileID = profiles.first?.id
        }
    }

    /// Converts the single-provider settings of v3.3 and earlier into a profile and moves
    /// the API key out of UserDefaults into the Keychain.
    private func migrateLegacyConfiguration() -> [AIProviderProfile] {
        let defaults = UserDefaults.standard
        let legacyKeys = ["3012.aiProvider", "3012.aiApiKey", "3012.aiModel", "3012.aiBaseURL"]
        let apiKey = (defaults.string(forKey: "3012.aiApiKey") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let providerRaw = defaults.string(forKey: "3012.aiProvider") ?? ""
        let model = (defaults.string(forKey: "3012.aiModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = (defaults.string(forKey: "3012.aiBaseURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        defer { legacyKeys.forEach { defaults.removeObject(forKey: $0) } }

        guard !apiKey.isEmpty else { return [] }

        let presetID: String
        switch providerRaw {
        case "Google Gemini":
            presetID = "gemini"
        case "Anthropic Claude":
            presetID = "anthropic"
        default:
            let host = baseURL.lowercased()
            if host.contains("deepseek") {
                presetID = "deepseek"
            } else if host.contains("openrouter") {
                presetID = "openrouter"
            } else if host.isEmpty || host.contains("api.openai.com") {
                presetID = "openai"
            } else {
                presetID = "custom"
            }
        }
        guard let preset = AIProviderPreset.preset(id: presetID) else { return [] }

        var profile = AIProviderProfile(preset: preset)
        if !baseURL.isEmpty { profile.baseURL = baseURL }
        let oldBuiltInDefaults: Set<String> = ["gemini-2.5-flash", "gpt-4o-mini", "claude-3-5-sonnet-latest"]
        if !model.isEmpty && !oldBuiltInDefaults.contains(model) {
            profile.selectionMode = .fixed
            profile.fixedModelID = model
        }
        KeychainVault.saveString(apiKey, forKey: profile.keychainAccount)
        return [profile]
    }

    // MARK: - Token Telemetry (#6)

    public func recordTokenTelemetry(
        projectPath: String?,
        providerName: String,
        modelID: String,
        promptText: String,
        outputText: String,
        exactInputTokens: Int? = nil,
        exactOutputTokens: Int? = nil,
        profileID: UUID? = nil
    ) {
        let trimmedOutput = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOutput.isEmpty || (exactOutputTokens ?? 0) > 0 else { return }

        let inputTokens: Int
        if let exactIn = exactInputTokens, exactIn > 0 {
            inputTokens = exactIn
        } else {
            inputTokens = AITokenUsageStore.estimateTokens(for: promptText)
        }
        let outputTokens: Int
        if let exactOut = exactOutputTokens, exactOut > 0 {
            outputTokens = exactOut
        } else {
            outputTokens = AITokenUsageStore.estimateTokens(for: trimmedOutput)
        }
        let resolvedPath = projectPath ?? currentProjectPath
        let projectName = resolvedPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Workspace"

        let store = AITokenUsageStore()
        if let existingData = UserDefaults.standard.data(forKey: Self.tokenUsageStorageKey) {
            _ = store.decodeJSON(existingData)
        }
        let rec = store.record(
            projectName: projectName.isEmpty ? "Workspace" : projectName,
            providerName: providerName,
            modelID: modelID,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
        if let encoded = store.encodeJSON() {
            UserDefaults.standard.set(encoded, forKey: Self.tokenUsageStorageKey)
        }
        let targetProfile = profileID.flatMap { self.profile(id: $0) }
            ?? self.profiles.first(where: { $0.name == providerName })
            ?? self.activeProfile
        if let targetProfile {
            let key = AIQuotaTrackerService.shared.accountKey(for: targetProfile)
            AIQuotaTrackerService.shared.recordUsage(
                accountKey: key,
                providerName: providerName,
                modelID: modelID,
                inputTokens: inputTokens,
                outputTokens: outputTokens
            )
        }
        if let active = activeProfile, effectiveQuotaUsedFraction(for: active) >= 0.95 {
            evaluateQuotaFallback(errorText: nil)
        }
        NotificationCenter.default.post(name: Self.tokenUsageRecordedNotification, object: rec)
        onTokenUsageRecorded?(rec)
    }

    // MARK: - File Edit Extraction

    public static func extractFileEdits(
        from rawText: String,
        existingFileReader: (String) -> String?
    ) -> (String, [AgentProposedEdit]) {
        func safeReader(_ raw: String) -> String? {
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            guard !AgentContextSecretGuard.isSensitivePath(clean) else { return nil }
            return existingFileReader(clean)
        }
        // 1. Parse and apply surgical <file_patch> SEARCH/REPLACE blocks first.
        let patchResult = AgentFilePatchEngine.extractAndApplyPatches(in: rawText, existingFileReader: safeReader)
        var stripped = patchResult.text

        // Maintain deterministic ordered composition by normalized path so multiple edits
        // targeting the same file never produce duplicate path entries for Accept All.
        var originalByPath: [String: String?] = [:]
        var workingByPath: [String: String] = [:]
        var orderedPaths: [String] = []

        for patch in patchResult.patches {
            let norm = patch.path.hasPrefix("./") ? String(patch.path.dropFirst(2)) : patch.path
            guard !AgentContextSecretGuard.isSensitivePath(norm) else { continue }
            if originalByPath.index(forKey: norm) == nil {
                originalByPath.updateValue(patch.oldContent, forKey: norm)
                if !orderedPaths.contains(norm) {
                    orderedPaths.append(norm)
                }
            }
            workingByPath[norm] = patch.newContent
        }

        // 2. Parse full-file <file_edit> blocks forward so sequential edits compose cleanly.
        let pattern = #"<file_edit\b[^>]*path\s*=\s*["']([^"']+)["'][^>]*>[ \t]*(?:\r?\n)?([\s\S]*?)(?:\r?\n[ \t]*)?</file_edit>"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
            let nsText = stripped as NSString
            let matches = regex.matches(in: stripped, options: [], range: NSRange(location: 0, length: nsText.length))
            var replacementNotes: [(NSRange, String)] = []

            for match in matches {
                let rawPath = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let normalizedPath = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
                guard !rawPath.hasPrefix("/"), WorkspaceManager.isSafeRelativeSyncPath(normalizedPath) else {
                    continue
                }
                if AgentContextSecretGuard.isSensitivePath(normalizedPath) {
                    replacementNotes.append((match.range, "\n*SecretGuard đã chặn đề xuất chỉnh sửa file nhạy cảm `\(normalizedPath)`*\n"))
                    continue
                }
                var code = nsText.substring(with: match.range(at: 2))
                // Unwrap accidental outer markdown code fence inside <file_edit>
                if code.hasPrefix("```") {
                    var lines = code.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
                    if lines.first?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") == true {
                        lines.removeFirst()
                    }
                    if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
                        lines.removeLast()
                    }
                    code = lines.joined(separator: "\n")
                }
                if originalByPath.index(forKey: normalizedPath) == nil {
                    originalByPath.updateValue(safeReader(normalizedPath), forKey: normalizedPath)
                    if !orderedPaths.contains(normalizedPath) {
                        orderedPaths.append(normalizedPath)
                    }
                }
                workingByPath[normalizedPath] = code
                replacementNotes.append((match.range, "\n*Đề xuất cập nhật file `\(normalizedPath)` (xem bảng Diff bên dưới)*\n"))
            }

            for (nsRange, note) in replacementNotes.reversed() {
                if let swiftRange = Range(nsRange, in: stripped) {
                    stripped.replaceSubrange(swiftRange, with: note)
                }
            }
        }

        let edits: [AgentProposedEdit] = orderedPaths.compactMap { path in
            guard let finalCode = workingByPath[path] else { return nil }
            let baseline: String?
            if let idx = originalByPath.index(forKey: path) {
                baseline = originalByPath[idx].value
            } else {
                baseline = nil
            }
            return AgentProposedEdit(relativePath: path, oldContent: baseline, newContent: finalCode)
        }

        return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), edits)
    }
}
