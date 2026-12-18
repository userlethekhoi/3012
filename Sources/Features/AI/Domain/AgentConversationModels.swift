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
