import Foundation

public enum SkillHubCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case all = "All"
    case architecture = "Architecture"
    case debugging = "Debug"
    case testing = "Testing"
    case security = "Security"
    case frontend = "UI/Web"
    case database = "SQL/API"
    case devops = "CI/Git"

    public var id: String { rawValue }
}

public struct CuratedSkillPack: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let slashCommand: String
    public let title: String
    public let summary: String
    public let category: SkillHubCategory
    public let sourceLabel: String
    public let instruction: String

    public init(
        id: String,
        slashCommand: String,
        title: String,
        summary: String,
        category: SkillHubCategory,
        sourceLabel: String = "3012 Curated",
        instruction: String
    ) {
        let normalized = slashCommand.hasPrefix("/") ? slashCommand : "/\(slashCommand)"
        self.id = id
        self.slashCommand = normalized.lowercased()
        self.title = title
        self.summary = summary
        self.category = category
        self.sourceLabel = sourceLabel
        self.instruction = instruction
    }

    public static let catalog: [CuratedSkillPack] = [
        CuratedSkillPack(
            id: "hub.swiftui-arch",
            slashCommand: "/swiftui",
            title: "SwiftUI iOS 15+ Architect",
            summary: "Tối ưu kiến trúc SwiftUI/UIKit tương thích iOS 15+, tránh retain cycle và giật UI.",
            category: .architecture,
            instruction: "Review or implement SwiftUI/UIKit code with strict iOS 15.0 compatibility, @MainActor safety, zero retain cycles, clean state ownership, and minimal re-renders."
        ),
        CuratedSkillPack(
            id: "hub.perf",
            slashCommand: "/perf",
            title: "Performance & Memory Profiler",
            summary: "Tìm điểm nghẽn O(N^2), rò rỉ RAM, tải thừa trên main thread và đề xuất bản vá.",
            category: .debugging,
            instruction: "Analyze algorithmic complexity, main-thread I/O blocking, unbounded caches, and memory allocations. Propose targeted <file_patch> optimizations with clear complexity analysis."
        ),
        CuratedSkillPack(
            id: "hub.api",
            slashCommand: "/api",
            title: "REST / GraphQL API Designer",
            summary: "Thiết kế endpoint chuẩn status code, phân trang, validation, rate limit và OpenAPI.",
            category: .database,
            instruction: "Design or audit HTTP APIs for clean resource modeling, strict input validation, idempotency, proper HTTP status codes, pagination, and backwards compatibility."
        ),
        CuratedSkillPack(
            id: "hub.sql",
            slashCommand: "/sql",
            title: "SQLite & PostgreSQL Optimizer",
            summary: "Tối ưu câu truy vấn SQL, đánh index hợp lý, tránh N+1 và SQL injection.",
            category: .database,
            instruction: "Inspect SQL queries and schemas for missing composite indexes, N+1 query loops, unsafe string interpolation, and lock contention. Return parameterized SQL and migration scripts."
        ),
        CuratedSkillPack(
            id: "hub.pr-review",
            slashCommand: "/review",
            title: "Senior PR Code Reviewer",
            summary: "Soi diff như tech lead: bug logic, race condition, edge case, độ dễ bảo trì.",
            category: .devops,
            instruction: "Act as a strict senior code reviewer. Prioritize correctness bugs, concurrency races, security flaws, and silent failure paths over style nitpicks. Cite exact lines."
        ),
        CuratedSkillPack(
            id: "hub.wcag",
            slashCommand: "/a11y",
            title: "Mobile & Web Accessibility",
            summary: "Kiểm tra độ tương phản, VoiceOver/ARIA, vùng chạm tối thiểu 44pt và bàn phím.",
            category: .frontend,
            instruction: "Audit UI components for WCAG 2.2 AA contrast, semantic ARIA/accessibilityLabel support, touch target sizing, keyboard focus order, and Dynamic Type resilience."
        ),
        CuratedSkillPack(
            id: "hub.regex",
            slashCommand: "/regex",
            title: "Safe Regex & Parser Engineer",
            summary: "Viết regex chống ReDoS, kèm bảng giải thích từng nhóm bắt và test case biên.",
            category: .debugging,
            instruction: "Craft linear-time regular expressions or state-machine parsers immune to catastrophic backtracking (ReDoS). Include positive and negative edge-case tests."
        ),
        CuratedSkillPack(
            id: "hub.ci",
            slashCommand: "/ci",
            title: "GitHub Actions & Docker Fixer",
            summary: "Chẩn đoán lỗi pipeline CI, cache, multi-stage Docker và bảo mật secrets.",
            category: .devops,
            instruction: "Diagnose CI/CD workflow and Dockerfile failures, eliminate flaky steps, pin action/runtime versions safely, and enforce least-privilege permissions."
        ),
        CuratedSkillPack(
            id: "hub.tdd",
            slashCommand: "/tdd",
            title: "TDD Red-Green-Refactor",
            summary: "Viết test đỏ trước, cài đặt tối thiểu cho xanh, rồi refactor sạch.",
            category: .testing,
            instruction: "Follow strict Test-Driven Development: first write failing tests capturing requirements and edge cases, then propose the minimal implementation to pass all assertions cleanly."
        ),
        CuratedSkillPack(
            id: "hub.threat",
            slashCommand: "/threat",
            title: "Threat Model & Auth Hardener",
            summary: "Phân tích mô hình đe dọa STRIDE cho luồng đăng nhập, token, upload và SSRF.",
            category: .security,
            instruction: "Perform a focused threat review on authentication, session tokens, file uploads, symlink traversal, and SSRF surfaces; propose concrete defenses without breaking UX."
        )
    ]
}

/// Pure-Swift `.3012/skills/*.md` workspace skill loader and serializer.
public enum SkillHubCore {
    public static func parseWorkspaceSkillMarkdown(fileName: String, content: String) -> CuratedSkillPack? {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let stem = (fileName as NSString).deletingPathExtension
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        var slash = "/\(stem.isEmpty ? "skill" : stem)"
        var title = stem.isEmpty ? "Workspace Skill" : stem
        var summary = ""
        var category: SkillHubCategory = .architecture
        var bodyLines: [String] = []

        let lines = normalized.components(separatedBy: "\n")
        var idx = 0
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let closingIdx = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for fmIdx in 1..<closingIdx {
                let line = lines[fmIdx].trimmingCharacters(in: .whitespaces)
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                switch key {
                case "command", "slash":
                    if !val.isEmpty { slash = val.hasPrefix("/") ? val : "/\(val)" }
                case "title", "name":
                    if !val.isEmpty { title = val }
                case "summary", "description":
                    summary = val
                case "category":
                    if let matched = SkillHubCategory.allCases.first(where: { $0.rawValue.lowercased() == val.lowercased() }) {
                        category = matched
                    }
                default:
                    break
                }
            }
            idx = closingIdx + 1
        }

        if idx < lines.count {
            bodyLines = Array(lines[idx...])
        }
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        if summary.isEmpty {
            summary = String(body.prefix(80))
        }

        return CuratedSkillPack(
            id: "ws.\(fileName)",
            slashCommand: slash,
            title: title,
            summary: summary,
            category: category,
            sourceLabel: ".3012/skills/\(fileName)",
            instruction: body
        )
    }

    public static func renderWorkspaceSkillMarkdown(skill: CuratedSkillPack) -> String {
        """
        ---
        command: \(skill.slashCommand)
        title: \(skill.title)
        summary: \(skill.summary)
        category: \(skill.category.rawValue)
        ---

        \(skill.instruction)
        """
    }
}
