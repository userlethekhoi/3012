import Combine
import Darwin
import Foundation
import Network

// MARK: - Active Device Flow Challenge (ChatGPT Local & GitHub Copilot)

public struct LocalDeviceAuthChallenge: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: LocalAIAccountKind
    public let userCode: String
    public let verificationURL: URL
    public let expiresAt: Date
    public let pollIntervalSeconds: Int

    public init(
        id: UUID = UUID(),
        kind: LocalAIAccountKind,
        userCode: String,
        verificationURL: URL,
        expiresAt: Date,
        pollIntervalSeconds: Int
    ) {
        self.id = id
        self.kind = kind
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresAt = expiresAt
        self.pollIntervalSeconds = pollIntervalSeconds
    }
}
