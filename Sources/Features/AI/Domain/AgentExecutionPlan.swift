import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

public struct AgentPlanStep: Identifiable, Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case pending
        case inProgress
        case done
        case failed
    }

    public let id: UUID
    public var title: String
    public var detail: String
    public var status: Status

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String = "",
        status: Status = .pending
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
    }
}

public struct AgentExecutionPlan: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var targetFiles: [String]
    public var steps: [AgentPlanStep]
    public var isApproved: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        targetFiles: [String] = [],
        steps: [AgentPlanStep],
        isApproved: Bool = false
    ) {
        self.id = id
        self.title = title
        self.targetFiles = targetFiles
        self.steps = steps
        self.isApproved = isApproved
    }

    public var completedCount: Int {
        steps.filter { $0.status == .done }.count
    }

    public var progressRatio: Double {
        guard !steps.isEmpty else { return 0 }
        return Double(completedCount) / Double(steps.count)
    }
}

public enum AgentPlanParser {
    public static func extract(from text: String) -> AgentExecutionPlan? {
        // 1. Explicit <execution_plan>...</execution_plan> block (JSON or markdown)
        if let rx = try? NSRegularExpression(pattern: #"<execution_plan\b[^>]*>([\s\S]*?)</execution_plan>"#, options: [.caseInsensitive]) {
            let ns = text as NSString
            if let m = rx.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let jsonPlan = parseJSONPlan(inner) {
                    return jsonPlan
                }
                if let mdPlan = parseMarkdownPlan(inner, allowSingleStep: true) {
                    return mdPlan
                }
            }
        }

        // 2. Numbered task list / checklist fallback in Plan mode prose
        return parseMarkdownPlan(text, allowSingleStep: false)
    }

    public static func stripPlanTags(from text: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: #"<execution_plan\b[^>]*>[\s\S]*?</execution_plan>"#, options: [.caseInsensitive]) else {
            return text
        }
        let ns = text as NSString
        return rx.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseJSONPlan(_ raw: String) -> AgentExecutionPlan? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            var lines = cleaned.components(separatedBy: "\n")
            if !lines.isEmpty { lines.removeFirst() }
            if let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
                lines.removeLast()
            }
            cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = cleaned.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let title = ((dict["title"] as? String) ?? "Execution Plan").trimmingCharacters(in: .whitespacesAndNewlines)
        let files = (dict["targetFiles"] as? [String]) ?? (dict["target_files"] as? [String]) ?? []

        var parsedSteps: [AgentPlanStep] = []
        if let stepObjs = dict["steps"] as? [[String: Any]] {
            for obj in stepObjs {
                let stTitle = ((obj["title"] as? String) ?? (obj["step"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let stDetail = ((obj["detail"] as? String) ?? (obj["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stTitle.isEmpty else { continue }
                let statusRaw = (obj["status"] as? String)?.lowercased() ?? "pending"
                let status = AgentPlanStep.Status(rawValue: statusRaw) ?? .pending
                parsedSteps.append(AgentPlanStep(title: stTitle, detail: stDetail, status: status))
            }
        } else if let stepStrings = dict["steps"] as? [String] {
            for s in stepStrings {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                parsedSteps.append(AgentPlanStep(title: trimmed))
            }
        }

        guard !parsedSteps.isEmpty else { return nil }
        return AgentExecutionPlan(
            title: title.isEmpty ? "Execution Plan" : title,
            targetFiles: files.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            steps: parsedSteps,
            isApproved: false
        )
    }

    private static func parseMarkdownPlan(_ raw: String, allowSingleStep: Bool) -> AgentExecutionPlan? {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var headingTitle: String? = nil
        var steps: [AgentPlanStep] = []

        let checklistRx = try? NSRegularExpression(pattern: #"^\s*[-*]\s*\[([ xX])\]\s+(.+)$"#)
        let numberedRx = try? NSRegularExpression(pattern: #"^\s*(\d+)[.)]\s+(.+)$"#)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") && steps.isEmpty {
                let candidate = trimmed.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { headingTitle = candidate }
                continue
            }
            let ns = line as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let rx = checklistRx, let m = rx.firstMatch(in: line, range: fullRange) {
                let check = ns.substring(with: m.range(at: 1)).lowercased()
                let content = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    let (t, d) = splitTitleDetail(content)
                    steps.append(AgentPlanStep(title: t, detail: d, status: check == "x" ? .done : .pending))
                }
            } else if let rx = numberedRx, let m = rx.firstMatch(in: line, range: fullRange) {
                let content = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    let (t, d) = splitTitleDetail(content)
                    steps.append(AgentPlanStep(title: t, detail: d, status: .pending))
                }
            }
        }

        let minSteps = allowSingleStep ? 1 : 2
        guard steps.count >= minSteps else { return nil }

        // Extract backticked file paths mentioned in the plan
        var files: [String] = []
        var seen: Set<String> = []
        if let fileRx = try? NSRegularExpression(pattern: #"`([A-Za-z0-9_\-./]+\.[A-Za-z0-9]{1,8})`"#) {
            let ns = raw as NSString
            for m in fileRx.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let p = ns.substring(with: m.range(at: 1))
                if AgentFilePatchEngine.isSafeRelativePath(p), seen.insert(p).inserted {
                    files.append(p)
                }
            }
        }

        return AgentExecutionPlan(
            title: headingTitle ?? "Execution Plan",
            targetFiles: files,
            steps: Array(steps.prefix(20)),
            isApproved: false
        )
    }

    private static func splitTitleDetail(_ raw: String) -> (String, String) {
        let stripped = raw.replacingOccurrences(of: "**", with: "")
        if let colonRange = stripped.range(of: ": ") {
            let left = String(stripped[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(stripped[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty && left.count <= 80 && !right.isEmpty {
                return (left, right)
            }
        }
        return (stripped, "")
    }
}

// MARK: - 7. Lightweight Inline Tool Step for Persisted Chat Messages

public struct AgentInlineToolStep: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var toolName: String
    public var summary: String
    public var statusRaw: String
    public var detail: String
    public var durationMs: Int?

    public init(
        id: UUID = UUID(),
        toolName: String,
        summary: String,
        statusRaw: String,
        detail: String = "",
        durationMs: Int? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.summary = summary
        self.statusRaw = statusRaw
        self.detail = detail
        self.durationMs = durationMs
    }
}

// MARK: - 8. Hunk-Level Interactive Diff Engine
