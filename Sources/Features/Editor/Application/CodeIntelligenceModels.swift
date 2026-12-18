import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

// MARK: - 1. VS Code-Grade IntelliSense Models
public enum CompletionKind: String, Sendable {
    case emmet = "Emmet"
    case snippet = "Snippet"
    case method = "Method"
    case function = "Function"
    case type = "Type"
    case property = "Property"
    case variable = "Symbol"
    case keyword = "Keyword"
    case module = "Header"

    public var systemIcon: String {
        switch self {
        case .emmet: return "chevron.left.forwardslash.chevron.right"
        case .snippet: return "text.badge.plus"
        case .method: return "cube.transparent"
        case .function: return "function"
        case .type: return "cube"
        case .property: return "slider.horizontal.3"
        case .variable: return "character.textbox"
        case .keyword: return "command"
        case .module: return "shippingbox"
        }
    }
}

public struct CompletionCandidate: Identifiable, Equatable {
    public let id: String
    public let label: String
    public let insertText: String
    public let cursorOffsetInInsert: Int?
    public let detail: String
    public let kind: CompletionKind
    public let replaceRange: NSRange
    public let score: Int

    public init(
        label: String,
        rawTemplate: String,
        detail: String,
        kind: CompletionKind,
        replaceRange: NSRange,
        score: Int = 500
    ) {
        self.id = "\(kind.rawValue)-\(label)-\(detail)"
        self.label = label
        if let markerRange = rawTemplate.range(of: "$0") {
            let prefixStr = String(rawTemplate[..<markerRange.lowerBound])
            let cursorUTF16 = (prefixStr as NSString).length
            self.insertText = rawTemplate.replacingOccurrences(of: "$0", with: "")
            self.cursorOffsetInInsert = cursorUTF16
        } else {
            self.insertText = rawTemplate
            self.cursorOffsetInInsert = nil
        }
        self.detail = detail
        self.kind = kind
        self.replaceRange = replaceRange
        self.score = score
    }
}

// MARK: - 2. Inline Diagnostics Models
public enum DiagnosticSeverity: String, Equatable, Sendable {
    case error
    case warning

    public var systemIcon: String {
        switch self {
        case .error: return "xmark.octagon"
        case .warning: return "exclamationmark.triangle"
        }
    }
}

public struct EditorDiagnostic: Identifiable, Equatable, Sendable {
    public let id: String
    public let line: Int        // 1-based line number
    public let column: Int      // 1-based column number
    public let severity: DiagnosticSeverity
    public let message: String
    public let range: NSRange   // UTF-16 range inside document for Runestone HighlightedRange

    public init(line: Int, column: Int = 1, severity: DiagnosticSeverity, message: String, range: NSRange) {
        self.id = "\(UUID().uuidString)-\(severity.rawValue)-\(line)-\(column)"
        self.line = max(1, line)
        self.column = max(1, column)
        self.severity = severity
        self.message = message
        self.range = range
    }
}

// MARK: - 3. Symbol Outline & Cross-File Signature Models
public struct DocumentSymbolItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let signature: String
    public let detail: String
    public let systemIcon: String
    public let line: Int
    public let range: NSRange

    public init(name: String, signature: String = "", detail: String, systemIcon: String, line: Int, range: NSRange) {
        self.id = "\(line)-\(name)"
        self.name = name
        self.signature = signature.isEmpty ? name : signature
        self.detail = detail
        self.systemIcon = systemIcon
        self.line = line
        self.range = range
    }
}

public struct WorkspaceIndexedSymbol: Equatable, Sendable {
    public let name: String
    public let signature: String
    public let kind: CompletionKind
    public let fileName: String
}
