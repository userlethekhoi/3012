import Foundation

public struct CodeBookmark: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let filePath: String
    public let lineNumber: Int
    public var label: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        filePath: String,
        lineNumber: Int,
        label: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.filePath = filePath
        self.lineNumber = max(1, lineNumber)
        self.label = label
        self.createdAt = createdAt
    }
}

public struct TodoAnnotationItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let tag: String
    public let filePath: String
    public let lineNumber: Int
    public let message: String

    public init(
        id: String? = nil,
        tag: String,
        filePath: String,
        lineNumber: Int,
        message: String
    ) {
        self.id = id ?? "\(filePath):\(lineNumber):\(tag)"
        self.tag = tag
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.message = message
    }
}

public enum BookmarkAndTodoCore {
    private static let todoRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?://|#|/\*|\*|--|<!--|;)\s*\b(TODO|FIXME|HACK|NOTE|BUG)\b(?:\([^)]*\))?\s*:?\s*(.*)$"#,
        options: [.caseInsensitive]
    )

    public static func scanTodos(
        in files: [(path: String, content: String)],
        maxItems: Int = 300
    ) -> [TodoAnnotationItem] {
        guard maxItems > 0, let regex = todoRegex else { return [] }
        var items: [TodoAnnotationItem] = []

        for entry in files {
            if Task.isCancelled { return [] }
            let cleanPath = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPath.isEmpty,
                  !AgentContextSecretGuard.isSensitivePath(cleanPath) else {
                continue
            }

            let normalized = entry.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalized.components(separatedBy: "\n")

            for (idx, line) in lines.enumerated() {
                let nsLine = line as NSString
                guard let match = regex.firstMatch(
                    in: line,
                    options: [],
                    range: NSRange(location: 0, length: nsLine.length)
                ) else {
                    continue
                }
                let tag = nsLine.substring(with: match.range(at: 1)).uppercased()
                var msg = nsLine.substring(with: match.range(at: 2))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if msg.hasSuffix("*/") {
                    msg = String(msg.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if msg.hasSuffix("-->") {
                    msg = String(msg.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let lineNo = idx + 1
                items.append(TodoAnnotationItem(
                    id: "\(cleanPath):\(lineNo):\(tag)",
                    tag: tag,
                    filePath: cleanPath,
                    lineNumber: lineNo,
                    message: msg
                ))
                if items.count >= maxItems {
                    return items
                }
            }
        }
        return items
    }
}

// MARK: - #13 Jupyter Notebook (.ipynb) Parser & Serializer
