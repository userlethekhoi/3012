import Foundation

// MARK: - #35 iPadOS Desktop Pro & Drop Import Policy

public struct KeyboardShortcutReference: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let keys: String
    public let category: String
    public let title: String
    public let description: String

    public init(
        id: String,
        keys: String,
        category: String,
        title: String,
        description: String
    ) {
        self.id = id
        self.keys = keys
        self.category = category
        self.title = title
        self.description = description
    }
}

public enum WorkspaceDropImportPolicy {
    public static let maxDropFileBytes: Int = 2 * 1024 * 1024
    public static let maxBatchDropFiles: Int = 15
    public static let maxFileNameLength: Int = 128

    private static let blockedDotfileExactNames: Set<String> = [
        ".npmrc",
        ".netrc",
        ".pypirc",
        ".htpasswd",
        ".ssh",
        ".aws",
        ".ds_store",
        ".3012",
        ".3012meta",
        ".externalmirror"
    ]

    private static let blockedSubfolderComponents: Set<String> = [
        ".git",
        ".ssh",
        ".aws",
        ".3012",
        ".3012meta",
        ".externalmirror"
    ]

    private static func isControlScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) || v == 0x2028 || v == 0x2029
    }

    public static func sanitizedImportFileName(_ rawName: String) -> String? {
        let normalizedSeparators = rawName.replacingOccurrences(of: "\\", with: "/")
        let components = normalizedSeparators.split(separator: "/", omittingEmptySubsequences: false)
        guard let rawBase = components.last else { return nil }

        let strippedScalars = rawBase.unicodeScalars.filter { scalar in
            if isControlScalar(scalar) {
                return false
            }
            if scalar == "/" || scalar == "\\" {
                return false
            }
            return true
        }
        let clean = String(String.UnicodeScalarView(strippedScalars))
            .trimmingCharacters(in: .whitespaces)

        guard !clean.isEmpty,
              clean != ".",
              clean != "..",
              clean.count <= WorkspaceDropImportPolicy.maxFileNameLength,
              clean.utf8.count <= 255 else {
            return nil
        }

        let lower = clean.lowercased()
        if lower.hasPrefix(".env")
            || lower.hasPrefix(".git")
            || blockedDotfileExactNames.contains(lower) {
            return nil
        }

        guard AgentFilePatchEngine.isSafeRelativePath(clean),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return nil
        }
        return clean
    }

    public static func uniqueRelativePath(
        fileName: String,
        targetSubfolder: String?,
        existingRelativePaths: Set<String>
    ) -> String? {
        guard let cleanName = sanitizedImportFileName(fileName) else {
            return nil
        }

        let cleanedSubfolder: String?
        if let rawInput = targetSubfolder {
            guard !rawInput.unicodeScalars.contains(where: { isControlScalar($0) }) else {
                return nil
            }
            let rawSub = rawInput.trimmingCharacters(in: .whitespaces)
            if !rawSub.isEmpty {
                guard !rawSub.hasPrefix("/"),
                      !rawSub.contains("\\"),
                      !rawSub.contains("\0") else {
                    return nil
                }
                let trimmedSub = rawSub.hasSuffix("/") ? String(rawSub.dropLast()) : rawSub
                let normalizedSub = trimmedSub.hasPrefix("./") ? String(trimmedSub.dropFirst(2)) : trimmedSub
                guard !normalizedSub.isEmpty,
                      !normalizedSub.hasPrefix("./"),
                      AgentFilePatchEngine.isSafeRelativePath(normalizedSub),
                      !AgentContextSecretGuard.isSensitivePath(normalizedSub) else {
                    return nil
                }
                let subParts = normalizedSub
                    .split(separator: "/", omittingEmptySubsequences: false)
                    .map { $0.lowercased() }
                if subParts.contains(where: { part in
                    part.isEmpty
                        || part == "."
                        || part == ".."
                        || blockedSubfolderComponents.contains(part)
                        || part.hasPrefix(".env")
                        || part.hasPrefix(".git")
                }) {
                    return nil
                }
                cleanedSubfolder = normalizedSub
            } else {
                cleanedSubfolder = nil
            }
        } else {
            cleanedSubfolder = nil
        }

        let existingLower = Set(existingRelativePaths.map { path in
            path.replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()
        })

        func joinCandidate(_ name: String) -> String {
            if let sub = cleanedSubfolder {
                return "\(sub)/\(name)"
            }
            return name
        }

        let firstCandidate = joinCandidate(cleanName)
        guard AgentFilePatchEngine.isSafeRelativePath(firstCandidate),
              !AgentContextSecretGuard.isSensitivePath(firstCandidate) else {
            return nil
        }
        if !existingLower.contains(firstCandidate.lowercased()) {
            return firstCandidate
        }

        let stem: String
        let ext: String
        if let dotIdx = cleanName.lastIndex(of: "."),
           dotIdx != cleanName.startIndex,
           cleanName.index(after: dotIdx) < cleanName.endIndex {
            stem = String(cleanName[..<dotIdx])
            ext = String(cleanName[dotIdx...])
        } else {
            stem = cleanName
            ext = ""
        }

        for counter in 2...10_000 {
            let suffix = "-\(counter)"
            let candidateName: String
            if suffix.count + ext.count < WorkspaceDropImportPolicy.maxFileNameLength {
                let maxStemCount = WorkspaceDropImportPolicy.maxFileNameLength - suffix.count - ext.count
                let boundedStem = String(stem.prefix(maxStemCount))
                candidateName = "\(boundedStem)\(suffix)\(ext)"
            } else {
                let maxBase = max(1, WorkspaceDropImportPolicy.maxFileNameLength - suffix.count)
                candidateName = "\(String(cleanName.prefix(maxBase)))\(suffix)"
            }
            let candidatePath = joinCandidate(candidateName)
            if candidateName.count <= WorkspaceDropImportPolicy.maxFileNameLength,
               candidateName.utf8.count <= 255,
               !existingLower.contains(candidatePath.lowercased()),
               AgentFilePatchEngine.isSafeRelativePath(candidatePath),
               !AgentContextSecretGuard.isSensitivePath(candidatePath) {
                return candidatePath
            }
        }
        return nil
    }

    public static let iPadKeyboardShortcuts: [KeyboardShortcutReference] = [
        // Navigation
        KeyboardShortcutReference(
            id: "nav-quick-open",
            keys: "⌘P",
            category: "Navigation",
            title: "Quick Open & Command Palette",
            description: "Jump to any workspace file or invoke IDE commands without touching the screen."
        ),
        KeyboardShortcutReference(
            id: "nav-toggle-sidebar",
            keys: "⌘B",
            category: "Navigation",
            title: "Toggle Explorer Sidebar",
            description: "Expand or collapse the file tree to maximize Zen-First code space."
        ),
        KeyboardShortcutReference(
            id: "nav-close-tab",
            keys: "⌘W",
            category: "Navigation",
            title: "Close Active Tab",
            description: "Close the currently active editor tab and preserve undo/closed-tab history."
        ),
        KeyboardShortcutReference(
            id: "nav-reopen-tab",
            keys: "⌘⇧T",
            category: "Navigation",
            title: "Reopen Closed Tab",
            description: "Restore the most recently closed file tab and cursor location."
        ),
        // Editor
        KeyboardShortcutReference(
            id: "editor-save",
            keys: "⌘S",
            category: "Editor",
            title: "Save Active File",
            description: "Flush buffer atomically to disk and trigger Live Server hot-reload."
        ),
        KeyboardShortcutReference(
            id: "editor-find",
            keys: "⌘F",
            category: "Editor",
            title: "Find & Replace",
            description: "Search and replace text or regex patterns in the current editor tab."
        ),
        KeyboardShortcutReference(
            id: "editor-comment",
            keys: "⌘/",
            category: "Editor",
            title: "Toggle Line Comment",
            description: "Comment or uncomment the current line or active selection."
        ),
        KeyboardShortcutReference(
            id: "editor-zoom",
            keys: "⌘+ / ⌘-",
            category: "Editor",
            title: "Adjust Editor Font Size",
            description: "Zoom source code typography up or down for desktop-class readability."
        ),
        // Run & Debug
        KeyboardShortcutReference(
            id: "run-active",
            keys: "⌘R",
            category: "Run & Debug",
            title: "1-Tap Run Active File",
            description: "Execute Python, JavaScript, HTML, C/C++, or remote VPS build immediately."
        ),
        KeyboardShortcutReference(
            id: "run-stop",
            keys: "⌘.",
            category: "Run & Debug",
            title: "Stop Running Process",
            description: "Interrupt active JavaScript VM, local script, or remote execution."
        ),
        KeyboardShortcutReference(
            id: "run-console",
            keys: "⌘J",
            category: "Run & Debug",
            title: "Toggle Bottom Console & Preview",
            description: "Show or hide output logs, terminal, and split web preview."
        ),
        KeyboardShortcutReference(
            id: "run-live-server",
            keys: "⌘⇧L",
            category: "Run & Debug",
            title: "Toggle Built-in Live Server (:5500)",
            description: "Start or stop localhost:5500 with WebSocket hot-reload."
        ),
        // AI & Git
        KeyboardShortcutReference(
            id: "ai-inline-edit",
            keys: "⌘K",
            category: "AI & Git",
            title: "Inline AI Code Edit",
            description: "Prompt the AI agent to refactor or explain the selected block inline."
        ),
        KeyboardShortcutReference(
            id: "ai-panel",
            keys: "⌘⇧A",
            category: "AI & Git",
            title: "Toggle AI Coding Agent",
            description: "Open or focus the side-by-side AI Agent panel with checkpoint Diff Review."
        ),
        KeyboardShortcutReference(
            id: "git-studio",
            keys: "⌘⇧G",
            category: "AI & Git",
            title: "Open Git Pro Studio",
            description: "Inspect diffs, stage hunks, manage branches, and run Secret Guard."
        ),
        KeyboardShortcutReference(
            id: "walkthrough-present",
            keys: "⌘⇧P",
            category: "AI & Git",
            title: "Present AirPlay Code Walkthrough",
            description: "Launch full-screen code slides optimized for external displays and AirPlay."
        )
    ]
}

