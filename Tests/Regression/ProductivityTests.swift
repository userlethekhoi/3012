import Foundation

extension CoreRegressionTests {
    static func testProductivityAndWalkthroughCore() {
        // 1. #35 iPadOS Desktop Pro & Drop Import Policy
        precondition(WorkspaceDropImportPolicy.maxDropFileBytes == 2 * 1024 * 1024)
        precondition(WorkspaceDropImportPolicy.maxBatchDropFiles == 15)

        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("/Users/dev/Desktop/Main.swift") == "Main.swift")
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("C:\\Users\\dev\\script.py") == "script.py")
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("  notes\0\r\n.txt  ") == "notes.txt")
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName(".editorconfig") == ".editorconfig")
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("") == nil)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("   ") == nil)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName(".") == nil)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("..") == nil)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("folder/") == nil)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName("folder/..") == nil)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName(String(repeating: "a", count: 129)) == nil)

        let blockedDropNames = [
            ".env", ".env.local", ".env.example", ".envrc",
            ".npmrc", ".netrc", ".pypirc", ".htpasswd",
            ".git", ".gitignore", ".gitattributes", ".ssh", ".aws", ".DS_Store", ".3012meta",
            "credentials.json", "secrets.yml", "cert.p12", "private.key", "server.pem", "id_rsa"
        ]
        for blocked in blockedDropNames {
            precondition(
                WorkspaceDropImportPolicy.sanitizedImportFileName(blocked) == nil,
                "Expected blocked drop filename: \(blocked)"
            )
        }

        // APFS case-insensitive unique relative paths
        let existingSet: Set<String> = [
            "index.html",
            "INDEX-2.HTML",
            "Sources/Imported/App.swift",
            "Makefile",
            ".editorconfig"
        ]
        precondition(
            WorkspaceDropImportPolicy.uniqueRelativePath(
                fileName: "Index.HTML",
                targetSubfolder: nil,
                existingRelativePaths: existingSet
            ) == "Index-3.HTML"
        )
        precondition(
            WorkspaceDropImportPolicy.uniqueRelativePath(
                fileName: "app.swift",
                targetSubfolder: "sources/imported/",
                existingRelativePaths: existingSet
            ) == "sources/imported/app-2.swift"
        )
        precondition(
            WorkspaceDropImportPolicy.uniqueRelativePath(
                fileName: "makefile",
                targetSubfolder: nil,
                existingRelativePaths: existingSet
            ) == "makefile-2"
        )
        precondition(
            WorkspaceDropImportPolicy.uniqueRelativePath(
                fileName: ".editorconfig",
                targetSubfolder: nil,
                existingRelativePaths: existingSet
            ) == ".editorconfig-2"
        )
        precondition(
            WorkspaceDropImportPolicy.uniqueRelativePath(
                fileName: "demo.swift",
                targetSubfolder: "./Imported",
                existingRelativePaths: existingSet
            ) == "Imported/demo.swift"
        )
        // Unsafe subfolder rejections (including .ExternalMirror and C0/C1/DEL control chars)
        precondition(WorkspaceDropImportPolicy.sanitizedImportFileName(".ExternalMirror") == nil)
        for badSub in ["../outside", "/etc", "Sources/../bad", ".git/hooks", ".ssh", ".aws", ".3012meta", ".ExternalMirror", "././bad", "sub\nfolder", "sub\u{0085}dir", "sub\u{007F}dir"] {
            precondition(
                WorkspaceDropImportPolicy.uniqueRelativePath(
                    fileName: "ok.swift",
                    targetSubfolder: badSub,
                    existingRelativePaths: existingSet
                ) == nil,
                "Expected unsafe subfolder rejection: \(badSub)"
            )
        }
        // Max filename length collision stays bounded <= 128 chars
        let longName = String(repeating: "x", count: 124) + ".txt"
        precondition(longName.count == 128)
        let collidedLong = WorkspaceDropImportPolicy.uniqueRelativePath(
            fileName: longName,
            targetSubfolder: nil,
            existingRelativePaths: [longName]
        )
        precondition(collidedLong != nil && (collidedLong?.count ?? 999) <= 128 && collidedLong?.hasSuffix("-2.txt") == true)

        // Keyboard shortcuts cheatsheet
        let shortcuts = WorkspaceDropImportPolicy.iPadKeyboardShortcuts
        precondition(shortcuts.count >= 12)
        precondition(Set(shortcuts.map(\.id)).count == shortcuts.count)
        let shortcutCategories = Set(shortcuts.map(\.category))
        precondition(shortcutCategories.contains("Navigation"))
        precondition(shortcutCategories.contains("Editor"))
        precondition(shortcutCategories.contains("Run & Debug"))
        precondition(shortcutCategories.contains("AI & Git"))

        // 2. #36 AirPlay / Full-Screen Code Walkthrough Slides
        precondition(CodeWalkthroughCore.currentSchemaVersion == 1)
        precondition(CodeWalkthroughCore.deckRelativePath == ".3012/walkthrough.json")
        precondition(CodeWalkthroughCore.maxDeckJSONBytes == 512 * 1024)
        precondition(CodeWalkthroughCore.maxSlides == 40)

        let rawDeck = CodeWalkthroughDeck(
            title: "Architecture Demo",
            subtitle: "Core pipeline",
            slides: [
                CodeWalkthroughSlide(id: "s1", title: "Entry", relativePath: "Sources/App.swift", startLine: 1, endLine: 25, speakerNotes: "App bootstrap"),
                CodeWalkthroughSlide(id: "s2", title: "Snippet Only", relativePath: "", startLine: 1, endLine: 5, speakerNotes: "Inline demo", codeSnippetOverride: "print(\"hello\")")
            ]
        )
        let encodedDeck = CodeWalkthroughCore.encodeDeck(rawDeck)
        precondition(encodedDeck != nil)
        let decodedDeck = CodeWalkthroughCore.decodeDeck(encodedDeck ?? "")
        precondition(decodedDeck == rawDeck)

        // Reject invalid schemaVersion & oversized JSON
        let badSchemaDeckJSON = #"{"schemaVersion":2,"title":"Bad","subtitle":"","slides":[]}"#
        precondition(CodeWalkthroughCore.decodeDeck(badSchemaDeckJSON) == nil)
        let hugeDeckJSON = String(repeating: " ", count: CodeWalkthroughCore.maxDeckJSONBytes + 16)
        precondition(CodeWalkthroughCore.decodeDeck(hugeDeckJSON) == nil)

        // SecretGuard, internal dirs (C2), traversal, line clamping (C1), duplicate slide IDs (I5), empty override filtering & maxSlides cap
        precondition(!CodeWalkthroughCore.isAllowedSlideRelativePath(".git/config"))
        precondition(!CodeWalkthroughCore.isAllowedSlideRelativePath(".3012/walkthrough.json"))
        precondition(!CodeWalkthroughCore.isAllowedSlideRelativePath(".3012meta/data.json"))
        precondition(!CodeWalkthroughCore.isAllowedSlideRelativePath(".ExternalMirror/notes.txt"))
        precondition(!CodeWalkthroughCore.isAllowedSlideRelativePath(".env.example"))
        precondition(CodeWalkthroughCore.isAllowedSlideRelativePath("Sources/Main.swift"))

        var mixedSlides: [CodeWalkthroughSlide] = [
            CodeWalkthroughSlide(id: "ok-clamp", title: "Clamped", relativePath: "Sources/Main.swift", startLine: -5, endLine: 0, speakerNotes: "Clamp check"),
            CodeWalkthroughSlide(id: "ok-huge-lines", title: "Huge Lines", relativePath: "Sources/Huge.swift", startLine: Int.max, endLine: Int.max),
            CodeWalkthroughSlide(id: "dup-id", title: "Dup A", relativePath: "Sources/A.swift", startLine: 1, endLine: 10),
            CodeWalkthroughSlide(id: "dup-id", title: "Dup B", relativePath: "Sources/B.swift", startLine: 1, endLine: 10),
            CodeWalkthroughSlide(id: "dup-id", title: "Dup C", relativePath: "Sources/C.swift", startLine: 1, endLine: 10),
            CodeWalkthroughSlide(id: "bad-traversal", title: "Escape", relativePath: "../etc/passwd", startLine: 1, endLine: 10, codeSnippetOverride: "should still be dropped"),
            CodeWalkthroughSlide(id: "bad-git", title: "Git Config", relativePath: ".git/config", startLine: 1, endLine: 20),
            CodeWalkthroughSlide(id: "bad-3012", title: "Internal Deck", relativePath: ".3012/walkthrough.json", startLine: 1, endLine: 20),
            CodeWalkthroughSlide(id: "bad-meta", title: "Internal Meta", relativePath: ".3012meta/data.json", startLine: 1, endLine: 20),
            CodeWalkthroughSlide(id: "bad-mirror", title: "External Mirror", relativePath: ".ExternalMirror/secret.txt", startLine: 1, endLine: 20),
            CodeWalkthroughSlide(id: "bad-env", title: "Env", relativePath: ".env.production", startLine: 1, endLine: 10),
            CodeWalkthroughSlide(id: "bad-key", title: "Key", relativePath: "certs/app.p12", startLine: 1, endLine: 10),
            CodeWalkthroughSlide(id: "bad-empty", title: "Empty", relativePath: "", startLine: 1, endLine: 10, codeSnippetOverride: nil),
            CodeWalkthroughSlide(id: "ok-override", title: "Override", relativePath: "", startLine: 0, endLine: -2, codeSnippetOverride: "let x = 42")
        ]
        for idx in 1...45 {
            mixedSlides.append(CodeWalkthroughSlide(id: "extra-\(idx)", title: "Extra \(idx)", relativePath: "Sources/File\(idx).swift", startLine: 1, endLine: 20))
        }
        let mixedDeck = CodeWalkthroughDeck(title: "Mixed", subtitle: "", slides: mixedSlides)
        let mixedJSON = CodeWalkthroughCore.encodeDeck(mixedDeck) ?? ""
        let sanitizedDeck = CodeWalkthroughCore.decodeDeck(mixedJSON)
        precondition(sanitizedDeck != nil)
        precondition(sanitizedDeck?.slides.count == CodeWalkthroughCore.maxSlides)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-traversal" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-git" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-3012" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-meta" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-mirror" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-env" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-key" }) == false)
        precondition(sanitizedDeck?.slides.contains(where: { $0.id == "bad-empty" }) == false)
        let sanitizedIDs = sanitizedDeck?.slides.map(\.id) ?? []
        precondition(Set(sanitizedIDs).count == sanitizedIDs.count)
        precondition(sanitizedIDs.contains("dup-id") && sanitizedIDs.contains("dup-id-2") && sanitizedIDs.contains("dup-id-3"))
        let clampedSlide = sanitizedDeck?.slides.first(where: { $0.id == "ok-clamp" })
        precondition(clampedSlide?.startLine == 1 && clampedSlide?.endLine == 1)
        let hugeLineSlide = sanitizedDeck?.slides.first(where: { $0.id == "ok-huge-lines" })
        precondition(hugeLineSlide?.startLine == CodeWalkthroughCore.maxLineNumber && hugeLineSlide?.endLine == CodeWalkthroughCore.maxLineNumber)
        let overrideSlide = sanitizedDeck?.slides.first(where: { $0.id == "ok-override" })
        precondition(overrideSlide?.startLine == 1 && overrideSlide?.endLine == 1 && overrideSlide?.codeSnippetOverride == "let x = 42")

        // Line slice extraction (CRLF, bounds, maxLines, Int.max overflow resistance)
        let crlfCode = "line1\r\nline2\r\nline3\r\nline4"
        let sliced = CodeWalkthroughCore.extractLineSlice(from: crlfCode, startLine: 2, endLine: 3)
        precondition(sliced.count == 2 && sliced[0].lineNumber == 2 && sliced[0].text == "line2" && sliced[1].lineNumber == 3 && sliced[1].text == "line3")
        let clampedSlice = CodeWalkthroughCore.extractLineSlice(from: crlfCode, startLine: -10, endLine: 99, maxLines: 2)
        precondition(clampedSlice.count == 2 && clampedSlice[0].lineNumber == 1 && clampedSlice[1].lineNumber == 2)
        precondition(CodeWalkthroughCore.extractLineSlice(from: crlfCode, startLine: 50, endLine: 60).isEmpty)
        precondition(CodeWalkthroughCore.extractLineSlice(from: crlfCode, startLine: Int.max, endLine: Int.max, maxLines: Int.max).isEmpty)
        let maxEndSlice = CodeWalkthroughCore.extractLineSlice(from: crlfCode, startLine: 1, endLine: Int.max, maxLines: Int.max)
        precondition(maxEndSlice.count == 4 && maxEndSlice.last?.lineNumber == 4)

        // Auto deck skips sensitive/unsafe paths & orders key files first
        let autoFiles: [(relativePath: String, content: String)] = [
            (".env", "SECRET=123"),
            ("../escape.swift", "bad"),
            ("package-lock.json", "{}"),
            ("Sources/Helper.swift", "struct Helper {}\n"),
            ("README.md", "# Demo Project\nHello world\n"),
            ("main.py", "def run():\n    print('hi')\n")
        ]
        let autoDeck = CodeWalkthroughCore.buildAutoDeck(from: autoFiles, workspaceName: "MyApp", maxSlides: 2)
        precondition(autoDeck.slides.count == 2)
        precondition(autoDeck.slides[0].relativePath == "README.md")
        precondition(autoDeck.slides[1].relativePath == "main.py")
        precondition(!autoDeck.slides[0].speakerNotes.isEmpty)

        // 3. #37 Focus Pomodoro & Dev Activity Analytics
        precondition(PomodoroPreset.classic25_5.workSeconds == 1500 && PomodoroPreset.classic25_5.shortBreakSeconds == 300 && PomodoroPreset.classic25_5.longBreakSeconds == 900)
        precondition(PomodoroPreset.deep50_10.workSeconds == 3000 && PomodoroPreset.deep50_10.shortBreakSeconds == 600 && PomodoroPreset.deep50_10.longBreakSeconds == 1200)
        precondition(PomodoroPreset.sprint15_3.workSeconds == 900 && PomodoroPreset.sprint15_3.shortBreakSeconds == 180 && PomodoroPreset.sprint15_3.longBreakSeconds == 600)

        var pomo = PomodoroState.initial(preset: .sprint15_3, activeLanguage: "Swift")
        // Zero/negative tick is a no-op
        let noopTick = pomo.ticked(by: -5)
        precondition(noopTick.state == pomo && !noopTick.didCompletePhase && noopTick.completedWorkSeconds == 0)

        // Partial tick
        let partialTick = pomo.ticked(by: 100)
        precondition(partialTick.state.remainingSeconds == 800 && !partialTick.didCompletePhase && partialTick.completedWorkSeconds == 0)

        // Full 4-session cycle -> 4th work triggers .longBreak!
        for sessionNum in 1...4 {
            let workDone = pomo.ticked(by: pomo.remainingSeconds)
            precondition(workDone.didCompletePhase && workDone.completedWorkSeconds == 900)
            precondition(workDone.state.completedWorkSessions == sessionNum)
            let expectedBreak: PomodoroPhase = (sessionNum == 4) ? .longBreak : .shortBreak
            precondition(workDone.state.phase == expectedBreak)
            precondition(workDone.state.remainingSeconds == PomodoroPreset.sprint15_3.durationSeconds(for: expectedBreak))
            let breakDone = workDone.state.ticked(by: workDone.state.remainingSeconds)
            precondition(breakDone.didCompletePhase && breakDone.completedWorkSeconds == 0 && breakDone.state.phase == .work)
            pomo = breakDone.state
        }

        // Skip and reset helpers
        pomo.isRunning = true
        let skippedToBreak = pomo.skippedToNextPhase()
        precondition(skippedToBreak.phase == .shortBreak && !skippedToBreak.isRunning && skippedToBreak.completedWorkSessions == 4)
        let skippedBack = skippedToBreak.skippedToNextPhase()
        precondition(skippedBack.phase == .work && skippedBack.remainingSeconds == 900)
        var partialPomo = skippedBack.ticked(by: 120).state
        partialPomo.isRunning = true
        let resetPomo = partialPomo.resetCurrentPhase()
        precondition(resetPomo.remainingSeconds == 900 && !resetPomo.isRunning)

        // Day key & language mapping
        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        // 2024-02-29T12:00:00Z = 1709208000
        precondition(PomodoroAndActivityCore.dayKey(for: Date(timeIntervalSince1970: 1_709_208_000), timeZone: utc) == "2024-02-29")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: ".SWIFT") == "Swift")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "py") == "Python")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "tsx") == "TypeScript")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "jsx") == "JavaScript")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "hpp") == "C++")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "c") == "C")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "rs") == "Rust")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "go") == "Go")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "scss") == "SCSS")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "yml") == "YAML")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "kt") == "Kotlin")
        precondition(PomodoroAndActivityCore.languageName(forFileExtension: "php") == "PHP")

        // Streak & analytics calculations
        let streakRecords: [DevActivitySessionRecord] = [
            // Historical 4-day streak in April
            DevActivitySessionRecord(id: "r1", dayKey: "2026-04-01", language: "Python", durationSeconds: 600, completedPomodoros: 1, recordedAtEpoch: 1),
            DevActivitySessionRecord(id: "r2", dayKey: "2026-04-02", language: "Python", durationSeconds: 600, completedPomodoros: 1, recordedAtEpoch: 2),
            DevActivitySessionRecord(id: "r3", dayKey: "2026-04-03", language: "Swift", durationSeconds: 1200, completedPomodoros: 1, recordedAtEpoch: 3),
            DevActivitySessionRecord(id: "r4", dayKey: "2026-04-04", language: "Swift", durationSeconds: 600, completedPomodoros: 1, recordedAtEpoch: 4),
            // Current 2-day streak in May (plus duplicate same-day record + invalid record)
            DevActivitySessionRecord(id: "r5", dayKey: "2026-05-02", language: "Swift", durationSeconds: 900, completedPomodoros: 1, recordedAtEpoch: 5),
            DevActivitySessionRecord(id: "r6", dayKey: "2026-05-03", language: "Swift", durationSeconds: 1500, completedPomodoros: 1, recordedAtEpoch: 6),
            DevActivitySessionRecord(id: "r7", dayKey: "2026-05-03", language: "Rust", durationSeconds: 600, completedPomodoros: 0, recordedAtEpoch: 7),
            DevActivitySessionRecord(id: "r-bad-date", dayKey: "2026-02-30", language: "Go", durationSeconds: 999, completedPomodoros: 1, recordedAtEpoch: 8),
            DevActivitySessionRecord(id: "r-zero", dayKey: "2026-05-03", language: "Go", durationSeconds: 0, completedPomodoros: 0, recordedAtEpoch: 9)
        ]

        // Today active (2026-05-03): current=2, longest=4
        let summaryToday = PomodoroAndActivityCore.summarize(records: streakRecords, todayKey: "2026-05-03")
        precondition(summaryToday.totalSeconds == 6000)
        precondition(summaryToday.todaySeconds == 2100)
        precondition(summaryToday.completedPomodoros == 6)
        precondition(summaryToday.currentStreakDays == 2)
        precondition(summaryToday.longestStreakDays == 4)
        precondition(summaryToday.byLanguage.count == 3)
        precondition(summaryToday.byLanguage[0].language == "Swift" && summaryToday.byLanguage[0].totalSeconds == 4200 && abs(summaryToday.byLanguage[0].percentage - 70.0) < 0.01)
        precondition(summaryToday.byLanguage[1].language == "Python" && summaryToday.byLanguage[1].totalSeconds == 1200)
        precondition(summaryToday.byLanguage[2].language == "Rust" && summaryToday.byLanguage[2].totalSeconds == 600)

        // Yesterday active when today has 0 yet (today = 2026-05-04): current=2, todaySeconds=0
        let summaryYesterday = PomodoroAndActivityCore.summarize(records: streakRecords, todayKey: "2026-05-04")
        precondition(summaryYesterday.todaySeconds == 0 && summaryYesterday.currentStreakDays == 2 && summaryYesterday.longestStreakDays == 4)

        // Broken gap (today = 2026-05-05): current=0, longest=4
        let summaryGap = PomodoroAndActivityCore.summarize(records: streakRecords, todayKey: "2026-05-05")
        precondition(summaryGap.currentStreakDays == 0 && summaryGap.longestStreakDays == 4)

        // Leap year boundary streak (2024-02-28 -> 2024-02-29 -> 2024-03-01)
        let leapRecords = [
            DevActivitySessionRecord(id: "l1", dayKey: "2024-02-28", language: "Swift", durationSeconds: 300, completedPomodoros: 1, recordedAtEpoch: 1),
            DevActivitySessionRecord(id: "l2", dayKey: "2024-02-29", language: "Swift", durationSeconds: 300, completedPomodoros: 1, recordedAtEpoch: 2),
            DevActivitySessionRecord(id: "l3", dayKey: "2024-03-01", language: "Swift", durationSeconds: 300, completedPomodoros: 1, recordedAtEpoch: 3)
        ]
        let leapSummary = PomodoroAndActivityCore.summarize(records: leapRecords, todayKey: "2024-03-01")
        precondition(leapSummary.currentStreakDays == 3 && leapSummary.longestStreakDays == 3)

        // C1 regression: Int.max saturation in summarize & PomodoroState.ticked(by:)
        let maxPomoState = PomodoroState(
            phase: .work,
            preset: .sprint15_3,
            remainingSeconds: 1,
            isRunning: true,
            completedWorkSessions: Int.max,
            activeLanguage: "Swift"
        )
        let saturatedPomoTick = maxPomoState.ticked(by: 1)
        precondition(saturatedPomoTick.didCompletePhase && saturatedPomoTick.state.completedWorkSessions == Int.max)

        let overflowRecords = [
            DevActivitySessionRecord(id: "ov1", dayKey: "2026-05-03", language: "Swift", durationSeconds: Int.max, completedPomodoros: Int.max, recordedAtEpoch: 1),
            DevActivitySessionRecord(id: "ov2", dayKey: "2026-05-03", language: "Swift", durationSeconds: 600, completedPomodoros: 5, recordedAtEpoch: 2)
        ]
        let overflowSummary = PomodoroAndActivityCore.summarize(records: overflowRecords, todayKey: "2026-05-03")
        precondition(overflowSummary.totalSeconds == Int.max)
        precondition(overflowSummary.todaySeconds == Int.max)
        precondition(overflowSummary.completedPomodoros == Int.max)
        precondition(overflowSummary.byLanguage.first?.totalSeconds == Int.max)

        // I4 regression: signed dayKey rejection ("2026-+5-+3") & case-insensitive language merging ("Swift" + "swift")
        let caseAndSignedRecords = [
            DevActivitySessionRecord(id: "c1", dayKey: "2026-05-03", language: "Swift", durationSeconds: 300, completedPomodoros: 1, recordedAtEpoch: 1),
            DevActivitySessionRecord(id: "c2", dayKey: "2026-05-03", language: "swift", durationSeconds: 600, completedPomodoros: 1, recordedAtEpoch: 2),
            DevActivitySessionRecord(id: "c-signed", dayKey: "2026-+5-+3", language: "Go", durationSeconds: 900, completedPomodoros: 2, recordedAtEpoch: 3)
        ]
        let mergedLangSummary = PomodoroAndActivityCore.summarize(records: caseAndSignedRecords, todayKey: "2026-05-03")
        precondition(mergedLangSummary.totalSeconds == 900 && mergedLangSummary.completedPomodoros == 2)
        precondition(mergedLangSummary.byLanguage.count == 1)
        precondition(mergedLangSummary.byLanguage[0].id == "swift")
        precondition(mergedLangSummary.byLanguage[0].language == "Swift")
        precondition(mergedLangSummary.byLanguage[0].totalSeconds == 900)
        if let filteredSignedData = PomodoroAndActivityCore.encodeRecords(caseAndSignedRecords) {
            let decodedFiltered = PomodoroAndActivityCore.decodeRecords(filteredSignedData)
            precondition(decodedFiltered.count == 2 && decodedFiltered.allSatisfy { $0.id != "c-signed" })
        } else {
            fatalError("Failed encoding valid records alongside signed dayKey record")
        }

        // Encode/decode records bounded to last 500 valid entries
        var manyRecords: [DevActivitySessionRecord] = []
        for idx in 1...525 {
            manyRecords.append(DevActivitySessionRecord(
                id: "m-\(idx)",
                dayKey: "2026-05-01",
                language: "Swift",
                durationSeconds: idx == 520 ? 0 : 60,
                completedPomodoros: 0,
                recordedAtEpoch: TimeInterval(idx)
            ))
        }
        let encodedRecs = PomodoroAndActivityCore.encodeRecords(manyRecords)
        precondition(encodedRecs != nil)
        let decodedRecs = PomodoroAndActivityCore.decodeRecords(encodedRecs ?? Data())
        precondition(decodedRecs.count == 500)
        precondition(decodedRecs.allSatisfy { $0.durationSeconds > 0 })
        precondition(decodedRecs.last?.id == "m-525")

        // 4. #38 30-Second Interactive Onboarding Tour
        precondition(OnboardingTourCore.demoFolderName == "Demo3012Tour")
        precondition(OnboardingTourCore.steps.count == 5)
        precondition(OnboardingTourCore.starterFiles.count == 4)

        let expectedIcons = ["doc.text.fill", "play.circle.fill", "terminal", "checkmark.shield.fill", "camera.viewfinder"]
        for (idx, step) in OnboardingTourCore.steps.enumerated() {
            precondition(step.stepIndex == idx + 1)
            precondition(step.iconName == expectedIcons[idx])
            precondition(AgentFilePatchEngine.isSafeRelativePath(step.targetRelativePath))
            precondition(!AgentContextSecretGuard.isSensitivePath(step.targetRelativePath))
            precondition(step.targetRelativePath.hasPrefix("Demo3012Tour/"))
        }

        let starterPaths = Set(OnboardingTourCore.starterFiles.map(\.relativePath))
        precondition(starterPaths == [
            "Demo3012Tour/README.md",
            "Demo3012Tour/index.html",
            "Demo3012Tour/app.js",
            "Demo3012Tour/main.py"
        ])
        for file in OnboardingTourCore.starterFiles {
            precondition(AgentFilePatchEngine.isSafeRelativePath(file.relativePath))
            precondition(!AgentContextSecretGuard.isSensitivePath(file.relativePath))
            precondition(!file.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
