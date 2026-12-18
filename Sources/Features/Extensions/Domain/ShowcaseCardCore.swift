import Foundation

public struct ShowcaseLanguageStat: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let language: String
    public let fileCount: Int
    public let lineCount: Int
    public let percentage: Double

    public init(
        id: String,
        language: String,
        fileCount: Int,
        lineCount: Int,
        percentage: Double
    ) {
        self.id = id
        self.language = language
        self.fileCount = fileCount
        self.lineCount = lineCount
        self.percentage = percentage
    }
}

public struct ProjectShowcaseStats: Codable, Equatable, Sendable {
    public let projectName: String
    public let totalFiles: Int
    public let totalLines: Int
    public let languages: [ShowcaseLanguageStat]
    public let topLevelEntries: [String]
    public let highlights: [String]

    public init(
        projectName: String,
        totalFiles: Int,
        totalLines: Int,
        languages: [ShowcaseLanguageStat],
        topLevelEntries: [String],
        highlights: [String]
    ) {
        self.projectName = projectName
        self.totalFiles = totalFiles
        self.totalLines = totalLines
        self.languages = languages
        self.topLevelEntries = topLevelEntries
        self.highlights = highlights
    }
}

public enum ShowcasePostStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case githubReadme
    case linkedIn
    case xThread
    case releaseChangelog

    public var id: String { rawValue }
}

public enum ShowcaseCardCore {
    public static let ignoredShowcaseComponents: Set<String> = [
        ".git", ".ssh", ".aws", ".3012", ".3012meta", ".externalmirror",
        "node_modules", ".build", "deriveddata", "pods", "target", ".venv", "venv"
    ]

