import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

public enum OnDeviceAgentStepStatus: String, Equatable, Sendable {
    case awaitingApproval
    case running
    case succeeded
    case denied
    case failed
}

public struct OnDeviceAgentStep: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let stepIndex: Int
    public let tool: AgentToolKind
    public let summary: String
    public var status: OnDeviceAgentStepStatus
    public var detail: String
    public var durationMs: Int?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        stepIndex: Int,
        tool: AgentToolKind,
        summary: String,
        status: OnDeviceAgentStepStatus,
        detail: String = "",
        durationMs: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.tool = tool
        self.summary = summary
        self.status = status
        self.detail = detail
        self.durationMs = durationMs
        self.timestamp = timestamp
    }
}

public struct OnDeviceAgentPendingApproval: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let invocation: AgentToolInvocation
    public let reason: String
    public let previewText: String
}

public enum OnDeviceAgentApprovalChoice: Sendable {
    case approveOnce
    case allowToolForSession
    case deny
    case stopRun
}
