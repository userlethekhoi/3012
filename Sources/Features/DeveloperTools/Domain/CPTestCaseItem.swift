import Combine
import Darwin
import Foundation

public struct CPTestCaseItem: Identifiable, Codable, Equatable {
    public let id: UUID
    public var input: String
    public var expectedOutput: String
    public var actualOutput: String = ""
    public var passed: Bool? = nil
    public var durationMs: Int? = nil

    public init(id: UUID = UUID(), input: String, expectedOutput: String) {
        self.id = id
        self.input = input
        self.expectedOutput = expectedOutput
    }
}

// MARK: - Hardened Ephemeral HTTP Client & Atomic File Helpers
