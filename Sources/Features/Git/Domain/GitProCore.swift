import Foundation

// MARK: - #16 Visual Git Commit Graph

public struct GitGraphCommit: Identifiable, Equatable, Sendable {
    public var id: String { sha }
    public let sha: String
    public let shortSHA: String
    public let parents: [String]
    public let author: String
    public let relativeDate: String
    public let subject: String
    public let refs: [String]
    public let lane: Int
    public let parentLanes: [Int]

    public init(
        sha: String,
        shortSHA: String,
        parents: [String],
        author: String,
        relativeDate: String,
        subject: String,
        refs: [String],
        lane: Int,
        parentLanes: [Int]
    ) {
        self.sha = sha
        self.shortSHA = shortSHA
        self.parents = parents
        self.author = author
        self.relativeDate = relativeDate
        self.subject = subject
        self.refs = refs
        self.lane = lane
        self.parentLanes = parentLanes
    }
}

enum GitPushReceipt {
    static func matches(_ data: Data, branch: String, sha: String) -> Bool {
        guard sha.utf8.count == 40, sha.allSatisfy({ $0.isHexDigit }),
              let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["ref"] as? String == "refs/heads/" + branch,
              let object = response["object"] as? [String: Any],
              object["type"] as? String == "commit" else { return false }
        return object["sha"] as? String == sha
    }
}

public enum GitGraphCore {
    public static func isValidCommitSHA(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 7, trimmed.count <= 40 else { return false }
        for scalar in trimmed.unicodeScalars {
            let isHex = (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 70)
                || (scalar.value >= 97 && scalar.value <= 102)
            if !isHex { return false }
        }
        return true
    }

    public static func gitLogCommand(limit: Int = 40) -> String {
        let clamped = max(1, min(limit, 500))
        return "git log -n \(clamped) --topo-order --decorate=short --format='%H%x1f%P%x1f%an%x1f%ar%x1f%D%x1f%s'"
    }