// MARK: - #36 AirPlay / Full-Screen Code Walkthrough Slides

public struct CodeWalkthroughSlide: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var relativePath: String
    public var startLine: Int
    public var endLine: Int
    public var speakerNotes: String
    public var codeSnippetOverride: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        relativePath: String,
        startLine: Int = 1,
        endLine: Int = 35,
        speakerNotes: String = "",
        codeSnippetOverride: String? = nil
    ) {
        self.id = id
        self.title = title
        self.relativePath = relativePath
        self.startLine = startLine
        self.endLine = endLine
        self.speakerNotes = speakerNotes
        self.codeSnippetOverride = codeSnippetOverride
    }
}

public struct CodeWalkthroughDeck: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var title: String
    public var subtitle: String
    public var slides: [CodeWalkthroughSlide]

    public init(
        schemaVersion: Int = CodeWalkthroughCore.currentSchemaVersion,
        title: String,
        subtitle: String = "",
        slides: [CodeWalkthroughSlide]
    ) {
        self.schemaVersion = schemaVersion
        self.title = title
        self.subtitle = subtitle
        self.slides = slides
    }
}

public enum CodeWalkthroughCore {
    public static let currentSchemaVersion: Int = 1
    public static let deckRelativePath: String = ".3012/walkthrough.json"
    public static let maxDeckJSONBytes: Int = 512 * 1024
    public static let maxSlides: Int = 40
    public static let maxLineNumber: Int = 1_000_000

