import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

public struct GitChangedFile: Identifiable, Equatable {
    public var id: String { relativePath }
    public let relativePath: String
    public let statusBadge: String // "U", "A", "M", "D"
    public let diffKind: WorkspaceFileDiffStatus
    public let addedLines: Int
    public let removedLines: Int

    public init(
        relativePath: String,
        statusBadge: String,
        diffKind: WorkspaceFileDiffStatus = .modified,
        addedLines: Int = 0,
        removedLines: Int = 0
    ) {
        self.relativePath = relativePath
        self.statusBadge = statusBadge
        self.diffKind = diffKind
        self.addedLines = addedLines
        self.removedLines = removedLines
    }
}

public struct GitCommitRecord: Codable, Identifiable, Equatable {
    public let id: String
    public let message: String
    public let author: String
    public let timestamp: Date
    public let snapshotFiles: [String: String]
    public var snapshotBinaryHashes: [String: String]? = nil

    public init(
        id: String,
        message: String,
        author: String,
        timestamp: Date,
        snapshotFiles: [String: String],
        snapshotBinaryHashes: [String: String]? = nil
    ) {
        self.id = id
        self.message = message
        self.author = author
        self.timestamp = timestamp
        self.snapshotFiles = snapshotFiles
        self.snapshotBinaryHashes = snapshotBinaryHashes
    }
}

public struct UnifiedDiffLine: Identifiable, Equatable {
    public enum Kind: Equatable {
        case context
        case added
        case removed
    }
    public let id: Int
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String
}