    public static func parseAndLayout(logOutput: String) -> [GitGraphCommit] {
        let normalized = logOutput.replacingOccurrences(of: "\r\n", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        struct RawCommit {
            let sha: String
            let parents: [String]
            let author: String
            let relativeDate: String
            let refs: [String]
            let subject: String
        }

        var parsed: [RawCommit] = []
        for line in rawLines {
            guard !line.isEmpty else { continue }
            let fields = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { continue }
            let sha = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sha.isEmpty else { continue }
            let parents = fields[1]
                .split(separator: " ", omittingEmptySubsequences: true)
                .map(String.init)
            let author = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let relativeDate = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            let refs = fields[4]
                .split(separator: ",", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let subject = fields.count > 6 ? fields[5...].joined(separator: " ") : fields[5]
            parsed.append(RawCommit(
                sha: sha,
                parents: parents,
                author: author.isEmpty ? "Unknown" : author,
                relativeDate: relativeDate,
                refs: refs,
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }

        // Deterministic topological swim-lane allocator.
        // Invariant: each pending parent SHA occupies at most one active lane,
        // so every edge (commit.lane -> parentLane) lands on the exact lane of its parent.
        var activeLanes: [String?] = []
        var laidOut: [GitGraphCommit] = []
        laidOut.reserveCapacity(parsed.count)

        func allocateFreeLane(for sha: String) -> Int {
            if let existing = activeLanes.firstIndex(where: { $0 == sha }) {
                return existing
            }
            if let freeIdx = activeLanes.firstIndex(where: { $0 == nil }) {
                activeLanes[freeIdx] = sha
                return freeIdx
            }
            activeLanes.append(sha)
            return activeLanes.count - 1
        }

        for raw in parsed {
            let lane: Int
            if let existing = activeLanes.firstIndex(where: { $0 == raw.sha }) {
                lane = existing
            } else if let freeIdx = activeLanes.firstIndex(where: { $0 == nil }) {
                lane = freeIdx
                activeLanes[freeIdx] = raw.sha
            } else {
                lane = activeLanes.count
                activeLanes.append(raw.sha)
            }

            // Clear any accidental duplicates and vacate current lane before assigning parents
            for idx in activeLanes.indices where activeLanes[idx] == raw.sha {
                activeLanes[idx] = nil
            }

            var parentLanes: [Int] = []
            parentLanes.reserveCapacity(raw.parents.count)

            for (parentIdx, parentSHA) in raw.parents.enumerated() {
                if let existing = activeLanes.firstIndex(where: { $0 == parentSHA }) {
                    parentLanes.append(existing)
                } else if parentIdx == 0 && activeLanes[lane] == nil {
                    activeLanes[lane] = parentSHA
                    parentLanes.append(lane)
                } else {
                    let newLane = allocateFreeLane(for: parentSHA)
                    parentLanes.append(newLane)
                }
            }

            while let last = activeLanes.last, last == nil {
                activeLanes.removeLast()
            }

            laidOut.append(GitGraphCommit(
                sha: raw.sha,
                shortSHA: String(raw.sha.prefix(7)),
                parents: raw.parents,
                author: raw.author,
                relativeDate: raw.relativeDate,
                subject: raw.subject,
                refs: raw.refs,
                lane: lane,
                parentLanes: parentLanes
            ))
        }

        return laidOut
    }

    public static func buildFallbackFromLocalSnapshots(
        entries: [(id: String, timestamp: Date, label: String)]
    ) -> [GitGraphCommit] {
        guard !entries.isEmpty else { return [] }
        let sorted = entries.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp > rhs.timestamp
            }
            return lhs.id > rhs.id
        }
        let now = Date()
        var commits: [GitGraphCommit] = []
        commits.reserveCapacity(sorted.count)

        for (index, entry) in sorted.enumerated() {
            let cleanID = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let sha = cleanID.isEmpty ? "local-\(index)" : cleanID
            let nextParent: [String]
            let nextParentLanes: [Int]
            if index + 1 < sorted.count {
                let parentID = sorted[index + 1].id.trimmingCharacters(in: .whitespacesAndNewlines)
                nextParent = [parentID.isEmpty ? "local-\(index + 1)" : parentID]
                nextParentLanes = [0]
            } else {
                nextParent = []
                nextParentLanes = []
            }
            let subject = entry.label.trimmingCharacters(in: .whitespacesAndNewlines)
            commits.append(GitGraphCommit(
                sha: sha,
                shortSHA: String(sha.prefix(7)),
                parents: nextParent,
                author: "Local Snapshot",
                relativeDate: formatRelativeAge(from: entry.timestamp, now: now),
                subject: subject.isEmpty ? "Snapshot" : subject,
                refs: index == 0 ? ["HEAD -> local"] : [],
                lane: 0,
                parentLanes: nextParentLanes
            ))
        }
        return commits
    }

    private static func formatRelativeAge(from date: Date, now: Date) -> String {
        let rawDelta = now.timeIntervalSince(date)
        guard rawDelta.isFinite, rawDelta > 0 else { return "just now" }
        let delta = Int(min(rawDelta, Double(365 * 100 * 86_400)))
        if delta < 60 { return "just now" }
        if delta < 3600 { return "\(delta / 60)m ago" }
        if delta < 86_400 { return "\(delta / 3600)h ago" }
        return "\(delta / 86_400)d ago"
    }
}

// MARK: - #17 Inline Git Blame & Timeline Version Compare

public struct GitBlameLine: Identifiable, Equatable, Sendable {
    public var id: Int { lineNumber }
    public let lineNumber: Int
    public let shortSHA: String
    public let author: String
    public let timestamp: Date?
    public let summary: String
    public let codeLine: String

    public init(
        lineNumber: Int,
        shortSHA: String,
        author: String,
        timestamp: Date?,
        summary: String,
        codeLine: String
    ) {
        self.lineNumber = lineNumber
        self.shortSHA = shortSHA
        self.author = author
        self.timestamp = timestamp
        self.summary = summary
        self.codeLine = codeLine
    }
}

public enum GitBlameCore {
    public static func parsePorcelainBlame(_ output: String) -> [GitBlameLine] {
        let normalized = output.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        struct CommitMeta {
            var author: String
            var timestamp: Date?
            var summary: String
        }

        var cache: [String: CommitMeta] = [:]
        var result: [GitBlameLine] = []

        var currentSHA: String? = nil
        var currentLineNumber: Int = 0
        var currentAuthor: String? = nil
        var currentTimestamp: Date? = nil
        var currentSummary: String? = nil

        for line in lines {
            if let sha = currentSHA {
                if line.hasPrefix("\t") {
                    let cached = cache[sha]
                    let resolvedAuthor = currentAuthor ?? cached?.author ?? "Unknown"
                    let resolvedTimestamp = currentTimestamp ?? cached?.timestamp
                    let resolvedSummary = currentSummary ?? cached?.summary ?? ""
                    cache[sha] = CommitMeta(
                        author: resolvedAuthor,
                        timestamp: resolvedTimestamp,
                        summary: resolvedSummary
                    )
                    result.append(GitBlameLine(
                        lineNumber: currentLineNumber,
                        shortSHA: String(sha.prefix(7)),
                        author: resolvedAuthor,
                        timestamp: resolvedTimestamp,
                        summary: resolvedSummary,
                        codeLine: String(line.dropFirst())
                    ))
                    currentSHA = nil
                    currentAuthor = nil
                    currentTimestamp = nil
                    currentSummary = nil
                } else if line.hasPrefix("author ") {
                    currentAuthor = String(line.dropFirst("author ".count))
                } else if line.hasPrefix("author-time ") {
                    let rawSeconds = String(line.dropFirst("author-time ".count))
                        .trimmingCharacters(in: .whitespaces)
                    if let epoch = TimeInterval(rawSeconds) {
                        currentTimestamp = Date(timeIntervalSince1970: epoch)
                    }
                } else if line.hasPrefix("summary ") {
                    currentSummary = String(line.dropFirst("summary ".count))
                }
            } else {
                guard !line.isEmpty else { continue }
                let tokens = line.split(separator: " ", omittingEmptySubsequences: true)
                guard tokens.count >= 3 else { continue }
                let candidateSHA = String(tokens[0])
                guard GitGraphCore.isValidCommitSHA(candidateSHA),
                      let finalLine = Int(tokens[2]),
                      finalLine > 0 else {
                    continue
                }
                currentSHA = candidateSHA
                currentLineNumber = finalLine
                currentAuthor = nil
                currentTimestamp = nil
                currentSummary = nil
            }
        }

        return result
    }

    public static func compareVersions(
        oldLabel: String,
        oldText: String,
        newLabel: String,
        newText: String
    ) -> (lines: [String], added: Int, removed: Int) {
        let (diffLines, added, removed) = BoundedLineDiff.preview(oldText: oldText, newText: newText)
        let header = ["--- \(oldLabel)", "+++ \(newLabel)"]
        return (lines: header + diffLines, added: added, removed: removed)
    }
}

// MARK: - #18 Git Stash Manager & .gitignore Template Generator

public struct GitStashEntry: Identifiable, Equatable, Sendable {
    public var id: String { ref }
    public let ref: String
    public let branch: String
    public let message: String

    public init(ref: String, branch: String, message: String) {
        self.ref = ref
        self.branch = branch
        self.message = message
    }
}

public struct GitIgnorePreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let category: String
    public let patterns: [String]

    public init(id: String, name: String, category: String, patterns: [String]) {
        self.id = id
        self.name = name
        self.category = category
        self.patterns = patterns
    }
}

public enum GitStashAndIgnoreCore {
    public static func isValidStashRef(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("stash@{"), trimmed.hasSuffix("}") else { return false }
        let innerStart = trimmed.index(trimmed.startIndex, offsetBy: "stash@{".count)
        let innerEnd = trimmed.index(before: trimmed.endIndex)
        guard innerStart < innerEnd else { return false }
        let digits = trimmed[innerStart..<innerEnd]
        return digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func parseStashList(_ output: String) -> [GitStashEntry] {
        let normalized = output.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var entries: [GitStashEntry] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let firstColon = line.firstIndex(of: ":") else { continue }
            let ref = String(line[..<firstColon]).trimmingCharacters(in: .whitespaces)
            guard isValidStashRef(ref) else { continue }

            let afterColon = line[line.index(after: firstColon)...].trimmingCharacters(in: .whitespaces)
            var branch = ""
            var message = afterColon

            if afterColon.hasPrefix("WIP on ") {
                let tail = String(afterColon.dropFirst("WIP on ".count))
                if let sep = tail.firstIndex(of: ":") {
                    branch = String(tail[..<sep]).trimmingCharacters(in: .whitespaces)
                    message = String(tail[tail.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    branch = tail
                    message = ""
                }
            } else if afterColon.hasPrefix("On ") {
                let tail = String(afterColon.dropFirst("On ".count))
                if let sep = tail.firstIndex(of: ":") {
                    branch = String(tail[..<sep]).trimmingCharacters(in: .whitespaces)
                    message = String(tail[tail.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    branch = tail
                    message = ""
                }
            }

            entries.append(GitStashEntry(ref: ref, branch: branch, message: message))
        }
        return entries
    }

    public static let presets: [GitIgnorePreset] = [
        // Mobile & Apple (8)
        GitIgnorePreset(
            id: "swift",
            name: "Swift / SPM",
            category: "Mobile & Apple",
            patterns: [".build/", ".swiftpm/", "Packages/", "Package.pins", "*.xcodeproj/xcuserdata/", "*.xcworkspace/xcuserdata/"]
        ),
        GitIgnorePreset(
            id: "xcode",
            name: "Xcode / iOS / macOS",
            category: "Mobile & Apple",
            patterns: ["DerivedData/", "*.xcuserstate", "*.moved-aside", "*.pbxuser", "*.mode1v3", "*.mode2v3", "*.perspectivev3", "*.ipa", "*.dSYM.zip", "*.dSYM", "xcuserdata/"]
        ),
        GitIgnorePreset(
            id: "cocoapods",
            name: "CocoaPods",
            category: "Mobile & Apple",
            patterns: ["Pods/", "*.xcworkspace/xcshareddata/swiftpm/Package.resolved"]
        ),
        GitIgnorePreset(
            id: "carthage",
            name: "Carthage",
            category: "Mobile & Apple",
            patterns: ["Carthage/Build/", "Carthage/Checkouts/"]
        ),
        GitIgnorePreset(
            id: "flutter",
            name: "Flutter / Dart",
            category: "Mobile & Apple",
            patterns: [".dart_tool/", ".flutter-plugins", ".flutter-plugins-dependencies", ".packages", "build/", "*.g.dart", "*.freezed.dart"]
        ),
        GitIgnorePreset(
            id: "android",
            name: "Kotlin / Android",
            category: "Mobile & Apple",
            patterns: ["*.apk", "*.aab", "*.ap_", "*.dex", "local.properties", ".gradle/", "captures/", ".externalNativeBuild/", ".cxx/"]
        ),
        GitIgnorePreset(
            id: "react-native",
            name: "React Native / Expo",
            category: "Mobile & Apple",
            patterns: [".expo/", ".expo-shared/", "web-build/", "*.jks", "*.keystore", "ios/Pods/", "android/.gradle/", "metro-health-check*"]
        ),
        GitIgnorePreset(
            id: "theos",
            name: "Theos (iOS Tweaks)",
            category: "Mobile & Apple",
            patterns: [".theos/", "packages/", "*.deb", "obj/", ".dragon/"]
        ),

        // Web & JavaScript (11)
        GitIgnorePreset(
            id: "node",
            name: "Node.js / JS / TS",
            category: "Web & JS",
            patterns: ["node_modules/", "npm-debug.log*", "yarn-debug.log*", "yarn-error.log*", "pnpm-debug.log*", ".npm/", "dist/", "coverage/", "*.tsbuildinfo"]
        ),
        GitIgnorePreset(
            id: "react",
            name: "React",
            category: "Web & JS",
            patterns: ["build/", ".eslintcache", ".env.local", ".env.development.local", ".env.test.local", ".env.production.local"]
        ),
        GitIgnorePreset(
            id: "nextjs",
            name: "Next.js",
            category: "Web & JS",
            patterns: [".next/", "out/", ".vercel/", "next-env.d.ts"]
        ),
        GitIgnorePreset(
            id: "vue",
            name: "Vue.js",
            category: "Web & JS",
            patterns: ["dist/", "dist-ssr/", "*.local", ".vuepress/dist/"]
        ),
        GitIgnorePreset(
            id: "nuxt",
            name: "Nuxt.js",
            category: "Web & JS",
            patterns: [".nuxt/", ".output/", ".nitro/", ".cache/"]
        ),
        GitIgnorePreset(
            id: "svelte",
            name: "Svelte / SvelteKit",
            category: "Web & JS",
            patterns: [".svelte-kit/", "build/", "package/", ".env.*"]
        ),
        GitIgnorePreset(
            id: "astro",
            name: "Astro",
            category: "Web & JS",
            patterns: [".astro/", "dist/"]
        ),
        GitIgnorePreset(
            id: "angular",
            name: "Angular",
            category: "Web & JS",
            patterns: [".angular/cache/", "dist/", "tmp/", "out-tsc/", "bazel-out/"]
        ),
        GitIgnorePreset(
            id: "vite",
            name: "Vite",
            category: "Web & JS",
            patterns: ["dist/", "dist-ssr/", ".vite/", "*.local"]
        ),
        GitIgnorePreset(
            id: "bun",
            name: "Bun",
            category: "Web & JS",
            patterns: ["node_modules/", "*.bun.lockb.tmp", ".bun/"]
        ),
        GitIgnorePreset(
            id: "deno",
            name: "Deno",
            category: "Web & JS",
            patterns: [".deno/", "cov_profile/", "vendor/"]
        ),

        // Python & Data Science (6)
        GitIgnorePreset(
            id: "python",
            name: "Python",
            category: "Python",
            patterns: ["__pycache__/", "*.py[cod]", "*$py.class", ".venv/", "venv/", "ENV/", "*.egg-info/", ".pytest_cache/", ".mypy_cache/", ".ruff_cache/"]
        ),
        GitIgnorePreset(
            id: "django",
            name: "Django",
            category: "Python",
            patterns: ["*.log", "local_settings.py", "db.sqlite3", "db.sqlite3-journal", "staticfiles/", "media/"]
        ),
        GitIgnorePreset(
            id: "fastapi",
            name: "FastAPI",
            category: "Python",
            patterns: [".venv/", "__pycache__/", "*.sqlite", "*.db", ".env", ".pytest_cache/"]
        ),
        GitIgnorePreset(
            id: "flask",
            name: "Flask",
            category: "Python",
            patterns: ["instance/", ".webassets-cache", "*.pyc", ".flaskenv"]
        ),
        GitIgnorePreset(
            id: "jupyter",
            name: "Jupyter Notebooks",
            category: "Python",
            patterns: [".ipynb_checkpoints/", "*/.ipynb_checkpoints/*", ".jupyter/"]
        ),
        GitIgnorePreset(
            id: "poetry-conda",
            name: "Poetry / uv / Conda",
            category: "Python",
            patterns: [".conda/", ".uv/", "dist/", "wheels/", "pip-wheel-metadata/"]
        ),

        // Systems & Native (8)
        GitIgnorePreset(
            id: "rust",
            name: "Rust / Cargo",
            category: "Systems",
            patterns: ["target/", "**/*.rs.bk", "*.pdb"]
        ),
        GitIgnorePreset(
            id: "go",
            name: "Go",
            category: "Systems",
            patterns: ["*.exe", "*.exe~", "*.dll", "*.so", "*.dylib", "*.test", "*.out", "go.work", "go.work.sum"]
        ),
        GitIgnorePreset(
            id: "c",
            name: "C",
            category: "Systems",
            patterns: ["*.o", "*.obj", "*.a", "*.lib", "*.so", "*.dylib", "*.out", "*.d", "a.out"]
        ),
        GitIgnorePreset(
            id: "cpp",
            name: "C++",
            category: "Systems",
            patterns: ["*.o", "*.obj", "*.pch", "*.gch", "*.ilk", "*.pdb", "*.so", "*.dylib", "*.a", "*.exe", "build/"]
        ),
        GitIgnorePreset(
            id: "cmake",
            name: "CMake",
            category: "Systems",
            patterns: ["CMakeCache.txt", "CMakeFiles/", "CMakeScripts/", "cmake_install.cmake", "install_manifest.txt", "compile_commands.json", "CTestTestfile.cmake", "_deps/"]
        ),
        GitIgnorePreset(
            id: "zig",
            name: "Zig",
            category: "Systems",
            patterns: ["zig-cache/", ".zig-cache/", "zig-out/"]
        ),
        GitIgnorePreset(
            id: "nim",
            name: "Nim",
            category: "Systems",
            patterns: ["nimcache/", "*.nimble-link"]
        ),
        GitIgnorePreset(
            id: "bazel",
            name: "Bazel",
            category: "Systems",
            patterns: ["bazel-*", ".bazelrc.user"]
        ),

        // JVM & .NET (7)
        GitIgnorePreset(
            id: "java",
            name: "Java",
            category: "JVM & .NET",
            patterns: ["*.class", "*.log", "*.ctxt", ".mtj.tmp/", "*.jar", "*.war", "*.nar", "*.ear", "hs_err_pid*", "replay_pid*"]
        ),
        GitIgnorePreset(
            id: "maven",
            name: "Maven",
            category: "JVM & .NET",
            patterns: ["target/", "pom.xml.tag", "pom.xml.releaseBackup", "pom.xml.versionsBackup", "pom.xml.next", "release.properties"]
        ),
        GitIgnorePreset(
            id: "gradle",
            name: "Gradle",
            category: "JVM & .NET",
            patterns: [".gradle/", "build/", "!gradle/wrapper/gradle-wrapper.jar", ".gradletasknamecache"]
        ),
        GitIgnorePreset(
            id: "scala",
            name: "Scala / sbt",
            category: "JVM & .NET",
            patterns: ["target/", ".bloop/", ".metals/", ".bsp/", "project/project/", "project/target/"]
        ),
        GitIgnorePreset(
            id: "csharp",
            name: "C# / .NET",
            category: "JVM & .NET",
            patterns: ["bin/", "obj/", "*.user", "*.suo", "*.userosscache", "*.sln.docstates", ".vs/", "TestResults/", "packages/"]
        ),
        GitIgnorePreset(
            id: "spring",
            name: "Spring Boot",
            category: "JVM & .NET",
            patterns: ["target/", "build/", "application-local.yml", "application-local.properties", "*.log"]
        ),
        GitIgnorePreset(
            id: "clojure",
            name: "Clojure / Leiningen",
            category: "JVM & .NET",
            patterns: ["target/", "classes/", ".cpcache/", ".nrepl-port", ".lein-*"]
        ),

        // Backend, Scripting & Functional (9)
        GitIgnorePreset(
            id: "ruby",
            name: "Ruby",
            category: "Backend & Scripting",
            patterns: ["*.gem", "*.rbc", "/.config", "/coverage/", "/InstalledFiles", "/pkg/", "/spec/reports/", ".bundle/", "vendor/bundle/"]
        ),
        GitIgnorePreset(
            id: "rails",
            name: "Ruby on Rails",
            category: "Backend & Scripting",
            patterns: ["/log/*", "/tmp/*", "!/log/.keep", "!/tmp/.keep", "/storage/*", "/db/*.sqlite3", "/config/master.key", "/public/assets/"]
        ),
        GitIgnorePreset(
            id: "php",
            name: "PHP",
            category: "Backend & Scripting",
            patterns: ["vendor/", ".phpunit.result.cache", "phpunit.xml", "*.log", ".php-cs-fixer.cache"]
        ),
        GitIgnorePreset(
            id: "laravel",
            name: "Laravel",
            category: "Backend & Scripting",
            patterns: ["/vendor/", "/node_modules/", "/public/hot", "/public/storage", "/storage/*.key", ".env", ".env.backup", "Homestead.json", "Homestead.yaml"]
        ),
        GitIgnorePreset(
            id: "composer",
            name: "Composer",
            category: "Backend & Scripting",
            patterns: ["vendor/", "composer.phar"]
        ),
        GitIgnorePreset(
            id: "elixir",
            name: "Elixir / Phoenix",
            category: "Backend & Scripting",
            patterns: ["/_build/", "/cover/", "/deps/", "/doc/", "/.fetch", "erl_crash.dump", "*.ez", "*.beam", "/priv/static/assets/"]
        ),
        GitIgnorePreset(
            id: "haskell",
            name: "Haskell / Cabal / Stack",
            category: "Backend & Scripting",
            patterns: ["dist/", "dist-newstyle/", ".stack-work/", "*.hi", "*.o", ".ghc.environment.*"]
        ),
        GitIgnorePreset(
            id: "lua",
            name: "Lua / LuaRocks",
            category: "Backend & Scripting",
            patterns: ["luac.out", "*.rock", "lua_modules/", ".luarocks/"]
        ),
        GitIgnorePreset(
            id: "perl",
            name: "Perl",
            category: "Backend & Scripting",
            patterns: ["blib/", "_build/", "MYMETA.*", "Makefile.old", "local/", "cover_db/"]
        ),

        // Game Engines (3)
        GitIgnorePreset(
            id: "unity",
            name: "Unity",
            category: "Game Engines",
            patterns: ["[Ll]ibrary/", "[Tt]emp/", "[Oo]bj/", "[Bb]uild/", "[Bb]uilds/", "[Ll]ogs/", "[Uu]ser[Ss]ettings/", "*.csproj", "*.unityproj", "*.sln"]
        ),
        GitIgnorePreset(
            id: "unreal",
            name: "Unreal Engine",
            category: "Game Engines",
            patterns: ["Binaries/", "DerivedDataCache/", "Intermediate/", "Saved/", "*.VC.db", "*.opensdf", "*.opendb", "*.sdf", "*.sln"]
        ),
        GitIgnorePreset(
            id: "godot",
            name: "Godot",
            category: "Game Engines",
            patterns: [".godot/", ".import/", "export.cfg", "export_credentials.cfg", "*.translation", ".mono/"]
        ),

        // DevOps & Cloud (5)
        GitIgnorePreset(
            id: "terraform",
            name: "Terraform",
            category: "DevOps & Cloud",
            patterns: [".terraform/", "*.tfstate", "*.tfstate.*", "crash.log", "crash.*.log", "*.tfvars", "*.tfvars.json", "override.tf", "override.tf.json", ".terraform.lock.hcl"]
        ),
        GitIgnorePreset(
            id: "docker",
            name: "Docker",
            category: "DevOps & Cloud",
            patterns: ["docker-compose.override.yml", ".docker/", "*.tar.gz"]
        ),
        GitIgnorePreset(
            id: "kubernetes",
            name: "Kubernetes / Helm",
            category: "DevOps & Cloud",
            patterns: ["kubeconfig", "*.kubeconfig", "charts/*.tgz", "values.secret.yaml"]
        ),
        GitIgnorePreset(
            id: "ansible",
            name: "Ansible",
            category: "DevOps & Cloud",
            patterns: ["*.retry", ".vault_pass", "ansible.log"]
        ),
        GitIgnorePreset(
            id: "serverless",
            name: "Serverless / AWS SAM",
            category: "DevOps & Cloud",
            patterns: [".serverless/", ".aws-sam/", ".webpack/", "samconfig.toml"]
        ),

        // OS, Editors & Docs (7)
        GitIgnorePreset(
            id: "macos",
            name: "macOS",
            category: "OS & Editors",
            patterns: [".DS_Store", ".AppleDouble", ".LSOverride", "._*", ".Spotlight-V100", ".Trashes", "__MACOSX/"]
        ),
        GitIgnorePreset(
            id: "windows",
            name: "Windows",
            category: "OS & Editors",
            patterns: ["Thumbs.db", "Thumbs.db:encryptable", "ehthumbs.db", "Desktop.ini", "$RECYCLE.BIN/", "*.lnk"]
        ),
        GitIgnorePreset(
            id: "linux",
            name: "Linux",
            category: "OS & Editors",
            patterns: ["*~", ".fuse_hidden*", ".directory", ".Trash-*", ".nfs*"]
        ),
        GitIgnorePreset(
            id: "vscode",
            name: "VS Code",
            category: "OS & Editors",
            patterns: [".vscode/*", "!.vscode/settings.json", "!.vscode/tasks.json", "!.vscode/launch.json", "!.vscode/extensions.json", "*.code-workspace"]
        ),
        GitIgnorePreset(
            id: "jetbrains",
            name: "JetBrains IDEs",
            category: "OS & Editors",
            patterns: [".idea/", "*.iml", "*.iws", "*.ipr", "out/", "cmake-build-*/"]
        ),
        GitIgnorePreset(
            id: "latex",
            name: "LaTeX",
            category: "OS & Editors",
            patterns: ["*.aux", "*.bbl", "*.blg", "*.fdb_latexmk", "*.fls", "*.log", "*.out", "*.synctex.gz", "*.toc", "*.lof", "*.lot"]
        ),
        GitIgnorePreset(
            id: "env-secrets",
            name: "Secrets & .env",
            category: "OS & Editors",
            patterns: [".env", ".env.*", "!.env.example", "*.pem", "*.key", "*.p12", "*.pfx", "credentials.json", "secrets.yaml"]
        )
    ]

    public static func mergeGitIgnore(existing: String, adding presets: [GitIgnorePreset]) -> String {
        let normalizedExisting = existing.replacingOccurrences(of: "\r\n", with: "\n")
        var seenRules: Set<String> = []
        for rawLine in normalizedExisting.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.hasPrefix("#") {
                seenRules.insert(trimmed)
            }
        }

        var result = normalizedExisting
        while result.hasSuffix("\n") {
            result.removeLast()
        }

        for preset in presets {
            var newPatterns: [String] = []
            for rawPattern in preset.patterns {
                let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pattern.isEmpty else { continue }
                if seenRules.insert(pattern).inserted {
                    newPatterns.append(pattern)
                }
            }
            guard !newPatterns.isEmpty else { continue }
            let block = "# --- \(preset.name) ---\n" + newPatterns.joined(separator: "\n")
            if result.isEmpty {
                result = block
            } else {
                result += "\n\n" + block
            }
        }

        return result.isEmpty ? "" : (result + "\n")
    }
}

// MARK: - #19 Live Pair-Coding Collaboration Protocol

public struct PairPeerState: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var displayName: String
    public var cursorLine: Int
    public var cursorColumn: Int
    public var lastSeen: Date

    public init(
        id: String,
        displayName: String,
        cursorLine: Int,
        cursorColumn: Int,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.lastSeen = lastSeen
    }
}

public struct PairDocumentSnapshot: Codable, Equatable, Sendable {
    public let roomCode: String
    public var filePath: String
    public var revision: Int
    public var content: String
    public var updatedBy: String
    public var peers: [PairPeerState]

    public init(
        roomCode: String,
        filePath: String,
        revision: Int,
        content: String,
        updatedBy: String,
        peers: [PairPeerState]
    ) {
        self.roomCode = roomCode
        self.filePath = filePath
        self.revision = revision
        self.content = content
        self.updatedBy = updatedBy
        self.peers = peers
    }
}

public final class PairRoomStore: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Bool = false
    private var token: String = ""
    private var snapshot: PairDocumentSnapshot? = nil
    private var hostName: String = "Host"
    private let peerTimeoutSeconds: TimeInterval = 60
    public static let maxContentUTF8Bytes: Int = 512 * 1024

    public init() {}

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public var sessionToken: String {
        lock.lock()
        defer { lock.unlock() }
        return active ? token : ""
    }

    public func isValidToken(_ candidate: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active, !token.isEmpty, let candidate, !candidate.isEmpty else {
            return false
        }
        return PairRoomStore.constantTimeEquals(token, candidate)
    }

    @discardableResult
    public func startRoom(filePath: String, initialContent: String, hostName: String) -> PairDocumentSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let code = PairRoomStore.generateRoomCode()
        let secret = PairRoomStore.generate128BitToken()
        let cleanHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHost = cleanHost.isEmpty ? "Host" : String(cleanHost.prefix(40))
        let snap = PairDocumentSnapshot(
            roomCode: code,
            filePath: filePath,
            revision: 1,
            content: initialContent,
            updatedBy: resolvedHost,
            peers: []
        )
        self.active = true
        self.token = secret
        self.hostName = resolvedHost
        self.snapshot = snap
        return snap
    }