    public static func isAllowedShowcaseRelativePath(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty,
              !ecosystemContainsControlOrNewline(rawPath),
              rawPath.trimmingCharacters(in: .whitespacesAndNewlines) == rawPath,
              AgentFilePatchEngine.isSafeRelativePath(rawPath),
              !AgentContextSecretGuard.isSensitivePath(rawPath) else {
            return false
        }
        let cleaned = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            let lower = part.lowercased()
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
            if ignoredShowcaseComponents.contains(lower) || lower.hasPrefix(".env") {
                return false
            }
        }
        return true
    }

    public static func analyzeWorkspaceFiles(
        _ files: [(relativePath: String, lineCount: Int)],
        projectName: String
    ) -> ProjectShowcaseStats {
        let trimmedProject = projectName
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeProjectName = trimmedProject.isEmpty ? "Untitled Project" : String(trimmedProject.prefix(80))

        var totalFiles = 0
        var totalLines = 0
        var langBuckets: [String: (displayName: String, fileCount: Int, lineCount: Int)] = [:]
        var topLevelMap: [String: String] = [:]
        var hasTests = false
        var hasDocker = false
        var hasWorkflows = false
        var hasManifest = false

        for entry in files {
            guard isAllowedShowcaseRelativePath(entry.relativePath) else { continue }
            let cleanedPath = entry.relativePath.hasPrefix("./")
                ? String(entry.relativePath.dropFirst(2))
                : entry.relativePath
            let safeLines = max(0, entry.lineCount)

            totalFiles = saturatingAdd(totalFiles, 1)
            totalLines = saturatingAdd(totalLines, safeLines)

            let displayLang = detectLanguageName(forRelativePath: cleanedPath)
            let langKey = displayLang.lowercased()
            if var existing = langBuckets[langKey] {
                existing.fileCount = saturatingAdd(existing.fileCount, 1)
                existing.lineCount = saturatingAdd(existing.lineCount, safeLines)
                langBuckets[langKey] = existing
            } else {
                langBuckets[langKey] = (displayName: displayLang, fileCount: 1, lineCount: safeLines)
            }

            let parts = cleanedPath.split(separator: "/", omittingEmptySubsequences: true)
            if let first = parts.first {
                let firstStr = String(first)
                let firstLower = firstStr.lowercased()
                if topLevelMap[firstLower] == nil {
                    topLevelMap[firstLower] = firstStr
                }
                if firstLower == "tests" || firstLower == "test" || firstLower == "__tests__" {
                    hasTests = true
                }
                if firstLower == ".github" {
                    hasWorkflows = true
                }
            }
            if let fileName = parts.last?.lowercased() {
                if fileName == "dockerfile" || fileName.hasPrefix("docker-compose") {
                    hasDocker = true
                }
                if fileName == "package.json" || fileName == "package.swift" || fileName == "cargo.toml"
                    || fileName == "pyproject.toml" || fileName == "requirements.txt" || fileName == "project.yml"
                    || fileName == "go.mod" {
                    hasManifest = true
                }
                if fileName.contains("test.") || fileName.hasSuffix("tests.swift") || fileName.hasPrefix("test_") {
                    hasTests = true
                }
            }
        }

        let sortedLanguages: [ShowcaseLanguageStat] = langBuckets.map { key, bucket in
            let pct: Double
            if totalLines > 0 {
                pct = min(100.0, max(0.0, (Double(bucket.lineCount) / Double(totalLines)) * 100.0))
            } else if totalFiles > 0 {
                pct = min(100.0, max(0.0, (Double(bucket.fileCount) / Double(totalFiles)) * 100.0))
            } else {
                pct = 0.0
            }
            return ShowcaseLanguageStat(
                id: key,
                language: bucket.displayName,
                fileCount: bucket.fileCount,
                lineCount: bucket.lineCount,
                percentage: pct
            )
        }.sorted { lhs, rhs in
            if lhs.lineCount != rhs.lineCount { return lhs.lineCount > rhs.lineCount }
            if lhs.fileCount != rhs.fileCount { return lhs.fileCount > rhs.fileCount }
            return lhs.id < rhs.id
        }

        let topLevelEntries = Array(
            topLevelMap.values
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                .prefix(24)
        )

        var highlights: [String] = []
        highlights.append("\(totalFiles) source file\(totalFiles == 1 ? "" : "s") • \(formatCompactInt(totalLines)) lines of code")
        if !sortedLanguages.isEmpty {
            let stackSummary = sortedLanguages.prefix(3).map { stat in
                "\(stat.language) (\(String(format: "%.0f", stat.percentage))%)"
            }.joined(separator: ", ")
            highlights.append("Primary stack: \(stackSummary)")
        }
        if hasTests {
            highlights.append("Includes automated test suite")
        }
        if hasWorkflows {
            highlights.append("CI/CD workflows configured")
        }
        if hasDocker {
            highlights.append("Containerized with Docker")
        }
        if hasManifest {
            highlights.append("Reproducible dependency manifest included")
        }

        return ProjectShowcaseStats(
            projectName: safeProjectName,
            totalFiles: totalFiles,
            totalLines: totalLines,
            languages: sortedLanguages,
            topLevelEntries: topLevelEntries,
            highlights: highlights
        )
    }

    public static func generateMermaidArchitecture(
        projectName: String,
        relativePaths: [String],
        maxNodes: Int = 24
    ) -> String {
        let cappedMaxNodes = min(48, max(1, maxNodes))
        let rootLabel = sanitizeMermaidLabel(projectName)
        var lines: [String] = [
            "flowchart LR",
            "    root[\"\(rootLabel)\"]"
        ]

        var allowedPaths: [String] = []
        var seenLower: Set<String> = []
        for raw in relativePaths {
            guard isAllowedShowcaseRelativePath(raw) else { continue }
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            if seenLower.insert(clean.lowercased()).inserted {
                allowedPaths.append(clean)
            }
        }
        allowedPaths.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        guard !allowedPaths.isEmpty else {
            lines.append("    empty[\"Workspace Ready\"]")
            lines.append("    root --> empty")
            return lines.joined(separator: "\n")
        }

        var dirOrder: [String] = []
        var dirChildren: [String: [String]] = [:]
        var rootFiles: [String] = []

        for path in allowedPaths {
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            if parts.count == 1 {
                rootFiles.append(String(first))
            } else {
                let dir = String(first)
                if dirChildren[dir] == nil {
                    dirOrder.append(dir)
                    dirChildren[dir] = []
                }
                let leaf = parts.dropFirst().joined(separator: "/")
                dirChildren[dir]?.append(leaf)
            }
        }

        var nodeBudget = cappedMaxNodes - 1 // root uses 1 node
        var nodeCounter = 0

        for dir in dirOrder {
            if nodeBudget <= 0 { break }
            let dirID = "n\(nodeCounter)"
            nodeCounter += 1
            nodeBudget -= 1
            let dirLabel = sanitizeMermaidLabel(dir)
            lines.append("    \(dirID)[\"\(dirLabel)\"]")
            lines.append("    root --> \(dirID)")

            let children = dirChildren[dir] ?? []
            for child in children.prefix(3) {
                if nodeBudget <= 0 { break }
                let fileID = "n\(nodeCounter)"
                nodeCounter += 1
                nodeBudget -= 1
                let childLabel = sanitizeMermaidLabel(child)
                lines.append("    \(fileID)[\"\(childLabel)\"]")
                lines.append("    \(dirID) --> \(fileID)")
            }
        }

        for file in rootFiles {
            if nodeBudget <= 0 { break }
            let fileID = "n\(nodeCounter)"
            nodeCounter += 1
            nodeBudget -= 1
            let fileLabel = sanitizeMermaidLabel(file)
            lines.append("    \(fileID)[\"\(fileLabel)\"]")
            lines.append("    root --> \(fileID)")
        }

        return lines.joined(separator: "\n")
    }

    public static func generateMarkdown(
        stats: ProjectShowcaseStats,
        style: ShowcasePostStyle,
        versionTag: String,
        tagline: String,
        mermaidDiagram: String
    ) -> String {
        let cleanVersion = versionTag
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let version = cleanVersion.isEmpty ? "v1.0.0" : cleanVersion

        let cleanTagline = tagline
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTagline = cleanTagline.isEmpty
            ? "Built and shipped directly from 3012 Mobile IDE."
            : cleanTagline

        let topLangsInline = stats.languages.prefix(4).map {
            "\($0.language) \(String(format: "%.0f", $0.percentage))%"
        }.joined(separator: " • ")

        switch style {
        case .githubReadme:
            var out: [String] = []
            out.append("# \(stats.projectName) `\(version)`")
            out.append("")
            out.append("> \(resolvedTagline)")
            out.append("")
            out.append("## Snapshot")
            out.append("- **Files:** \(stats.totalFiles)")
            out.append("- **Lines of Code:** \(formatCompactInt(stats.totalLines))")
            if !topLangsInline.isEmpty {
                out.append("- **Stack:** \(topLangsInline)")
            }
            out.append("")
            if !stats.languages.isEmpty {
                out.append("## Language Breakdown")
                out.append("| Language | Files | Lines | Share |")
                out.append("| --- | ---: | ---: | ---: |")
                for stat in stats.languages.prefix(8) {
                    out.append("| \(stat.language) | \(stat.fileCount) | \(stat.lineCount) | \(String(format: "%.1f", stat.percentage))% |")
                }
                out.append("")
            }
            if !stats.highlights.isEmpty {
                out.append("## Highlights")
                for h in stats.highlights {
                    out.append("- \(h)")
                }
                out.append("")
            }
            if !mermaidDiagram.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append("## Architecture")
                out.append("```mermaid")
                out.append(mermaidDiagram)
                out.append("```")
                out.append("")
            }
            out.append("_Generated with 3012 Mobile IDE._")
            return out.joined(separator: "\n")

        case .linkedIn:
            var out: [String] = []
            out.append("Shipping \(stats.projectName) \(version) today.")
            out.append("")
            out.append(resolvedTagline)
            out.append("")
            out.append("Engineering snapshot:")
            for h in stats.highlights {
                out.append("- \(h)")
            }
            if !stats.topLevelEntries.isEmpty {
                out.append("- Core modules: \(stats.topLevelEntries.prefix(6).joined(separator: ", "))")
            }
            out.append("")
            out.append("Built on mobile with 3012 IDE.")
            out.append("#OpenSource #SoftwareEngineering #MobileIDE #BuildInPublic")
            return out.joined(separator: "\n")

        case .xThread:
            var tweets: [String] = []
            tweets.append("1/ Just shipped \(stats.projectName) \(version) — \(resolvedTagline)")
            let stackPart = topLangsInline.isEmpty ? "Clean modular codebase" : topLangsInline
            tweets.append("2/ By the numbers: \(stats.totalFiles) files, \(formatCompactInt(stats.totalLines)) LOC. Stack: \(stackPart).")
            if !stats.highlights.isEmpty {
                let bullets = stats.highlights.prefix(3).map { "• \($0)" }.joined(separator: "\n")
                tweets.append("3/ What is inside:\n\(bullets)")
            }
            let modulesLine = stats.topLevelEntries.isEmpty
                ? "Ready to clone and run."
                : "Top modules: \(stats.topLevelEntries.prefix(5).joined(separator: ", "))."
            tweets.append("4/ \(modulesLine) Built on iOS with 3012 Mobile IDE.")
            return tweets.joined(separator: "\n\n")

        case .releaseChangelog:
            var out: [String] = []
            out.append("## [\(version)] - \(stats.projectName)")
            out.append("")
            out.append("### Summary")
            out.append(resolvedTagline)
            out.append("")
            out.append("### Highlights")
            for h in stats.highlights {
                out.append("- \(h)")
            }
            if !stats.topLevelEntries.isEmpty {
                out.append("")
                out.append("### Modules Included")
                for mod in stats.topLevelEntries.prefix(12) {
                    out.append("- `\(mod)`")
                }
            }
            if !mermaidDiagram.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append("")
                out.append("### Architecture Map")
                out.append("```mermaid")
                out.append(mermaidDiagram)
                out.append("```")
            }
            return out.joined(separator: "\n")
        }
    }

    private static func saturatingAdd(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if overflow {
            return b >= 0 ? Int.max : Int.min
        }
        return sum
    }

    private static func detectLanguageName(forRelativePath path: String) -> String {
        let fileName = (path as NSString).lastPathComponent.lowercased()
        if fileName == "dockerfile" || fileName.hasPrefix("dockerfile.") {
            return "Docker"
        }
        if fileName == "makefile" {
            return "Makefile"
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "Swift"
        case "ts", "tsx", "mts", "cts": return "TypeScript"
        case "js", "jsx", "mjs", "cjs": return "JavaScript"
        case "py", "pyw": return "Python"
        case "cpp", "cc", "cxx", "hpp", "hh": return "C++"
        case "c", "h": return "C"
        case "rs": return "Rust"
        case "go": return "Go"
        case "html", "htm": return "HTML"
        case "css", "scss", "sass", "less": return "CSS"
        case "json": return "JSON"
        case "md", "markdown": return "Markdown"
        case "yml", "yaml": return "YAML"
        case "sh", "bash", "zsh", "fish": return "Shell"
        case "sql": return "SQL"
        case "kt", "kts": return "Kotlin"
        case "java": return "Java"
        case "rb": return "Ruby"
        case "php": return "PHP"
        case "toml": return "TOML"
        case "xml", "plist": return "XML"
        default: return "Other"
        }
    }

    public static func sanitizeMermaidLabel(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "-->", with: " ")
            .replacingOccurrences(of: "--", with: "-")
        let forbidden = CharacterSet(charactersIn: "\"'`[](){}<>#;|\\\r\n\t")
        cleaned = cleaned.unicodeScalars.map { scalar -> String in
            let v = scalar.value
            if forbidden.contains(scalar) || v < 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 {
                return " "
            }
            return String(scalar)
        }.joined()
        let collapsed = cleaned
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
        let bounded = String(collapsed.prefix(48))
        return bounded.isEmpty ? "item" : bounded
    }

    private static func formatCompactInt(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return "\(value)"
    }
}
