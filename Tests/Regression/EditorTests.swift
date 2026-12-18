import Foundation

extension CoreRegressionTests {
    static func testEditorProToolsCore() throws {
        // 1. CodeFoldingAndStickyCore: brace blocks + Python indent blocks + sticky chain + collapsed preview
        let swiftCode = """
        struct AuthService {
            func verify(token: String) -> Bool {
                let ignored = "string { not a brace"
                // comment { not a brace
                if !token.isEmpty {
                    return true
                }
                return false
            }
        }
        """
        let swiftRegions = CodeFoldingAndStickyCore.detectFoldRegions(in: swiftCode, languageHint: "swift")
        precondition(swiftRegions.count == 3)
        precondition(swiftRegions[0].startLine == 1 && swiftRegions[0].endLine == 10 && swiftRegions[0].depth == 0)
        precondition(swiftRegions[1].startLine == 2 && swiftRegions[1].endLine == 9 && swiftRegions[1].depth == 1)
        precondition(swiftRegions[2].startLine == 5 && swiftRegions[2].endLine == 7 && swiftRegions[2].depth == 2)

        let swiftSticky = CodeFoldingAndStickyCore.stickyHeaderChain(in: swiftCode, atLine: 6, languageHint: "swift")
        precondition(swiftSticky.count == 2)
        precondition(swiftSticky[0].headerPreview.contains("struct AuthService"))
        precondition(swiftSticky[1].headerPreview.contains("func verify"))

        let foldedText = CodeFoldingAndStickyCore.collapsedPreview(
            of: swiftCode,
            foldedStartLines: [2],
            regions: swiftRegions
        )
        precondition(foldedText.contains("… // 7 lines folded"))
        precondition(!foldedText.contains("return true"))

        let pythonCode = """
        class Worker:
            def run(self, items):
                for item in items:
                    print(item)
                return True
        """
        let pyRegions = CodeFoldingAndStickyCore.detectFoldRegions(in: pythonCode, languageHint: "python")
        precondition(pyRegions.count == 3)
        precondition(pyRegions[0].startLine == 1 && pyRegions[0].endLine == 5 && pyRegions[0].depth == 0)
        precondition(pyRegions[1].startLine == 2 && pyRegions[1].endLine == 5 && pyRegions[1].depth == 1)
        precondition(pyRegions[2].startLine == 3 && pyRegions[2].endLine == 4 && pyRegions[2].depth == 2)

        let pySticky = CodeFoldingAndStickyCore.stickyHeaderChain(in: pythonCode, atLine: 4, languageHint: "python")
        precondition(pySticky.count == 2)
        precondition(pySticky[0].headerPreview.contains("class Worker"))
        precondition(pySticky[1].headerPreview.contains("def run"))

        // 2. EditorVisualDecorationCore: rainbow brackets, inline colors, local image references
        let bracketCode = "let x = foo([bar(1), \"{ignored}\"]) // (comment"
        let bracketSpans = EditorVisualDecorationCore.matchRainbowBrackets(in: bracketCode)
        precondition(bracketSpans.count == 3)
        precondition(bracketSpans[0].symbol == "(" && bracketSpans[0].depth == 0)
        precondition(bracketSpans[1].symbol == "[" && bracketSpans[1].depth == 1)
        precondition(bracketSpans[2].symbol == "(" && bracketSpans[2].depth == 2)

        let colorCode = "color: #f0a;\nbg: #1e293b;\nborder: rgb(255, 0, 128);\ninvalid: rgb(300, 0, 0);"
        let colorLiterals = EditorVisualDecorationCore.detectInlineColors(in: colorCode)
        precondition(colorLiterals.count == 3)
        precondition(colorLiterals[0].hexString == "#FF00AA" && colorLiterals[0].lineNumber == 1)
        precondition(colorLiterals[1].hexString == "#1E293B" && colorLiterals[1].lineNumber == 2)
        precondition(colorLiterals[2].hexString == "#FF0080" && colorLiterals[2].lineNumber == 3)
        let nsColor = colorCode as NSString
        precondition(nsColor.substring(with: colorLiterals[0].utf16Range) == "#f0a")
        precondition(nsColor.substring(with: colorLiterals[2].utf16Range) == "rgb(255, 0, 128)")

        let imageCode = """
        const logo = "assets/logo.png";
        const icon = './icons/app.svg';
        const remote = "https://cdn.example.com/banner.webp";
        const unsafe = "../private/leak.jpg";
        """
        let imageRefs = EditorVisualDecorationCore.detectInlineImageReferences(in: imageCode)
        precondition(imageRefs.count == 2)
        precondition(imageRefs[0].relativePath == "assets/logo.png" && imageRefs[0].lineNumber == 1)
        precondition(imageRefs[1].relativePath == "icons/app.svg" && imageRefs[1].lineNumber == 2)

        // 3. ProjectSearchReplaceCore: globs, regex search, previewReplace, SecretGuard .env exclusion
        precondition(ProjectSearchReplaceCore.matchesGlob("Sources/App.swift", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(ProjectSearchReplaceCore.matchesGlob("web/app.ts", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(!ProjectSearchReplaceCore.matchesGlob("Tests/AppTests.swift", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(!ProjectSearchReplaceCore.matchesGlob("node_modules/pkg/index.ts", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(!ProjectSearchReplaceCore.matchesGlob("README.md", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(ProjectSearchReplaceCore.matchesGlob("Sources/a1c.swift", pattern: "Sources/a?c.swift"))

        let searchFiles: [(path: String, content: String)] = [
            (path: "Sources/App.swift", content: "let id = \"token_42\"\nlet name = \"ok\""),
            (path: "Tests/AppTests.swift", content: "let id = \"token_99\""),
            (path: ".env", content: "API_TOKEN=token_999")
        ]
        let searchHits = ProjectSearchReplaceCore.search(
            files: searchFiles,
            query: #"token_\d+"#,
            isRegex: true,
            caseSensitive: true,
            globPattern: "*.swift, !Tests/*"
        )
        precondition(searchHits.count == 1)
        precondition(searchHits[0].filePath == "Sources/App.swift" && searchHits[0].lineNumber == 1)

        let unrestrictedHits = ProjectSearchReplaceCore.search(
            files: searchFiles,
            query: "token_",
            isRegex: false,
            caseSensitive: false,
            globPattern: ""
        )
        precondition(!unrestrictedHits.contains(where: { $0.filePath == ".env" }))

        let replacePreviews = ProjectSearchReplaceCore.previewReplace(
            files: searchFiles,
            query: #"token_(\d+)"#,
            replacement: "session_$1",
            isRegex: true,
            caseSensitive: true,
            globPattern: "*.swift, !Tests/*"
        )
        precondition(replacePreviews.count == 1)
        precondition(replacePreviews[0].matchCount == 1)
        precondition(replacePreviews[0].updatedContent.contains("session_42"))

        // 4. BookmarkAndTodoCore
        let todoFiles: [(path: String, content: String)] = [
            (path: "Sources/Engine.swift", content: "// TODO: optimize loop\n/* HACK: temporary guard */"),
            (path: "scripts/build.py", content: "# FIXME: retry on timeout\nprint('ok')"),
            (path: ".env", content: "# TODO: hidden secret")
        ]
        let todos = BookmarkAndTodoCore.scanTodos(in: todoFiles)
        precondition(todos.count == 3)
        precondition(todos[0].tag == "TODO" && todos[0].message == "optimize loop")
        precondition(todos[1].tag == "HACK" && todos[1].message == "temporary guard")
        precondition(todos[2].tag == "FIXME" && todos[2].filePath == "scripts/build.py")

        // 5. JupyterNotebookCore parse + serialize round-trip
        let notebook = JupyterNotebookDocument(
            languageName: "python",
            cells: [
                NotebookCell(id: "md-1", kind: .markdown, source: "# Demo\nNotes"),
                NotebookCell(id: "code-1", kind: .code, source: "x = 2 + 2\nprint(x)", outputs: ["4\n"], executionCount: 3)
            ]
        )
        let nbData = try JupyterNotebookCore.serialize(notebook)
        let parsedNotebook = try JupyterNotebookCore.parse(data: nbData)
        precondition(parsedNotebook == notebook)
        expectFailure { _ = try JupyterNotebookCore.parse(data: Data("not-json".utf8)) }

        // 6. HexDumpCore formatting + truncation cap
        let hexSample = Data("MZ\u{00}\u{01}Hello 3012 IDE!!Extra".utf8)
        let hexFormatted = HexDumpCore.format(data: hexSample, maxBytes: 16384)
        precondition(!hexFormatted.truncated)
        precondition(hexFormatted.totalBytes == hexSample.count)
        precondition(hexFormatted.rows.count == 2)
        precondition(hexFormatted.rows[0].offsetHex == "00000000")
        precondition(hexFormatted.rows[0].hexBytes.hasPrefix("4d 5a 00 01"))
        precondition(hexFormatted.rows[0].asciiPreview == "MZ..Hello 3012 I")
        precondition(hexFormatted.rows[1].offsetHex == "00000010")
        precondition(hexFormatted.rows[1].asciiPreview == "DE!!Extra")

        let truncatedHex = HexDumpCore.format(data: Data(repeating: 0x41, count: 64), maxBytes: 32)
        precondition(truncatedHex.truncated && truncatedHex.totalBytes == 64 && truncatedHex.rows.count == 2)

        // 7. VimMotionCore motions & edit semantics
        var vimText = "alpha beta\ngamma delta\nepsilon zeta"
        var vimLine = 0
        var vimCol = 0
        var vimMode: VimMode = .normal
        var vimYank = ""
        var vimPending = ""

        func applyVim(_ key: String) -> VimEditOutcome {
            let out = VimMotionCore.processKey(
                key,
                text: vimText,
                line: vimLine,
                column: vimCol,
                mode: vimMode,
                yankBuffer: vimYank,
                pendingOperator: &vimPending
            )
            vimText = out.text
            vimLine = out.cursorLine
            vimCol = out.cursorColumn
            vimMode = out.mode
            vimYank = out.yankBuffer
            return out
        }

        _ = applyVim("j")
        precondition(vimLine == 1 && vimCol == 0)
        _ = applyVim("w")
        precondition(vimLine == 1 && vimCol == 6)
        _ = applyVim("b")
        precondition(vimLine == 1 && vimCol == 0)
        _ = applyVim("k")
        precondition(vimLine == 0 && vimCol == 0)
        _ = applyVim("G")
        precondition(vimLine == 2 && vimCol == 0)
        _ = applyVim("g")
        precondition(vimPending == "g")
        _ = applyVim("g")
        precondition(vimPending.isEmpty && vimLine == 0 && vimCol == 0)
        _ = applyVim("yy")
        precondition(vimYank == "alpha beta")
        _ = applyVim("p")
        precondition(vimText.components(separatedBy: "\n").count == 4 && vimLine == 1)
        _ = applyVim("d")
        precondition(vimPending == "d")
        _ = applyVim("d")
        precondition(vimPending.isEmpty && vimText.components(separatedBy: "\n").count == 3)
        let saveOutcome = applyVim(":w")
        precondition(saveOutcome.requestedSave && saveOutcome.mode == .normal)
    }
}