    public func stopRoom() {
        lock.lock()
        defer { lock.unlock() }
        self.active = false
        self.token = ""
        self.snapshot = nil
    }

    public func currentSnapshot() -> PairDocumentSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard active, var snap = snapshot else { return nil }
        pruneStalePeers(in: &snap, now: Date())
        snapshot = snap
        return snap
    }

    public func applyRemoteUpdate(
        roomToken: String,
        peerID: String,
        displayName: String,
        baseRevision: Int,
        newContent: String,
        cursorLine: Int,
        cursorColumn: Int
    ) -> (accepted: Bool, snapshot: PairDocumentSnapshot?) {
        lock.lock()
        defer { lock.unlock() }
        guard active,
              !token.isEmpty,
              PairRoomStore.constantTimeEquals(token, roomToken),
              var snap = snapshot else {
            return (false, nil)
        }

        let now = Date()
        pruneStalePeers(in: &snap, now: now)

        guard newContent.utf8.count <= PairRoomStore.maxContentUTF8Bytes else {
            snapshot = snap
            return (false, snap)
        }

        let cleanPeerID = String(peerID.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let resolvedPeerID = cleanPeerID.isEmpty ? "peer-\(String(UInt(bitPattern: displayName.hashValue), radix: 16))" : cleanPeerID
        let cleanName = String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let resolvedName = cleanName.isEmpty ? "Guest" : cleanName

        let updatedPeer = PairPeerState(
            id: resolvedPeerID,
            displayName: resolvedName,
            cursorLine: max(1, cursorLine),
            cursorColumn: max(1, cursorColumn),
            lastSeen: now
        )
        if let idx = snap.peers.firstIndex(where: { $0.id == resolvedPeerID }) {
            snap.peers[idx] = updatedPeer
        } else if snap.peers.count < 24 {
            snap.peers.append(updatedPeer)
        }

        // Optimistic revision CAS: reject stale baseRevision and return latest snapshot
        guard baseRevision == snap.revision else {
            snapshot = snap
            return (false, snap)
        }

        if newContent != snap.content {
            snap.content = newContent
            snap.revision += 1
            snap.updatedBy = resolvedName
        }
        snapshot = snap
        return (true, snap)
    }

    @discardableResult
    public func updateFromHost(content: String, filePath: String, hostName: String) -> PairDocumentSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard active, var snap = snapshot else { return nil }
        pruneStalePeers(in: &snap, now: Date())

        let cleanHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHost = cleanHost.isEmpty ? self.hostName : String(cleanHost.prefix(40))
        guard content.utf8.count <= PairRoomStore.maxContentUTF8Bytes else {
            snapshot = snap
            return snap
        }
        if snap.content != content || snap.filePath != filePath {
            snap.content = content
            snap.filePath = filePath
            snap.revision += 1
            snap.updatedBy = resolvedHost
        }
        snapshot = snap
        return snap
    }