    private static let blockedWalkthroughPathComponents: Set<String> = [
        ".git",
        ".ssh",
        ".aws",
        ".3012",
        ".3012meta",
        ".externalmirror"
    ]

    public static func isAllowedSlideRelativePath(_ rawPath: String) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            return false
        }
        let rel = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard !rel.isEmpty,
              !rel.hasPrefix("./"),
              AgentFilePatchEngine.isSafeRelativePath(rel),
              !AgentContextSecretGuard.isSensitivePath(rel) else {
            return false
        }
        let parts = rel
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.lowercased() }
        for part in parts {
            if part.isEmpty
                || part == "."
                || part == ".."
                || blockedWalkthroughPathComponents.contains(part)
                || part.hasPrefix(".env") {
                return false
            }
        }
        return true
    }

    private static let skippedAutoDeckNames: Set<String> = [
        "package-lock.json",
        "yarn.lock",
        "pnpm-lock.yaml",
        "cargo.lock",
        "podfile.lock",
        "walkthrough.json"
    ]

    private static let primarySourceExtensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "cpp", "cc", "cxx", "hpp",
        "c", "h", "rs", "go", "html", "css", "scss", "sql", "kt", "java", "rb", "php", "sh"
    ]

    public static func encodeDeck(_ deck: CodeWalkthroughDeck) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(deck),
              data.count <= CodeWalkthroughCore.maxDeckJSONBytes,
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }

    public static func decodeDeck(_ json: String) -> CodeWalkthroughDeck? {
        guard !json.isEmpty,
              json.utf8.count <= CodeWalkthroughCore.maxDeckJSONBytes,
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CodeWalkthroughDeck.self, from: data),
              decoded.schemaVersion == CodeWalkthroughCore.currentSchemaVersion else {
            return nil
        }

        let cleanTitle = String(decoded.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let cleanSubtitle = String(decoded.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))

        var safeSlides: [CodeWalkthroughSlide] = []
        safeSlides.reserveCapacity(min(decoded.slides.count, CodeWalkthroughCore.maxSlides))
        var seenIDs: Set<String> = []

        for (index, rawSlide) in decoded.slides.enumerated() {
            if safeSlides.count >= CodeWalkthroughCore.maxSlides {
                break
            }
            let rawRel = rawSlide.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            let rel = rawRel.hasPrefix("./") ? String(rawRel.dropFirst(2)) : rawRel
            let normalizedOverride: String?
            if let rawOverride = rawSlide.codeSnippetOverride, !rawOverride.isEmpty {
                normalizedOverride = String(rawOverride.prefix(32_768))
            } else {
                normalizedOverride = nil
            }

            if rawRel.isEmpty {
                guard normalizedOverride != nil else { continue }
            } else {
                guard CodeWalkthroughCore.isAllowedSlideRelativePath(rawRel) else {
                    continue
                }
            }

            let clampedStart = min(CodeWalkthroughCore.maxLineNumber, max(1, rawSlide.startLine))
            let clampedEnd = min(CodeWalkthroughCore.maxLineNumber, max(clampedStart, rawSlide.endLine))
            let trimmedID = rawSlide.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseID = trimmedID.isEmpty ? "slide-\(index + 1)" : String(trimmedID.prefix(120))
            var safeID = baseID
            if !seenIDs.insert(safeID).inserted {
                var suffixCounter = 2
                while true {
                    let candidate = "\(baseID)-\(suffixCounter)"
                    if seenIDs.insert(candidate).inserted {
                        safeID = candidate
                        break
                    }
                    suffixCounter += 1
                }
            }
            let trimmedTitle = rawSlide.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackTitle = rel.isEmpty
                ? "Slide \(index + 1)"
                : (rel as NSString).lastPathComponent
            let safeTitle = trimmedTitle.isEmpty ? fallbackTitle : String(trimmedTitle.prefix(200))
            let safeNotes = String(rawSlide.speakerNotes.prefix(4_000))

            safeSlides.append(CodeWalkthroughSlide(
                id: safeID,
                title: safeTitle,
                relativePath: rel,
                startLine: clampedStart,
                endLine: clampedEnd,
                speakerNotes: safeNotes,
                codeSnippetOverride: normalizedOverride
            ))
        }

        return CodeWalkthroughDeck(
            schemaVersion: CodeWalkthroughCore.currentSchemaVersion,
            title: cleanTitle.isEmpty ? "Code Walkthrough" : cleanTitle,
            subtitle: cleanSubtitle,
            slides: safeSlides
        )
    }

    public static func extractLineSlice(
        from content: String,
        startLine: Int,
        endLine: Int,
        maxLines: Int = 120
    ) -> [(lineNumber: Int, text: String)] {
        guard !content.isEmpty else { return [] }
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let allLines = normalized.components(separatedBy: "\n")
        guard !allLines.isEmpty else { return [] }

        let safeLimit = max(1, min(maxLines, CodeWalkthroughCore.maxLineNumber))
        let clampedStart = max(1, startLine)
        guard clampedStart <= allLines.count else { return [] }

        let requestedEnd = max(clampedStart, endLine)
        let maxEndByLimit = clampedStart + min(safeLimit - 1, allLines.count - clampedStart)
        let clampedEnd = min(allLines.count, min(requestedEnd, maxEndByLimit))

        var slice: [(lineNumber: Int, text: String)] = []
        slice.reserveCapacity(clampedEnd - clampedStart + 1)
        for lineNo in clampedStart...clampedEnd {
            slice.append((lineNumber: lineNo, text: allLines[lineNo - 1]))
        }
        return slice
    }

    public static func buildAutoDeck(
        from files: [(relativePath: String, content: String)],
        workspaceName: String,
        maxSlides: Int = 8
    ) -> CodeWalkthroughDeck {
        let cleanWorkspace = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let deckWorkspace = cleanWorkspace.isEmpty ? "Workspace" : String(cleanWorkspace.prefix(120))
        let limit = max(1, min(maxSlides, CodeWalkthroughCore.maxSlides))

        let eligible = files.compactMap { item -> (priority: Int, path: String, content: String)? in
            let rawRel = item.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CodeWalkthroughCore.isAllowedSlideRelativePath(rawRel) else {
                return nil
            }
            let rel = rawRel.hasPrefix("./") ? String(rawRel.dropFirst(2)) : rawRel
            let fileName = (rel as NSString).lastPathComponent
            let lowerName = fileName.lowercased()
            if skippedAutoDeckNames.contains(lowerName) || lowerName.hasPrefix(".") {
                return nil
            }
            let trimmedBody = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else { return nil }

            let ext = (fileName as NSString).pathExtension.lowercased()
            let priority: Int
            if lowerName == "readme.md" {
                priority = 0
            } else if lowerName == "index.html"
                || lowerName.hasPrefix("main.")
                || lowerName.hasPrefix("app.")
                || lowerName.hasPrefix("index.") {
                priority = 1
            } else if primarySourceExtensions.contains(ext) {
                priority = 2
            } else {
                priority = 3
            }
            return (priority: priority, path: rel, content: item.content)
        }
        .sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.path.lowercased() < rhs.path.lowercased()
        }

        let selected = Array(eligible.prefix(limit))
        var slides: [CodeWalkthroughSlide] = []
        slides.reserveCapacity(selected.count)

        for (idx, item) in selected.enumerated() {
            let normalized = item.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalized.components(separatedBy: "\n")
            let totalLines = max(1, lines.count)
            let endLine = min(totalLines, 35)
            let fileName = (item.path as NSString).lastPathComponent
            let ext = (fileName as NSString).pathExtension
            let lang = PomodoroAndActivityCore.languageName(forFileExtension: ext)

            let highlightLine = lines.prefix(endLine)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { line in
                    line.hasPrefix("func ")
                        || line.hasPrefix("public func ")
                        || line.hasPrefix("struct ")
                        || line.hasPrefix("class ")
                        || line.hasPrefix("def ")
                        || line.hasPrefix("function ")
                        || line.hasPrefix("export ")
                        || line.hasPrefix("# ")
                }

            var notes = "File: \(item.path) (\(lang), \(totalLines) lines). Presenting lines 1–\(endLine)."
            if let highlightLine, !highlightLine.isEmpty {
                notes += " Key entry point: \(String(highlightLine.prefix(120)))."
            }

            slides.append(CodeWalkthroughSlide(
                id: "auto-slide-\(idx + 1)",
                title: fileName,
                relativePath: item.path,
                startLine: 1,
                endLine: endLine,
                speakerNotes: notes,
                codeSnippetOverride: nil
            ))
        }

        let subtitle = slides.isEmpty
            ? "No eligible source files found"
            : "\(slides.count) curated source slide\(slides.count == 1 ? "" : "s")"
        return CodeWalkthroughDeck(
            schemaVersion: CodeWalkthroughCore.currentSchemaVersion,
            title: "\(deckWorkspace) Code Walkthrough",
            subtitle: subtitle,
            slides: slides
        )
    }
}

