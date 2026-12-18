import CryptoKit
import Darwin
import Foundation

public enum WorkspaceMutationEvent: Equatable {
    case upsertFile(relativePath: String, content: String)
    case deleteItem(relativePath: String, isDirectory: Bool)
    case renameItem(oldRelativePath: String, newRelativePath: String, isDirectory: Bool)
    case createDirectory(relativePath: String)
}

public enum ProjectStarterKind: String, CaseIterable, Identifiable {
    case modernWebLanding
    case cppCompetitive
    case pythonAutomation
    case markdownDocs

    public var id: String { rawValue }

    public var folderPrefix: String {
        switch self {
        case .modernWebLanding: return "WebStarter"
        case .cppCompetitive: return "CPPSolution"
        case .pythonAutomation: return "PyBotScript"
        case .markdownDocs: return "DocsMermaid"
        }
    }
}

public struct ClosedTabRecord: Equatable {
    public let fileURL: URL
    public let content: String
    public let languageOverride: CodeLanguage?
    public let isPinned: Bool
    public let selectedRangeLocation: Int
    public let isReadOnlyLargeFile: Bool

    public init(
        fileURL: URL,
        content: String,
        languageOverride: CodeLanguage? = nil,
        isPinned: Bool = false,
        selectedRangeLocation: Int = 0,
        isReadOnlyLargeFile: Bool = false
    ) {
        self.fileURL = fileURL
        self.content = content
        self.languageOverride = languageOverride
        self.isPinned = isPinned
        self.selectedRangeLocation = selectedRangeLocation
        self.isReadOnlyLargeFile = isReadOnlyLargeFile
    }
}