    public static func buildBrowserPairClientHTML(roomCode: String, fileName: String) -> String {
        let escapedCode = escapeHTML(roomCode)
        let escapedFile = escapeHTML(fileName)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0" />
          <title>3012 Live Pair — \(escapedFile) (\(escapedCode))</title>
          <style>
            :root { color-scheme: dark; }
            * { box-sizing: border-box; }
            body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: #0d1117; color: #e6edf3; display: flex; flex-direction: column; height: 100vh; }
            header { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; padding: 10px 14px; background: #161b22; border-bottom: 1px solid #30363d; }
            .badge { display: inline-flex; align-items: center; gap: 6px; padding: 3px 9px; border-radius: 999px; font-size: 12px; font-weight: 600; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #1f6feb22; color: #58a6ff; border: 1px solid #1f6feb55; }
            .file { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; font-weight: 600; color: #f0f6fc; }
            .dot { width: 8px; height: 8px; border-radius: 50%; background: #3fb950; display: inline-block; }
            .dot.warn { background: #d29922; }
            .dot.err { background: #f85149; }
            .spacer { flex: 1; }
            input.name { background: #0d1117; color: #e6edf3; border: 1px solid #30363d; border-radius: 6px; padding: 5px 8px; font-size: 12px; width: 130px; }
            .peers { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; padding: 6px 14px; background: #12171e; border-bottom: 1px solid #21262d; font-size: 12px; color: #8b949e; }
            .peer-chip { padding: 2px 8px; border-radius: 999px; background: #23863626; color: #7ee787; border: 1px solid #23863666; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; }
            #conflict { display: none; padding: 10px 14px; background: #9e6a032b; border-bottom: 1px solid #d29922; color: #f2cc60; font-size: 13px; align-items: center; gap: 10px; flex-wrap: wrap; }
            #conflict button { background: #d29922; color: #0d1117; border: 0; border-radius: 6px; padding: 5px 10px; font-weight: 700; cursor: pointer; font-size: 12px; }
            #conflict button.sec { background: #30363d; color: #e6edf3; }
            #errorBanner { display: none; padding: 9px 14px; background: #da36332b; border-bottom: 1px solid #f85149; color: #ffa198; font-size: 13px; align-items: center; justify-content: space-between; gap: 10px; }
            #errorBanner button { background: #30363d; color: #e6edf3; border: 0; border-radius: 6px; padding: 4px 9px; font-size: 11px; cursor: pointer; }
            textarea { flex: 1; width: 100%; border: 0; outline: 0; resize: none; padding: 14px; background: #0d1117; color: #e6edf3; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 14px; line-height: 1.5; tab-size: 2; }
            footer { display: flex; justify-content: space-between; align-items: center; padding: 6px 14px; background: #161b22; border-top: 1px solid #30363d; font-size: 11px; color: #8b949e; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
          </style>
        </head>
        <body>
          <header>
            <span class="badge"><span id="statusDot" class="dot"></span>ROOM \(escapedCode)</span>
            <span id="fileLabel" class="file">\(escapedFile)</span>
            <span id="revBadge" class="badge">rev 1</span>
            <span class="spacer"></span>
            <input id="peerName" class="name" type="text" maxlength="32" placeholder="Your name" />
          </header>
          <div id="peersBar" class="peers">Peers: <span id="peersList">connecting…</span></div>
          <div id="errorBanner">
            <span id="errorMsg"></span>
            <button id="dismissErrBtn" type="button">Dismiss</button>
          </div>
          <div id="conflict">
            <span id="conflictMsg">Revision conflict detected: another collaborator edited this file.</span>
            <button id="acceptLatestBtn" type="button">Accept Latest</button>
            <button id="copyDraftBtn" class="sec" type="button">Copy My Draft</button>
          </div>
          <textarea id="editor" spellcheck="false" autocapitalize="off" autocomplete="off" placeholder="Loading live room…"></textarea>
          <footer>
            <span id="statusText">Connecting…</span>
            <span id="cursorPos">Ln 1, Col 1</span>
          </footer>
          <script>
            (function () {
              const params = new URLSearchParams(window.location.search);
              const token = params.get('token') || '';
              function safeGetStorage(key) {
                try { return localStorage.getItem(key); } catch (_) { return null; }
              }
              function safeSetStorage(key, val) {
                try { localStorage.setItem(key, val); } catch (_) {}
              }
              const peerID = safeGetStorage('3012_pair_peer_id') || ('peer-' + Math.random().toString(36).slice(2, 10));
              safeSetStorage('3012_pair_peer_id', peerID);

              const nameEl = document.getElementById('peerName');
              nameEl.value = safeGetStorage('3012_pair_name') || ('Guest-' + peerID.slice(-4));
              nameEl.addEventListener('input', () => safeSetStorage('3012_pair_name', nameEl.value));

              const editor = document.getElementById('editor');
              const revBadge = document.getElementById('revBadge');
              const fileLabel = document.getElementById('fileLabel');
              const peersList = document.getElementById('peersList');
              const statusDot = document.getElementById('statusDot');
              const statusText = document.getElementById('statusText');
              const cursorPos = document.getElementById('cursorPos');
              const conflictBar = document.getElementById('conflict');
              const conflictMsg = document.getElementById('conflictMsg');
              const acceptLatestBtn = document.getElementById('acceptLatestBtn');
              const copyDraftBtn = document.getElementById('copyDraftBtn');
              const errorBanner = document.getElementById('errorBanner');
              const errorMsg = document.getElementById('errorMsg');
              const dismissErrBtn = document.getElementById('dismissErrBtn');

              function showError(msg) {
                errorMsg.textContent = msg;
                errorBanner.style.display = 'flex';
              }
              function clearError() {
                errorBanner.style.display = 'none';
                errorMsg.textContent = '';
              }
              dismissErrBtn.addEventListener('click', clearError);

              let currentRevision = 0;
              let latestServerSnapshot = null;
              let hasConflict = false;
              let isDirty = false;
              let pushTimer = null;

              function getCursorCoords() {
                const pos = editor.selectionStart || 0;
                const before = editor.value.slice(0, pos);
                const lines = before.split('\\n');
                return { line: lines.length, col: lines[lines.length - 1].length + 1 };
              }

              function updateCursorLabel() {
                const c = getCursorCoords();
                cursorPos.textContent = 'Ln ' + c.line + ', Col ' + c.col;
              }

              function renderPeers(peers) {
                peersList.innerHTML = '';
                if (!peers || !peers.length) {
                  peersList.textContent = 'only you + host';
                  return;
                }
                for (const p of peers) {
                  const span = document.createElement('span');
                  span.className = 'peer-chip';
                  span.textContent = p.displayName + ' (Ln ' + p.cursorLine + ':' + p.cursorColumn + ')';
                  peersList.appendChild(span);
                }
              }

              function applySnapshot(snap, forceContent) {
                if (!snap) return;
                latestServerSnapshot = snap;
                revBadge.textContent = 'rev ' + snap.revision;
                if (snap.filePath) fileLabel.textContent = snap.filePath;
                renderPeers(snap.peers);
                if (forceContent || (!isDirty && !hasConflict && snap.revision !== currentRevision)) {
                  const selStart = editor.selectionStart;
                  const selEnd = editor.selectionEnd;
                  editor.value = snap.content || '';
                  currentRevision = snap.revision;
                  isDirty = false;
                  hasConflict = false;
                  conflictBar.style.display = 'none';
                  clearError();
                  try { editor.setSelectionRange(selStart, selEnd); } catch (_) {}
                }
              }

              async function pollState() {
                try {
                  const res = await fetch('/__pair/state?token=' + encodeURIComponent(token), { cache: 'no-store' });
                  if (!res.ok) {
                    statusDot.className = 'dot err';
                    const reason = 'Room closed or unauthorized (HTTP ' + res.status + ')';
                    statusText.textContent = reason;
                    showError(reason);
                    return;
                  }
                  const snap = await res.json();
                  clearError();
                  statusDot.className = hasConflict ? 'dot warn' : 'dot';
                  statusText.textContent = 'Synced • updated by ' + (snap.updatedBy || 'Host');
                  applySnapshot(snap, currentRevision === 0);
                } catch (e) {
                  statusDot.className = 'dot err';
                  statusText.textContent = 'Disconnected — retrying…';
                }
              }

              async function pushUpdate() {
                if (hasConflict || currentRevision === 0) return;
                const sentContent = editor.value;
                const c = getCursorCoords();
                try {
                  const res = await fetch('/__pair/update?token=' + encodeURIComponent(token), {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                      peerID: peerID,
                      displayName: nameEl.value.trim() || 'Guest',
                      baseRevision: currentRevision,
                      content: sentContent,
                      cursorLine: c.line,
                      cursorColumn: c.col
                    })
                  });
                  let data = null;
                  try { data = await res.json(); } catch (_) {}

                  if (res.ok && data && data.accepted && data.snapshot) {
                    currentRevision = data.snapshot.revision;
                    hasConflict = false;
                    conflictBar.style.display = 'none';
                    clearError();
                    revBadge.textContent = 'rev ' + currentRevision;
                    renderPeers(data.snapshot.peers);
                    statusDot.className = 'dot';
                    if (editor.value === sentContent) {
                      isDirty = false;
                      statusText.textContent = 'Saved rev ' + currentRevision;
                    } else {
                      isDirty = true;
                      statusText.textContent = 'Syncing newer edits…';
                      clearTimeout(pushTimer);
                      pushTimer = setTimeout(pushUpdate, 120);
                    }
                  } else if (res.status === 409 && data && data.snapshot) {
                    latestServerSnapshot = data.snapshot;
                    hasConflict = true;
                    statusDot.className = 'dot warn';
                    conflictMsg.textContent = 'Conflict: server is at rev ' + data.snapshot.revision + ' (by ' + (data.snapshot.updatedBy || 'Host') + ') while your edit targeted rev ' + currentRevision + '.';
                    conflictBar.style.display = 'flex';
                    renderPeers(data.snapshot.peers);
                  } else if (!res.ok) {
                    statusDot.className = 'dot err';
                    const serverErr = (data && data.error) ? data.error : ('Server rejected update (HTTP ' + res.status + ')');
                    const detail = res.status === 413
                      ? 'Edit exceeds the 512 KiB Live Pair file size limit (HTTP 413).'
                      : serverErr + ' (HTTP ' + res.status + ')';
                    statusText.textContent = detail;
                    showError(detail);
                  }
                } catch (_) {
                  statusDot.className = 'dot err';
                  statusText.textContent = 'Push failed — retrying on next edit';
                }
              }

              editor.addEventListener('input', () => {
                isDirty = true;
                updateCursorLabel();
                clearTimeout(pushTimer);
                pushTimer = setTimeout(pushUpdate, 380);
              });
              editor.addEventListener('keyup', updateCursorLabel);
              editor.addEventListener('click', updateCursorLabel);
              editor.addEventListener('keydown', (e) => {
                if (e.key === 'Tab') {
                  e.preventDefault();
                  const s = editor.selectionStart;
                  const end = editor.selectionEnd;
                  editor.value = editor.value.substring(0, s) + '  ' + editor.value.substring(end);
                  editor.selectionStart = editor.selectionEnd = s + 2;
                  isDirty = true;
                  clearTimeout(pushTimer);
                  pushTimer = setTimeout(pushUpdate, 380);
                }
              });

              acceptLatestBtn.addEventListener('click', () => {
                if (latestServerSnapshot) {
                  applySnapshot(latestServerSnapshot, true);
                  statusDot.className = 'dot';
                  statusText.textContent = 'Loaded rev ' + currentRevision;
                }
              });
              copyDraftBtn.addEventListener('click', async () => {
                try {
                  await navigator.clipboard.writeText(editor.value);
                  statusText.textContent = 'Draft copied to clipboard';
                } catch (_) {
                  statusText.textContent = 'Select all and copy manually';
                }
              });

              pollState();
              setInterval(pollState, 1200);
            })();
          </script>
        </body>
        </html>
        """
    }

    private func pruneStalePeers(in snap: inout PairDocumentSnapshot, now: Date) {
        snap.peers.removeAll { now.timeIntervalSince($0.lastSeen) > peerTimeoutSeconds }
    }

    private static func generateRoomCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var chars: [Character] = []
        chars.reserveCapacity(6)
        for _ in 0..<6 {
            let idx = Int.random(in: 0..<alphabet.count)
            chars.append(alphabet[idx])
        }
        return String(chars)
    }

    private static func hex64(_ value: UInt64) -> String {
        let raw = String(value, radix: 16, uppercase: false)
        if raw.count >= 16 { return raw }
        return String(repeating: "0", count: 16 - raw.count) + raw
    }

    private static func generate128BitToken() -> String {
        let hi = UInt64.random(in: UInt64.min...UInt64.max)
        let lo = UInt64.random(in: UInt64.min...UInt64.max)
        return hex64(hi) + hex64(lo)
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        var diff = aBytes.count ^ bBytes.count
        let maxLen = max(aBytes.count, bBytes.count)
        for idx in 0..<maxLen {
            let aVal: UInt8 = idx < aBytes.count ? aBytes[idx] : 0
            let bVal: UInt8 = idx < bBytes.count ? bBytes[idx] : 0
            diff |= Int(aVal ^ bVal)
        }
        return diff == 0
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - #20 GitHub Gist Builder & Parser

public struct GitHubGistFile: Identifiable, Equatable, Sendable {
    public var id: String { filename }
    public let filename: String
    public let language: String
    public let size: Int
    public let rawURL: String
    public let content: String
    public let isTruncated: Bool

    public init(
        filename: String,
        language: String,
        size: Int,
        rawURL: String,
        content: String,
        isTruncated: Bool = false
    ) {
        self.filename = filename
        self.language = language
        self.size = size
        self.rawURL = rawURL
        self.content = content
        self.isTruncated = isTruncated
    }
}

public struct GitHubGistItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let description: String
    public let isPublic: Bool
    public let htmlURL: String
    public let updatedAt: Date
    public let files: [GitHubGistFile]

    public init(
        id: String,
        description: String,
        isPublic: Bool,
        htmlURL: String,
        updatedAt: Date,
        files: [GitHubGistFile]
    ) {
        self.id = id
        self.description = description
        self.isPublic = isPublic
        self.htmlURL = htmlURL
        self.updatedAt = updatedAt
        self.files = files
    }
}

public enum GitHubGistCoreError: LocalizedError, Equatable, Sendable {
    case invalidFileName(String)
    case sensitiveFileBlocked(String)
    case emptyContent

    public var errorDescription: String? {
        switch self {
        case .invalidFileName(let name):
            return "Invalid Gist filename: \(name)"
        case .sensitiveFileBlocked(let name):
            return "Blocked sensitive file by SecretGuard: \(name)"
        case .emptyContent:
            return "Gist content cannot be empty."
        }
    }
}

public enum GitHubGistCore {
    public static func sanitizeGistFileName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 128,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r"),
              AgentFilePatchEngine.isSafeRelativePath(trimmed) else {
            return nil
        }
        return trimmed
    }

    public static func buildCreatePayload(
        description: String,
        isPublic: Bool,
        fileName: String,
        content: String
    ) throws -> Data {
        guard let cleanName = sanitizeGistFileName(fileName) else {
            throw GitHubGistCoreError.invalidFileName(fileName)
        }
        if AgentContextSecretGuard.isSensitivePath(cleanName) {
            throw GitHubGistCoreError.sensitiveFileBlocked(cleanName)
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitHubGistCoreError.emptyContent
        }

        let payload: [String: Any] = [
            "description": description.trimmingCharacters(in: .whitespacesAndNewlines),
            "public": isPublic,
            "files": [
                cleanName: [
                    "content": content
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public static func parseGistList(from data: Data) -> [GitHubGistItem] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return array.compactMap { parseGistObject($0, iso: iso) }
    }

    public static func parseSingleGist(from data: Data) -> GitHubGistItem? {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return parseGistObject(dict, iso: iso)
    }

    private static func parseGistObject(_ dict: [String: Any], iso: ISO8601DateFormatter) -> GitHubGistItem? {
        guard let id = dict["id"] as? String, !id.isEmpty else { return nil }
        let description = (dict["description"] as? String) ?? ""
        let isPublic = strictJSONBool(dict["public"]) ?? false
        let htmlURL = (dict["html_url"] as? String) ?? "https://gist.github.com/\(id)"
        let dateStr = (dict["updated_at"] as? String) ?? (dict["created_at"] as? String)
        let updatedAt = dateStr.flatMap { iso.date(from: $0) } ?? Date()

        var parsedFiles: [GitHubGistFile] = []
        if let filesMap = dict["files"] as? [String: Any] {
            let sortedKeys = filesMap.keys.sorted()
            for key in sortedKeys {
                guard let fileObj = filesMap[key] as? [String: Any] else { continue }
                let filename = (fileObj["filename"] as? String) ?? key
                let language = (fileObj["language"] as? String) ?? "Text"
                let content = (fileObj["content"] as? String) ?? ""
                let size = strictJSONInt(fileObj["size"]) ?? content.utf8.count
                let rawURL = (fileObj["raw_url"] as? String) ?? ""
                let isTruncated = strictJSONBool(fileObj["truncated"]) ?? false
                parsedFiles.append(GitHubGistFile(
                    filename: filename,
                    language: language,
                    size: size,
                    rawURL: rawURL,
                    content: content,
                    isTruncated: isTruncated
                ))
            }
        }

        return GitHubGistItem(
            id: id,
            description: description,
            isPublic: isPublic,
            htmlURL: htmlURL,
            updatedAt: updatedAt,
            files: parsedFiles
        )
    }

    private static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    private static func strictJSONBool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull), isJSONBool(value) else { return nil }
        return value as? Bool
    }

    private static func strictJSONInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull), !isJSONBool(value) else { return nil }
        if let i = value as? Int { return i }
        if let i64 = value as? Int64 { return Int(exactly: i64) }
        if let u64 = value as? UInt64 { return Int(exactly: u64) }
        return nil
    }
}