// MARK: - #37 Focus Pomodoro & Dev Activity Analytics

public enum PomodoroPhase: String, CaseIterable, Codable, Equatable, Sendable {
    case work
    case shortBreak
    case longBreak

    public var displayTitle: String {
        switch self {
        case .work: return "Focus Work"
        case .shortBreak: return "Short Break"
        case .longBreak: return "Long Break"
        }
    }
}

public enum PomodoroPreset: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case classic25_5
    case deep50_10
    case sprint15_3

    public var id: String { rawValue }

    public var workSeconds: Int {
        switch self {
        case .classic25_5: return 25 * 60
        case .deep50_10: return 50 * 60
        case .sprint15_3: return 15 * 60
        }
    }

    public var shortBreakSeconds: Int {
        switch self {
        case .classic25_5: return 5 * 60
        case .deep50_10: return 10 * 60
        case .sprint15_3: return 3 * 60
        }
    }

    public var longBreakSeconds: Int {
        switch self {
        case .classic25_5: return 15 * 60
        case .deep50_10: return 20 * 60
        case .sprint15_3: return 10 * 60
        }
    }

    public var shortLabel: String {
        switch self {
        case .classic25_5: return "25/5"
        case .deep50_10: return "50/10"
        case .sprint15_3: return "15/3"
        }
    }

    public func durationSeconds(for phase: PomodoroPhase) -> Int {
        switch phase {
        case .work: return workSeconds
        case .shortBreak: return shortBreakSeconds
        case .longBreak: return longBreakSeconds
        }
    }
}

public struct PomodoroState: Codable, Equatable, Sendable {
    public var phase: PomodoroPhase
    public var preset: PomodoroPreset
    public var remainingSeconds: Int
    public var isRunning: Bool
    public var completedWorkSessions: Int
    public var activeLanguage: String

    public init(
        phase: PomodoroPhase,
        preset: PomodoroPreset,
        remainingSeconds: Int,
        isRunning: Bool,
        completedWorkSessions: Int,
        activeLanguage: String
    ) {
        self.phase = phase
        self.preset = preset
        self.remainingSeconds = max(0, remainingSeconds)
        self.isRunning = isRunning
        self.completedWorkSessions = max(0, completedWorkSessions)
        self.activeLanguage = activeLanguage
    }

    public var totalPhaseSeconds: Int {
        preset.durationSeconds(for: phase)
    }

    public var progress: Double {
        let total = Double(max(1, totalPhaseSeconds))
        let remaining = Double(max(0, min(remainingSeconds, totalPhaseSeconds)))
        return min(1.0, max(0.0, 1.0 - (remaining / total)))
    }

    public var formattedRemaining: String {
        let safe = max(0, remainingSeconds)
        let minutes = safe / 60
        let seconds = safe % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    public static func initial(
        preset: PomodoroPreset = .classic25_5,
        activeLanguage: String = "Swift"
    ) -> PomodoroState {
        let trimmedLang = activeLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        return PomodoroState(
            phase: .work,
            preset: preset,
            remainingSeconds: preset.workSeconds,
            isRunning: false,
            completedWorkSessions: 0,
            activeLanguage: trimmedLang.isEmpty ? "Plain Text" : trimmedLang
        )
    }

    public func ticked(by seconds: Int = 1) -> (state: PomodoroState, didCompletePhase: Bool, completedWorkSeconds: Int) {
        let delta = max(0, seconds)
        guard delta > 0 else {
            return (self, false, 0)
        }

        let updatedRemaining = remainingSeconds - delta
        if updatedRemaining > 0 {
            var next = self
            next.remainingSeconds = updatedRemaining
            return (next, false, 0)
        }

        var next = self
        if phase == .work {
            let (incremented, overflow) = next.completedWorkSessions.addingReportingOverflow(1)
            next.completedWorkSessions = overflow ? Int.max : incremented
            let nextPhase: PomodoroPhase = (next.completedWorkSessions % 4 == 0) ? .longBreak : .shortBreak
            next.phase = nextPhase
            next.remainingSeconds = preset.durationSeconds(for: nextPhase)
            return (next, true, preset.workSeconds)
        } else {
            next.phase = .work
            next.remainingSeconds = preset.workSeconds
            return (next, true, 0)
        }
    }

    public func skippedToNextPhase() -> PomodoroState {
        var next = self
        next.isRunning = false
        switch phase {
        case .work:
            next.phase = .shortBreak
            next.remainingSeconds = preset.shortBreakSeconds
        case .shortBreak, .longBreak:
            next.phase = .work
            next.remainingSeconds = preset.workSeconds
        }
        return next
    }

    public func resetCurrentPhase() -> PomodoroState {
        var next = self
        next.isRunning = false
        next.remainingSeconds = preset.durationSeconds(for: phase)
        return next
    }
}

public struct DevActivitySessionRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let dayKey: String
    public let language: String
    public let durationSeconds: Int
    public let completedPomodoros: Int
    public let recordedAtEpoch: TimeInterval

    public init(
        id: String = UUID().uuidString,
        dayKey: String,
        language: String,
        durationSeconds: Int,
        completedPomodoros: Int,
        recordedAtEpoch: TimeInterval
    ) {
        self.id = id
        self.dayKey = dayKey
        self.language = language
        self.durationSeconds = durationSeconds
        self.completedPomodoros = completedPomodoros
        self.recordedAtEpoch = recordedAtEpoch
    }
}

public struct LanguageTimeSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let language: String
    public let totalSeconds: Int
    public let percentage: Double

    public init(
        id: String? = nil,
        language: String,
        totalSeconds: Int,
        percentage: Double
    ) {
        self.id = id ?? language.lowercased()
        self.language = language
        self.totalSeconds = totalSeconds
        self.percentage = percentage
    }
}

public struct DevActivitySummary: Codable, Equatable, Sendable {
    public let totalSeconds: Int
    public let todaySeconds: Int
    public let completedPomodoros: Int
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let byLanguage: [LanguageTimeSummary]

    public init(
        totalSeconds: Int,
        todaySeconds: Int,
        completedPomodoros: Int,
        currentStreakDays: Int,
        longestStreakDays: Int,
        byLanguage: [LanguageTimeSummary]
    ) {
        self.totalSeconds = totalSeconds
        self.todaySeconds = todaySeconds
        self.completedPomodoros = completedPomodoros
        self.currentStreakDays = currentStreakDays
        self.longestStreakDays = longestStreakDays
        self.byLanguage = byLanguage
    }
}

public enum PomodoroAndActivityCore {
    public static let maxStoredRecords: Int = 500
    public static let maxEncodedRecordsBytes: Int = 2 * 1024 * 1024

    public static func dayKey(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func languageName(forFileExtension ext: String) -> String {
        let cleaned = ext
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()
        switch cleaned {
        case "": return "Plain Text"
        case "swift": return "Swift"
        case "py", "pyw": return "Python"
        case "ts", "tsx": return "TypeScript"
        case "js", "jsx", "mjs", "cjs": return "JavaScript"
        case "cpp", "cc", "cxx", "hpp", "hh": return "C++"
        case "c", "h": return "C"
        case "rs": return "Rust"
        case "go": return "Go"
        case "html", "htm": return "HTML"
        case "css": return "CSS"
        case "scss", "sass": return "SCSS"
        case "sql": return "SQL"
        case "json": return "JSON"
        case "md", "markdown": return "Markdown"
        case "sh", "bash", "zsh": return "Shell"
        case "yaml", "yml": return "YAML"
        case "kt", "kts": return "Kotlin"
        case "java": return "Java"
        case "rb": return "Ruby"
        case "php": return "PHP"
        default: return "Other"
        }
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if minutes > 0 {
            return "\(minutes)m"
        }
        return "\(clamped)s"
    }

    public static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        if overflow {
            return rhs >= 0 ? Int.max : Int.min
        }
        return sum
    }

    public static func summarize(
        records: [DevActivitySessionRecord],
        todayKey: String
    ) -> DevActivitySummary {
        var totalSeconds = 0
        var todaySeconds = 0
        var totalPomodoros = 0
        var secondsByLanguageKey: [String: Int] = [:]
        var displayNameByLanguageKey: [String: String] = [:]
        var activeDaySet: Set<Int> = []

        for record in records {
            guard record.durationSeconds > 0,
                  let dayIndex = parseGregorianDayIndex(record.dayKey) else {
                continue
            }
            totalSeconds = PomodoroAndActivityCore.saturatingAdd(totalSeconds, record.durationSeconds)
            if record.dayKey == todayKey {
                todaySeconds = PomodoroAndActivityCore.saturatingAdd(todaySeconds, record.durationSeconds)
            }
            totalPomodoros = PomodoroAndActivityCore.saturatingAdd(totalPomodoros, max(0, record.completedPomodoros))
            let trimmedLang = record.language.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayLang = trimmedLang.isEmpty ? "Other" : trimmedLang
            let langKey = displayLang.lowercased()
            if displayNameByLanguageKey[langKey] == nil {
                displayNameByLanguageKey[langKey] = displayLang
            }
            secondsByLanguageKey[langKey] = PomodoroAndActivityCore.saturatingAdd(
                secondsByLanguageKey[langKey] ?? 0,
                record.durationSeconds
            )
            activeDaySet.insert(dayIndex)
        }

        let sortedLanguages: [LanguageTimeSummary] = secondsByLanguageKey
            .map { pair in
                let displayName = displayNameByLanguageKey[pair.key] ?? pair.key
                let pct = totalSeconds > 0
                    ? (Double(pair.value) / Double(totalSeconds)) * 100.0
                    : 0.0
                return LanguageTimeSummary(
                    id: pair.key,
                    language: displayName,
                    totalSeconds: pair.value,
                    percentage: pct
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalSeconds != rhs.totalSeconds {
                    return lhs.totalSeconds > rhs.totalSeconds
                }
                return lhs.language.lowercased() < rhs.language.lowercased()
            }

        let sortedDays = activeDaySet.sorted()
        var longestStreak = 0
        var runningStreak = 0
        var previousDay: Int? = nil
        for day in sortedDays {
            if let prev = previousDay, day == prev + 1 {
                runningStreak += 1
            } else {
                runningStreak = 1
            }
            if runningStreak > longestStreak {
                longestStreak = runningStreak
            }
            previousDay = day
        }

        var currentStreak = 0
        if let todayIndex = parseGregorianDayIndex(todayKey), !activeDaySet.isEmpty {
            let anchorDay: Int?
            if activeDaySet.contains(todayIndex) {
                anchorDay = todayIndex
            } else if activeDaySet.contains(todayIndex - 1) {
                anchorDay = todayIndex - 1
            } else {
                anchorDay = nil
            }
            if var cursor = anchorDay {
                while activeDaySet.contains(cursor) {
                    currentStreak += 1
                    cursor -= 1
                }
            }
        }

        return DevActivitySummary(
            totalSeconds: totalSeconds,
            todaySeconds: todaySeconds,
            completedPomodoros: totalPomodoros,
            currentStreakDays: currentStreak,
            longestStreakDays: longestStreak,
            byLanguage: sortedLanguages
        )
    }

    public static func encodeRecords(_ records: [DevActivitySessionRecord]) -> Data? {
        let filtered = records.filter { record in
            record.durationSeconds > 0
                && parseGregorianDayIndex(record.dayKey) != nil
                && !record.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let bounded = Array(filtered.suffix(PomodoroAndActivityCore.maxStoredRecords))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(bounded),
              data.count <= PomodoroAndActivityCore.maxEncodedRecordsBytes else {
            return nil
        }
        return data
    }

    public static func decodeRecords(_ data: Data) -> [DevActivitySessionRecord] {
        guard !data.isEmpty,
              data.count <= PomodoroAndActivityCore.maxEncodedRecordsBytes,
              let decoded = try? JSONDecoder().decode([DevActivitySessionRecord].self, from: data) else {
            return []
        }
        let valid = decoded.filter { record in
            record.durationSeconds > 0
                && parseGregorianDayIndex(record.dayKey) != nil
                && !record.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return Array(valid.suffix(PomodoroAndActivityCore.maxStoredRecords))
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    private static func isAllASCIIDigits(_ value: Substring) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    }

    /// Deterministic Gregorian civil date (`YYYY-MM-DD`) to Unix day number (1970-01-01 = 0).
    private static func parseGregorianDayIndex(_ dayKey: String) -> Int? {
        let parts = dayKey.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              isAllASCIIDigits(parts[0]),
              isAllASCIIDigits(parts[1]),
              isAllASCIIDigits(parts[2]),
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1970...9999).contains(year),
              (1...12).contains(month) else {
            return nil
        }
        let maxDay = daysInMonth(year: year, month: month)
        guard (1...maxDay).contains(day) else {
            return nil
        }
        let adjustedYear = month <= 2 ? year - 1 : year
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}

// MARK: - #38 30-Second Interactive Onboarding Tour

public struct OnboardingTourStep: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let stepIndex: Int
    public let title: String
    public let summary: String
    public let targetRelativePath: String
    public let actionLabel: String
    public let iconName: String

    public init(
        id: String,
        stepIndex: Int,
        title: String,
        summary: String,
        targetRelativePath: String,
        actionLabel: String,
        iconName: String
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.title = title
        self.summary = summary
        self.targetRelativePath = targetRelativePath
        self.actionLabel = actionLabel
        self.iconName = iconName
    }
}

public struct OnboardingTourFile: Codable, Equatable, Sendable {
    public let relativePath: String
    public let content: String

    public init(relativePath: String, content: String) {
        self.relativePath = relativePath
        self.content = content
    }
}

public enum OnboardingTourCore {
    public static let demoFolderName: String = "Demo3012Tour"

    public static let steps: [OnboardingTourStep] = [
        OnboardingTourStep(
            id: "tour-step-1",
            stepIndex: 1,
            title: "Explore the Starter Sandbox",
            summary: "Generate Demo3012Tour atomically and open README.md to inspect the multi-file project layout.",
            targetRelativePath: "Demo3012Tour/README.md",
            actionLabel: "Open README",
            iconName: "doc.text.fill"
        ),
        OnboardingTourStep(
            id: "tour-step-2",
            stepIndex: 2,
            title: "1-Tap Zero-Config Run",
            summary: "Open main.py and tap Run to execute Python or preview index.html on the built-in Live Server (:5500).",
            targetRelativePath: "Demo3012Tour/main.py",
            actionLabel: "Open & Run",
            iconName: "play.circle.fill"
        ),
        OnboardingTourStep(
            id: "tour-step-3",
            stepIndex: 3,
            title: "Pair with the AI Coding Agent",
            summary: "Open app.js and summon the AI Agent to refactor code with safe checkpointed Diff Review.",
            targetRelativePath: "Demo3012Tour/app.js",
            actionLabel: "Open & Ask AI",
            iconName: "sparkles"
        ),
        OnboardingTourStep(
            id: "tour-step-4",
            stepIndex: 4,
            title: "Atomic Checkpoints & Secret Guard",
            summary: "Inspect index.html knowing every write is checkpointed and protected from accidental secret leaks.",
            targetRelativePath: "Demo3012Tour/index.html",
            actionLabel: "Inspect HTML",
            iconName: "checkmark.shield.fill"
        ),
        OnboardingTourStep(
            id: "tour-step-5",
            stepIndex: 5,
            title: "Present, Focus & Ship Anywhere",
            summary: "Switch to AirPlay Walkthrough slides, start a Focus Pomodoro, or drop files directly from iPadOS Files.",
            targetRelativePath: "Demo3012Tour/README.md",
            actionLabel: "Complete Tour",
            iconName: "camera.viewfinder"
        )
    ]

    public static let starterFiles: [OnboardingTourFile] = [
        OnboardingTourFile(
            relativePath: "Demo3012Tour/README.md",
            content: """
            # 3012 Interactive 30-Second Tour

            Welcome to **3012 Mobile IDE**! This self-contained sandbox lets you test core workflows in seconds:

            1. **Live Web Preview (`index.html` + `app.js`):** Open `index.html` and start Live Server (`localhost:5500`) to see instant hot-reload.
            2. **Zero-Config Runner (`main.py`):** Open `main.py` and tap **Run** for immediate console output.
            3. **AI Coding Agent:** Ask the AI panel to add dark/light toggles or new metrics to `app.js` with full Diff Review.
            4. **AirPlay Walkthrough:** Auto-generate presentation slides directly from this folder.

            ```mermaid
            flowchart LR
                Sandbox["Demo3012Tour"] --> Web["Live Server :5500"]
                Sandbox --> Py["1-Tap Python Runner"]
                Sandbox --> AI["AI Coding Agent + Checkpoints"]
            ```
            """
        ),
        OnboardingTourFile(
            relativePath: "Demo3012Tour/index.html",
            content: """
            <!DOCTYPE html>
            <html lang="en">
            <head>
              <meta charset="UTF-8" />
              <meta name="viewport" content="width=device-width, initial-scale=1.0" />
              <title>3012 Tour Sandbox</title>
              <style>
                * { box-sizing: border-box; }
                body {
                  margin: 0;
                  min-height: 100vh;
                  display: flex;
                  align-items: center;
                  justify-content: center;
                  padding: 20px;
                  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
                  background: linear-gradient(160deg, #0b1120 0%, #172554 100%);
                  color: #f8fafc;
                }
                .card {
                  width: 100%;
                  max-width: 420px;
                  padding: 24px;
                  border-radius: 18px;
                  background: rgba(15, 23, 42, 0.85);
                  border: 1px solid rgba(148, 163, 184, 0.25);
                  box-shadow: 0 20px 45px rgba(0, 0, 0, 0.4);
                  text-align: center;
                }
                .pill {
                  display: inline-block;
                  padding: 4px 10px;
                  border-radius: 999px;
                  background: rgba(56, 189, 248, 0.18);
                  color: #38bdf8;
                  font-size: 11px;
                  font-weight: 700;
                  letter-spacing: 0.06em;
                }
                button {
                  margin-top: 14px;
                  padding: 11px 20px;
                  border: none;
                  border-radius: 12px;
                  background: #22c55e;
                  color: #052e16;
                  font-size: 14px;
                  font-weight: 700;
                  cursor: pointer;
                }
              </style>
            </head>
            <body>
              <main class="card">
                <span class="pill">3012 TOUR SANDBOX</span>
                <h1>Hello from 3012 IDE</h1>
                <p id="statusText">Edit this file or app.js and watch Live Server hot-reload.</p>
                <button id="boostBtn" type="button">Run Pulse (0)</button>
              </main>
              <script src="app.js"></script>
            </body>
            </html>
            """
        ),
        OnboardingTourFile(
            relativePath: "Demo3012Tour/app.js",
            content: """
            function summarizeSession(pulses) {
              const label = pulses === 1 ? "pulse" : "pulses";
              return `3012 Sandbox active: ${pulses} ${label} recorded.`;
            }

            if (typeof document !== "undefined") {
              let count = 0;
              const button = document.getElementById("boostBtn");
              const status = document.getElementById("statusText");
              if (button && status) {
                button.addEventListener("click", () => {
                  count += 1;
                  button.textContent = `Run Pulse (${count})`;
                  status.textContent = summarizeSession(count);
                });
              }
            } else {
              console.log(summarizeSession(3));
            }
            """
        ),
        OnboardingTourFile(
            relativePath: "Demo3012Tour/main.py",
            content: """
            def sieve_primes(limit: int) -> list:
                if limit < 2:
                    return []
                flags = [True] * (limit + 1)
                flags[0] = flags[1] = False
                p = 2
                while p * p <= limit:
                    if flags[p]:
                        for multiple in range(p * p, limit + 1, p):
                            flags[multiple] = False
                    p += 1
                return [n for n, is_prime in enumerate(flags) if is_prime]


            if __name__ == "__main__":
                primes = sieve_primes(50)
                print("3012 Tour Python Runner Ready!")
                print(f"Found {len(primes)} primes up to 50:", primes)
            """
        )
    ]
}
