import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    // MARK: - Real On-Device Tool Execution (35 Power Tools + MCP)

    func runTool(
        _ invocation: AgentToolInvocation,
        runID: UUID,
        lookupKey: String? = nil,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService?,
        theosService: TheosBuildService?,
        lastConsoleOutput: String,
        diagnosticsSummary: String,
        aiService: AIAgentService
    ) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
        if workspace.isScanningTree {
            guard await workspace.waitForTree(), activeRunID == runID else { return (false, "Workspace changed.", []) }
        }
        switch invocation.tool {
        case .listFiles:
            let subDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            if !subDir.isEmpty && subDir != "." && AgentContextSecretGuard.isSensitivePath(subDir) {
                return (false, "Sensitive directory blocked by SecretGuard.", [])
            }
            let urls = workspace.flattenFiles(in: workspace.fileTree)
            let root = workspace.rootURL
            let offset = max(0, Int(invocation.arguments["offset"] ?? "") ?? 0)
            let limit = min(200, max(1, Int(invocation.arguments["limit"] ?? "") ?? 200))
            let listing = Task.detached(priority: .userInitiated) {
                var page: [String] = []
                var skipped = 0
                let all = WorkspaceManager.relativePaths(for: urls, under: root)
                for path in all.sorted() {
                    if Task.isCancelled { break }
                    guard subDir.isEmpty || subDir == "." || path.hasPrefix(subDir + "/") || path == subDir,
                          !AgentContextSecretGuard.isSensitivePath(path),
                          !Self.hasSymlinkInRelativeChain(path, under: root) else { continue }
                    if skipped < offset {
                        skipped += 1
                    } else if page.count == limit {
                        page.append("... (next_offset=\(skipped + page.count))")
                        break
                    } else {
                        page.append(path)
                    }
                }
                return page
            }
            let page = await withTaskCancellationHandler(operation: {
                await listing.value
            }, onCancel: { listing.cancel() })
            guard !Task.isCancelled, workspace.rootURL == root else { return (false, "Listing cancelled.", []) }
            return (true, page.isEmpty ? "(no files found)" : page.joined(separator: "\n"), [])

        case .readFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            let start = Int(invocation.arguments["start_line"] ?? "") ?? 1
            let result = await readAgentWindow(target, workspace, start, Int(invocation.arguments["end_line"] ?? ""), 200,
                                               lookup: invocation.arguments["start_line"] == nil ? lookupKey : nil)
            return (result.0, result.1, [])

        case .searchCode:
            let query = (invocation.arguments["query"] ?? invocation.arguments["pattern"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return (false, "Missing 'query' argument.", []) }
            let subDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            let useRegex = Self.parseBoolArg(invocation.arguments["regex"], default: false)
                || (invocation.arguments["pattern"] != nil && invocation.arguments["query"] == nil)
            let globArg = invocation.arguments["glob"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveGlob = (globArg?.isEmpty == false) ? globArg : nil
            let caseSensitive = Self.parseBoolArg(invocation.arguments["case_sensitive"], default: false)
            let contextLines = max(0, min(3, Int(invocation.arguments["context_lines"] ?? "0") ?? 0))
            let maxMatches = max(1, min(100, Int(invocation.arguments["max_matches"] ?? "60") ?? 60))

            return await searchInBatches(workspace: workspace, runID: runID, query: query,
                                         subDir: subDir, useRegex: useRegex, glob: effectiveGlob,
                                         caseSensitive: caseSensitive, contextLines: contextLines,
                                         maxMatches: maxMatches)

        case .semanticSearch:
            let query = (invocation.arguments["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return (false, "Missing 'query' argument.", []) }
            let topK = max(1, min(15, Int(invocation.arguments["top_k"] ?? "6") ?? 6))
            let index = await buildWorkspaceSemanticIndex(workspace: workspace)
            let hits = index.query(query, topK: topK)
            guard !hits.isEmpty else {
                return (true, "No semantic hits for '\(query)' across \(index.indexedFileCount) indexed files.", [])
            }
            let formatted = hits.map { h -> String in
                let syms = h.symbols.isEmpty ? "" : " | symbols: \(h.symbols.prefix(6).joined(separator: ", "))"
                return "• \(h.filePath) (score \(String(format: "%.2f", h.score))\(syms))\n  \(h.snippet.replacingOccurrences(of: "\n", with: "\n  "))"
            }.joined(separator: "\n\n")
            return (true, formatted, [])

        case .findSymbol:
            let sym = (invocation.arguments["symbol"] ?? invocation.arguments["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sym.isEmpty else { return (false, "Missing 'symbol' argument.", []) }
            let index = await buildWorkspaceSemanticIndex(workspace: workspace)
            let lowSym = sym.lowercased()
            let exactDefs = index.symbolDefinitions.filter { $0.name.lowercased() == lowSym }
            let fuzzyDefs = exactDefs.isEmpty
                ? index.symbolDefinitions.filter { $0.name.lowercased().contains(lowSym) }
                : exactDefs
            let callers = index.callers(of: sym)
            var sections: [String] = []
            if !fuzzyDefs.isEmpty {
                let defLines = fuzzyDefs.prefix(25).map { "\($0.filePath):\($0.lineNumber) [\($0.kind)] \($0.name)" }
                sections.append("Definitions (\(fuzzyDefs.count)):\n" + defLines.joined(separator: "\n"))
            } else {
                sections.append("Definitions: none found for '\(sym)'.")
            }
            if !callers.isEmpty {
                sections.append("Callers / References (\(callers.count)):\n" + callers.prefix(30).map { "- \($0)" }.joined(separator: "\n"))
            } else {
                sections.append("Callers / References: none found.")
            }
            if !["false", "0"].contains(invocation.arguments["include_references"]?.lowercased() ?? "") {
                let limit = min(24, max(1, Int(invocation.arguments["max_references"] ?? "") ?? 12))
                let search = Task.detached(priority: .userInitiated) {
                    index.referenceLocations(for: sym, limit: limit)
                }
                let locations = await withTaskCancellationHandler(operation: {
                    await search.value
                }, onCancel: { search.cancel() })
                guard !Task.isCancelled else { return (false, "Search cancelled.", []) }
                sections.append("Lexical sample across \(index.indexedFileCount) indexed files (case-sensitive, not verified calls):\n"
                    + (locations.isEmpty ? "No matches in sample." : locations.joined(separator: "\n")))
            }
            return (true, sections.joined(separator: "\n\n"), [])

        case .getDiagnostics:
            var reportLines: [String] = []
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath, workspace: workspace),
                      let content = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Invalid, restricted, or unreadable path: \(rawPath)", [])
                }
                let lang = CodeLanguage.detect(from: target.url, contentSample: String(content.prefix(600)))
                let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: content, language: lang)
                for d in diags.prefix(40) {
                    reportLines.append("\(target.rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                }
            } else if let tab = workspace.activeTab {
                let rel = workspace.relativePath(for: tab.fileURL)
                let canon = WorkspaceManager.canonicalPath(tab.fileURL)
                if !AgentContextSecretGuard.isSensitivePath(rel)
                    && !AgentContextSecretGuard.isSensitivePath(canon) {
                    if let intelligence, !intelligence.diagnostics.isEmpty {
                        for d in intelligence.diagnostics.prefix(30) {
                            reportLines.append("\(rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                        }
                    } else if !tab.isReadOnlyLargeFile {
                        let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: tab.content, language: tab.language)
                        for d in diags.prefix(30) {
                            reportLines.append("\(rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                        }
                    }
                }
            }
            return (true, reportLines.isEmpty ? "No syntax/lint diagnostics found (0 errors, 0 warnings)." : reportLines.joined(separator: "\n"), [])

        case .getConsoleLogs:
            let liveConsole = runner.consoleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = liveConsole.isEmpty ? lastConsoleOutput : liveConsole
            let tail = String(combined.suffix(4000))
            return (true, tail.isEmpty ? "(Console output is empty)" : tail, [])

        case .patchFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, AgentEditFeedback.blocked, [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, AgentEditFeedback.readOnly, [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open editor tabs before patching \(target.rel).", [])
            }
            guard let original = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024) else {
                return (false, "Target file not found or unreadable: \(target.rel)", [])
            }
            let patchBody = invocation.arguments["patch"] ?? invocation.rawBody
            let hunks = AgentFilePatchEngine.parseHunks(from: patchBody)
            guard !hunks.isEmpty else {
                return (false, "No valid <<<<<<< SEARCH / ======= / >>>>>>> REPLACE blocks found.", [])
            }
            switch AgentFilePatchEngine.apply(hunks: hunks, to: original) {
            case .failed(let reason):
                return (false, "Patch rejected: \(reason)", [])
            case .applied(let updated):
                let change = ProjectFileChange(path: target.rel, before: original, after: updated)
                do {
                    try await projectAgent.applyVPSChanges([change], label: "Agent Patch \(target.rel)", workspace: workspace)
                    let (_, added, removed) = BoundedLineDiff.preview(oldText: original, newText: updated)
                    let receipt = AgentEditFeedback.appliedLine(before: original, after: updated, hunks: hunks)
                    return (true, "Patched \(target.rel) (+\(added)/-\(removed) lines, checkpoint saved)." + receipt, [target.rel])
                } catch {
                    return (false, "Checkpoint write failed: \(error.localizedDescription)", [])
                }
            }

        case .multiEdit:
            let rawEdits = invocation.arguments["edits"] ?? invocation.rawBody
            guard let data = rawEdits.data(using: .utf8),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  !items.isEmpty else {
                return (false, "Invalid 'edits' JSON array for multi_edit.", [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open editor tabs before multi_edit.", [])
            }
            var originalByPath: [String: String?] = [:]
            var workingByPath: [String: String] = [:]
            var orderedPaths: [String] = []

            for (idx, item) in items.enumerated() {
                guard let rawPath = item["path"] as? String,
                      let target = resolveSafeFile(rawPath, workspace: workspace) else {
                    return (false, "Item #\(idx + 1) has invalid or restricted path.", [])
                }
                guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                    return (false, "Item #\(idx + 1) targets read-only large file: \(target.rel)", [])
                }
                if originalByPath.index(forKey: target.rel) == nil {
                    let inspection = Self.inspectExistingTextSnapshotForCheckpoint(
                        at: target.url,
                        rel: target.rel,
                        mustExist: false
                    )
                    guard inspection.ok else {
                        return (false, "Item #\(idx + 1): \(inspection.error ?? "Cannot inspect \(target.rel)")", [])
                    }
                    originalByPath.updateValue(inspection.snapshot, forKey: target.rel)
                    orderedPaths.append(target.rel)
                }

                if let patchStr = item["patch"] as? String, !patchStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let base: String?
                    if let cur = workingByPath[target.rel] {
                        base = cur
                    } else if let storedIdx = originalByPath.index(forKey: target.rel) {
                        base = originalByPath[storedIdx].value
                    } else {
                        base = nil
                    }
                    guard let existingText = base else {
                        return (false, "Item #\(idx + 1) cannot patch missing file: \(target.rel)", [])
                    }
                    let hunks = AgentFilePatchEngine.parseHunks(from: patchStr)
                    guard !hunks.isEmpty else {
                        return (false, "Item #\(idx + 1) has invalid SEARCH/REPLACE hunks for \(target.rel).", [])
                    }
                    switch AgentFilePatchEngine.apply(hunks: hunks, to: existingText) {
                    case .failed(let reason):
                        return (false, "Item #\(idx + 1) patch rejected for \(target.rel): \(reason)", [])
                    case .applied(let updated):
                        workingByPath[target.rel] = updated
                    }
                } else if let contentStr = item["content"] as? String {
                    workingByPath[target.rel] = contentStr
                } else {
                    return (false, "Item #\(idx + 1) for \(target.rel) must provide 'patch' or 'content'.", [])
                }
            }

            let changes: [ProjectFileChange] = orderedPaths.compactMap { rel in
                guard let afterText = workingByPath[rel] else { return nil }
                let beforeText: String? = originalByPath.index(forKey: rel).flatMap { originalByPath[$0].value }
                return ProjectFileChange(path: rel, before: beforeText, after: afterText)
            }
            guard !changes.isEmpty else {
                return (false, "No valid file changes produced by multi_edit.", [])
            }
            do {
                try await projectAgent.applyVPSChanges(changes, label: "Agent Multi-Edit (\(changes.count) files)", workspace: workspace)
                let summaryList = changes.map(\.path).joined(separator: ", ")
                return (true, "Applied atomic checkpoint across \(changes.count) file(s): \(summaryList).", changes.map(\.path))
            } catch {
                return (false, "Multi-edit atomic checkpoint failed: \(error.localizedDescription)", [])
            }

        case .writeFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, AgentEditFeedback.blocked, [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, AgentEditFeedback.readOnly, [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open editor tabs before writing \(target.rel).", [])
            }
            let newContent = invocation.arguments["content"] ?? invocation.rawBody
            let inspection = Self.inspectExistingTextSnapshotForCheckpoint(
                at: target.url,
                rel: target.rel,
                mustExist: false
            )
            guard inspection.ok else {
                return (false, inspection.error ?? "Cannot inspect existing file: \(target.rel)", [])
            }
            let existing = inspection.snapshot
            let change = ProjectFileChange(path: target.rel, before: existing, after: newContent)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Write \(target.rel)", workspace: workspace)
                let lineCount = newContent.components(separatedBy: "\n").count
                return (true, "Saved \(target.rel) (\(lineCount) lines, checkpoint recorded).", [target.rel])
            } catch {
                return (false, "Checkpoint write failed: \(error.localizedDescription)", [])
            }

        case .renameMoveFile:
            let rawFrom = invocation.arguments["from"] ?? invocation.arguments["source"] ?? invocation.arguments["path"] ?? ""
            let rawTo = invocation.arguments["to"] ?? invocation.arguments["destination"] ?? invocation.arguments["new_path"] ?? ""
            guard let src = resolveSafeFile(rawFrom, workspace: workspace),
                  let dst = resolveSafeFile(rawTo, workspace: workspace) else {
                return (false, "Invalid or restricted source/destination path.", [])
            }
            guard src.rel != dst.rel else {
                return (false, "Source and destination paths are identical.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: src.url, workspace: workspace),
                  !isReadOnlyLargeOpenTab(url: dst.url, workspace: workspace) else {
                return (false, "Cannot rename/move read-only large file.", [])
            }
            guard FileManager.default.fileExists(atPath: src.url.path) else {
                return (false, "Source file does not exist: \(src.rel)", [])
            }
            guard !FileManager.default.fileExists(atPath: dst.url.path) else {
                return (false, "Destination already exists: \(dst.rel)", [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open tabs before moving \(src.rel).", [])
            }
            guard let existingText = TextFileTransaction.readSnapshot(at: src.url, maxBytes: 1024 * 1024) else {
                return (false, "Only UTF-8 text files <= 1 MiB can be moved safely with checkpoint rollback: \(src.rel)", [])
            }
            let changes = [
                ProjectFileChange(path: src.rel, before: existingText, after: nil),
                ProjectFileChange(path: dst.rel, before: nil, after: existingText)
            ]
            do {
                try await projectAgent.applyVPSChanges(changes, label: "Agent Move \(src.rel) → \(dst.rel)", workspace: workspace)
                return (true, "Moved \(src.rel) → \(dst.rel) (atomic checkpoint recorded).", [dst.rel])
            } catch {
                return (false, "Rename/move failed: \(error.localizedDescription)", [])
            }

        case .deleteFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            var preStat = Darwin.stat()
            guard Darwin.lstat(target.url.path, &preStat) == 0 else {
                return (false, "File does not exist: \(target.rel)", [])
            }
            let preType = UInt32(preStat.st_mode) & UInt32(S_IFMT)
            if preType == UInt32(S_IFDIR) {
                return (false, "Cannot delete directory with delete_file: \(target.rel)", [])
            }
            guard preType == UInt32(S_IFREG) else {
                return (false, "Cannot delete non-regular file (symlink/special file): \(target.rel)", [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open editor tabs before deleting \(target.rel).", [])
            }
            let inspection = Self.inspectExistingTextSnapshotForCheckpoint(
                at: target.url,
                rel: target.rel,
                mustExist: true
            )
            guard inspection.ok, let existing = inspection.snapshot else {
                return (false, inspection.error ?? "Cannot snapshot file before deleting: \(target.rel)", [])
            }
            let change = ProjectFileChange(path: target.rel, before: existing, after: nil)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Delete \(target.rel)", workspace: workspace)
                return (true, "Deleted \(target.rel) (checkpoint recorded for 1-tap restore).", [target.rel])
            } catch {
                return (false, "Delete failed: \(error.localizedDescription)", [])
            }

        case .runLocalJS:
            let codeToRun: String
            let entryLabel: String
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath, workspace: workspace),
                      let source = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Could not read JS file: \(rawPath)", [])
                }
                codeToRun = source
                entryLabel = target.rel
            } else {
                codeToRun = invocation.arguments["code"] ?? invocation.rawBody
                entryLabel = "agent_inline.js"
            }
            guard !codeToRun.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Empty JavaScript code.", [])
            }
            let res = await runner.executeCodeSnapshot(
                code: codeToRun,
                language: .javascript,
                fileName: entryLabel,
                stdin: "",
                sshService: nil,
                projectRoot: workspace.rootURL,
                entryPath: entryLabel,
                bypassCache: true
            )
            return (!res.failed, "[\(res.backend) • \(res.durationMs)ms]\n\(res.output)", [])

        case .runLocalSQL:
            let sqlText: String
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath, workspace: workspace),
                      let source = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Could not read SQL file: \(rawPath)", [])
                }
                sqlText = source
            } else {
                sqlText = invocation.arguments["sql"] ?? invocation.rawBody
            }
            guard !sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Empty SQL script.", [])
            }
            let dbArg = (invocation.arguments["database"] ?? ":memory:").trimmingCharacters(in: .whitespacesAndNewlines)
            let dbPath: String
            if dbArg.isEmpty || dbArg == ":memory:" {
                dbPath = ":memory:"
            } else if let targetDB = resolveSafeFile(dbArg, workspace: workspace) {
                dbPath = targetDB.url.path
            } else {
                return (false, "Invalid or restricted SQLite database path: \(dbArg)", [])
            }
            let cancelFlag = AgentCancelFlag()
            let sqlResult = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    SQLiteRunnerCore.execute(
                        sql: sqlText,
                        databasePath: dbPath,
                        timeoutSeconds: 6.0,
                        maxRowsPerQuery: 200,
                        isCancelled: { cancelFlag.isCancelled }
                    )
                }.value
            } onCancel: {
                cancelFlag.cancel()
            }
            return (!sqlResult.failed, "[SQLite3 • \(sqlResult.statementsExecuted) stmt(s) • \(sqlResult.rowsReturned) row(s)]\n\(sqlResult.output)", [])

        case .runSSHCommand:
            let cmd = (invocation.arguments["command"] ?? invocation.rawBody).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return (false, "Empty SSH command.", []) }
            guard sshService.isConnected else {
                return (false, "No VPS SSH connection active. Connect a VPS in Connections Hub first.", [])
            }
            if let result = await projectAgent.runTest(command: cmd, workspace: workspace, ssh: sshService) {
                return (result.exitCode == 0, "Exit \(result.exitCode)\n\(result.evidence)", [])
            }
            return (false, projectAgent.errorMessage ?? "SSH command did not run.", [])

        case .triggerTheosBuild:
            guard let theosService else {
                return (false, "Theos build service is unavailable in this context.", [])
            }
            guard !theosService.isBuilding else {
                return (false, "A Theos build is already in progress.", [])
            }
            let projectRoot = theosService.resolveTheosProjectRoot(
                activeFileURL: workspace.activeTab?.fileURL,
                workspaceRoot: workspace.rootURL
            ) ?? workspace.rootURL
            guard theosService.isTheosWorkspace(projectRoot) else {
                return (false, "Current workspace does not appear to be a Theos tweak project (missing Makefile / control / .x/.xm).", [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open tabs before starting Theos build.", [])
            }
            let prevClean = theosService.cleanBuildOnServer
            if (invocation.arguments["clean"] ?? "").lowercased() == "true" {
                theosService.cleanBuildOnServer = true
            }
            theosService.startBuild(
                workspaceRoot: projectRoot,
                sshService: sshService,
                runner: runner,
                workspace: workspace,
                onWorkspaceChanged: { workspace.reloadTree() }
            )
            let deadline = Date().addingTimeInterval(180)
            while theosService.isBuilding {
                if Task.isCancelled || self.activeRunID != runID {
                    theosService.cancelBuild()
                    theosService.cleanBuildOnServer = prevClean
                    return (false, "Theos build cancelled.", [])
                }
                if Date() > deadline {
                    theosService.cancelBuild()
                    theosService.cleanBuildOnServer = prevClean
                    return (false, "Theos build timed out after 180s.", [])
                }
                do {
                    try await Task.sleep(nanoseconds: 300_000_000)
                } catch {
                    theosService.cancelBuild()
                    theosService.cleanBuildOnServer = prevClean
                    return (false, "Theos build interrupted.", [])
                }
            }
            theosService.cleanBuildOnServer = prevClean
            let log = theosService.buildLog
            let status = theosService.buildStatusText
            let artifactNames = theosService.downloadedArtifacts.map(\.name)
            let errorLines = log
                .components(separatedBy: "\n")
                .filter { line in
                    let low = line.lowercased()
                    return low.contains(": error:") || low.contains("fatal error:") || low.contains("ld: ") || low.contains("make: ***")
                }
            let statusLow = status.lowercased()
            let failed = !errorLines.isEmpty
                || statusLow.contains("lỗi")
                || statusLow.contains("thất bại")
                || statusLow.contains("huỷ")
                || statusLow.contains("fail")
                || statusLow.contains("error")
            var summary = "Theos Build Status: \(status)"
            if !artifactNames.isEmpty {
                summary += "\nArtifacts: \(artifactNames.joined(separator: ", "))"
            }
            if !errorLines.isEmpty {
                summary += "\nCompiler Errors:\n" + errorLines.prefix(25).joined(separator: "\n")
            }
            summary += "\n\nLog tail:\n" + String(log.suffix(3500))
            return (!failed, summary, [])

        case .gitStatus:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
            let changed = gitService.changedFiles
                .filter { !AgentContextSecretGuard.isSensitivePath($0.relativePath) }
                .map { "[\($0.statusBadge)] \($0.relativePath)" }
            let header = "Branch: \(gitService.currentBranch) • Changed: \(changed.count)"
            return (true, changed.isEmpty ? "\(header)\nWorking tree clean." : "\(header)\n" + changed.prefix(80).joined(separator: "\n"), [])

        case .gitDiff:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let safe = resolveSafeFile(rawPath, workspace: workspace) else {
                    return (false, "Invalid, symlinked, or sensitive path blocked by SecretGuard: \(rawPath)", [])
                }
                let preview = gitService.diffPreview(for: safe.rel, workspaceRoot: workspace.rootURL)
                return (true, preview.isEmpty ? "No diff for \(safe.rel)." : preview, [])
            }
            let safeChanged = gitService.changedFiles.filter { item in
                !AgentContextSecretGuard.isSensitivePath(item.relativePath)
                    && !Self.hasSymlinkInRelativeChain(item.relativePath, under: workspace.rootURL)
            }
            let summaries = safeChanged.prefix(8).map { item -> String in
                let d = gitService.diffPreview(for: item.relativePath, workspaceRoot: workspace.rootURL)
                return "--- \(item.relativePath) ---\n\(String(d.prefix(1200)))"
            }
            return (true, summaries.isEmpty ? "Working tree clean." : summaries.joined(separator: "\n\n"), [])

        case .gitCommit:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            let msg = (invocation.arguments["message"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !msg.isEmpty else { return (false, "Missing 'message' argument for git_commit.", []) }
            var selectedSet: Set<String>? = nil
            if let rawPaths = invocation.arguments["paths"], !rawPaths.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let items = OnDeviceAgentPolicyEvaluator.parsePathList(from: rawPaths)
                    .map { Self.normalizeRelativePath($0) }
                    .filter { !$0.isEmpty }
                for item in items {
                    guard resolveSafeFile(item, workspace: workspace) != nil else {
                        return (false, "Unsafe or sensitive path rejected for commit: \(item)", [])
                    }
                }
                selectedSet = Set(items)
            }
            let didCommit = await gitService.commitAll(
                message: msg,
                workspaceRoot: workspace.rootURL,
                sshService: sshService,
                selectedPaths: selectedSet
            )
            let banner = gitService.statusBanner
            let blocked = !gitService.lastSecretGuardFindings.isEmpty
            return (didCommit && !blocked, banner.isEmpty ? (didCommit ? "Commit completed." : "Commit failed.") : banner, [])

        case .webFetchDocs:
            let rawURL = (invocation.arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(rawURL),
                  let url = URL(string: rawURL) else {
                return (false, "Blocked unsafe or non-public HTTPS URL (SSRF guard): \(rawURL)", [])
            }
            return await fetchPublicDocs(url: url)

        case .webSearch:
            let rawQuery = invocation.arguments["query"] ?? invocation.rawBody
            let maxResults = max(1, min(5, Int(invocation.arguments["max_results"] ?? "5") ?? 5))
            let result = await executeWebSearch(query: rawQuery, maxResults: maxResults)
            return (result.ok, result.summary, [])

        case .grepRegex:
            let pattern = (invocation.arguments["pattern"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else {
                return (false, "Missing 'pattern' argument for grep_regex.", [])
            }
            let globArg = invocation.arguments["glob"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveGlob = (globArg?.isEmpty == false) ? globArg : nil
            let caseSensitive = Self.parseBoolArg(invocation.arguments["case_sensitive"], default: false)
            let contextLines = max(0, min(3, Int(invocation.arguments["context_lines"] ?? "1") ?? 1))
            let maxMatches = max(1, min(100, Int(invocation.arguments["max_matches"] ?? "40") ?? 40))

            let files = workspace.flattenFiles(in: workspace.fileTree)
            var collected: [(path: String, content: String)] = []
            collected.reserveCapacity(min(files.count, 200))
            for fileURL in files {
                if Task.isCancelled || collected.count >= 200 { break }
                let rel = workspace.relativePath(for: fileURL)
                if let g = effectiveGlob, !AgentToolkitV3Core.matchGlob(rel, pattern: g) { continue }
                guard let safe = resolveSafeFile(rel, workspace: workspace),
                      let text = readLiveText(url: safe.url, workspace: workspace, maxBytes: 256 * 1024) else {
                    continue
                }
                collected.append((path: safe.rel, content: text))
            }

            do {
                let hits = try AgentToolkitV3Core.grepRegex(
                    files: collected,
                    pattern: pattern,
                    glob: effectiveGlob,
                    caseSensitive: caseSensitive,
                    contextLines: contextLines,
                    maxMatches: maxMatches
                )
                guard !hits.isEmpty else {
                    return (true, "No regex matches for /\(pattern)/ across \(collected.count) file(s).", [])
                }
                let formatted = hits.map { hit -> String in
                    if contextLines > 0 && !hit.contextLines.isEmpty {
                        let ctx = hit.contextLines.map { "  \(String($0.prefix(160)))" }.joined(separator: "\n")
                        return "• \(hit.path):\(hit.line)\n\(ctx)"
                    }
                    return "\(hit.path):\(hit.line): \(String(hit.matchedLine.trimmingCharacters(in: .whitespaces).prefix(160)))"
                }.joined(separator: "\n")
                return (true, "Matched \(hits.count) hit(s) for /\(pattern)/:\n\(formatted)", [])
            } catch {
                return (false, "Invalid regex pattern '\(pattern)': \(error.localizedDescription)", [])
            }

        case .getFileOutline:
            guard let rawPath = invocation.arguments["path"],
                  let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard let text = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                return (false, "Could not read UTF-8 text file (missing, binary, or >512 KiB): \(target.rel)", [])
            }
            let symbols = AgentToolkitV3Core.extractFileOutline(
                content: text,
                fileExtension: target.url.pathExtension
            )
            guard !symbols.isEmpty else {
                return (true, "No structural outline symbols detected in \(target.rel).", [])
            }
            let lines = symbols.map { sym -> String in
                let rangeLabel = sym.startLine == sym.endLine ? "L\(sym.startLine)" : "L\(sym.startLine)–L\(sym.endLine)"
                return "\(rangeLabel) \(sym.kind) \(sym.signature)"
            }
            return (true, "Outline for \(target.rel) (\(symbols.count) symbol(s)):\n" + lines.joined(separator: "\n"), [])

        case .readMultipleFiles:
            let rawPaths = invocation.arguments["paths"] ?? invocation.rawBody
            let specs = OnDeviceAgentPolicyEvaluator.parsePathList(from: rawPaths)
            guard !specs.isEmpty else {
                return (false, "Missing 'paths' argument for read_multiple_files.", [])
            }
            let maxLinesPerFile = max(10, min(250, Int(invocation.arguments["max_lines_per_file"] ?? "120") ?? 120))
            let cappedSpecs = Array(specs.prefix(5))
            let root = workspace.rootURL
            var sections = AgentFileSections()
            var anySuccess = false
            for (index, spec) in cappedSpecs.enumerated() {
                let parsed = OnDeviceAgentPolicyEvaluator.splitPathAndLineRange(spec)
                let result: (Bool, String)
                if let target = resolveSafeFile(parsed.path, workspace: workspace) {
                    result = await readAgentWindow(target, workspace, parsed.startLine ?? 1, parsed.endLine, maxLinesPerFile)
                } else {
                    result = (false, "Path #\(index + 1): Invalid or restricted file path.")
                }
                guard !Task.isCancelled, workspace.rootURL == root else {
                    return (false, "Workspace changed or cancelled.", [])
                }
                guard sections.append(result.1, index: index) else { return (anySuccess, sections.text, []) }
                anySuccess = anySuccess || result.0
            }
            let suffix = specs.count > 5 ? "\n(Capped at 5 files per call; \(specs.count - 5) additional path(s) omitted.)" : ""
            return (anySuccess, sections.text + suffix, [])

        case .applyUnifiedDiff:
            guard let rawPath = invocation.arguments["path"],
                  let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, AgentEditFeedback.blocked, [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, AgentEditFeedback.readOnly, [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open editor tabs before applying diff to \(target.rel).", [])
            }
            let diffText = invocation.arguments["diff"] ?? invocation.rawBody
            guard !diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Missing 'diff' argument for apply_unified_diff.", [])
            }
            let diskSnapshot = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
            let fileExistsOnDisk = FileManager.default.fileExists(atPath: target.url.path)
            let isPureCreateDiff = diskSnapshot == nil && !fileExistsOnDisk && diffText.contains("@@ -0,0")
            guard let original = diskSnapshot ?? (isPureCreateDiff ? "" : nil) else {
                return (false, "Target file not found or unreadable: \(target.rel)", [])
            }
            let applied = AgentToolkitV3Core.applyUnifiedDiff(original: original, diffText: diffText)
            guard applied.failedHunks == 0 && applied.appliedHunks > 0 else {
                return (false, "Unified diff rejected for \(target.rel): \(applied.errorSummary ?? "Hunk alignment failed.")", [])
            }
            let change = ProjectFileChange(path: target.rel, before: diskSnapshot, after: applied.updatedContent)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Diff \(target.rel)", workspace: workspace)
                let (_, added, removed) = BoundedLineDiff.preview(oldText: original, newText: applied.updatedContent)
                return (true, "Applied unified diff to \(target.rel) (\(applied.appliedHunks) hunk(s), +\(added)/-\(removed) lines, checkpoint saved).", [target.rel])
            } catch {
                return (false, "Checkpoint write failed: \(error.localizedDescription)", [])
            }

        case .batchReplaceInProject:
            let search = invocation.arguments["search"] ?? ""
            guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Missing non-empty 'search' argument for batch_replace_in_project.", [])
            }
            let replacement = invocation.arguments["replacement"] ?? ""
            let isRegex = Self.parseBoolArg(invocation.arguments["is_regex"], default: false)
            let caseSensitive = Self.parseBoolArg(invocation.arguments["case_sensitive"], default: true)
            let dryRun = Self.parseBoolArg(invocation.arguments["dry_run"], default: false)
            let maxFiles = max(1, min(60, Int(invocation.arguments["max_files"] ?? "25") ?? 25))
            let globArg = invocation.arguments["glob"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveGlob = (globArg?.isEmpty == false) ? globArg : nil

            if !dryRun {
                guard await workspace.saveAllTabsAsync() else {
                    return (false, "Could not save open editor tabs before batch_replace_in_project.", [])
                }
            }

            let files = workspace.flattenFiles(in: workspace.fileTree)
            var collected: [(path: String, content: String)] = []
            var originalByPath: [String: String] = [:]
            for fileURL in files {
                if Task.isCancelled || collected.count >= 250 { break }
                let rel = workspace.relativePath(for: fileURL)
                if let g = effectiveGlob, !AgentToolkitV3Core.matchGlob(rel, pattern: g) { continue }
                guard let safe = resolveSafeFile(rel, workspace: workspace),
                      !isReadOnlyLargeOpenTab(url: safe.url, workspace: workspace),
                      let text = readLiveText(url: safe.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    continue
                }
                collected.append((path: safe.rel, content: text))
                originalByPath[safe.rel] = text
            }

            do {
                let matches = try AgentToolkitV3Core.batchReplace(
                    files: collected,
                    search: search,
                    replacement: replacement,
                    isRegex: isRegex,
                    glob: effectiveGlob,
                    caseSensitive: caseSensitive,
                    maxFiles: maxFiles
                )
                guard !matches.isEmpty else {
                    return (true, "No matches found for '\(search)' across \(collected.count) file(s).", [])
                }
                let totalReplacements = matches.reduce(0) { $0 + $1.replacementCount }
                if dryRun {
                    let preview = matches.map { "- \($0.path): \($0.replacementCount) replacement(s)" }.joined(separator: "\n")
                    return (true, "Dry-run preview: \(totalReplacements) replacement(s) across \(matches.count) file(s) (no files modified):\n\(preview)", [])
                }

                let changes: [ProjectFileChange] = matches.map { m in
                    ProjectFileChange(path: m.path, before: originalByPath[m.path], after: m.updatedContent)
                }
                try await projectAgent.applyVPSChanges(changes, label: "Agent Batch Replace (\(changes.count) files)", workspace: workspace)
                let summaryLines = matches.map { "- \($0.path) (\($0.replacementCount))" }.joined(separator: "\n")
                return (true, "Applied \(totalReplacements) replacement(s) across \(changes.count) file(s) in 1 atomic checkpoint:\n\(summaryLines)", changes.map(\.path))
            } catch {
                return (false, "Batch replace failed: \(error.localizedDescription)", [])
            }

        case .undoLastCheckpoint:
            let appliedCheckpoints = projectAgent.checkpoints.filter { $0.state == .applied || $0.state == .recoveryRequired }
            let targetSummary: ProjectCheckpointSummary? = {
                for cpID in lastRunCheckpointIDs {
                    if let match = appliedCheckpoints.first(where: { $0.id == cpID }) {
                        return match
                    }
                }
                return appliedCheckpoints.first ?? projectAgent.checkpoints.first
            }()
            guard let targetCP = targetSummary else {
                return (false, "No workspace Checkpoint available to undo.", [])
            }
            guard targetCP.state != .restored else {
                return (false, "Checkpoint '\(targetCP.label)' has already been restored.", [])
            }
            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
                return (false, "Checkpoint rollback skipped: another workspace checkpoint operation is currently in progress.", [])
            }
            guard await workspace.saveAllTabsAsync() else {
                return (false, "Checkpoint rollback failed: could not save open editor tabs before restoring '\(targetCP.label)'.", [])
            }
            projectAgent.errorMessage = nil
            await projectAgent.restore(targetCP.id, workspace: workspace, ai: aiService)
            if let err = projectAgent.errorMessage, !err.isEmpty {
                return (false, "Checkpoint rollback failed: \(err)", [])
            }
            let updatedCP = projectAgent.checkpoints.first(where: { $0.id == targetCP.id })
            guard updatedCP?.state == .restored else {
                return (false, "Checkpoint rollback did not complete for '\(targetCP.label)' (workspace state unchanged).", [])
            }
            lastRunCheckpointIDs.removeAll { $0 == targetCP.id }
            semanticIndexMutationEpoch &+= 1
            semanticIndexCache = nil
            return (true, "Restored checkpoint '\(targetCP.label)' (\(targetCP.count) file(s)). Workspace tabs and file tree synced.", [])

        case .inspectLivePreview:
            guard let telemetry = Self.livePreviewTelemetryProvider?() else {
                return (true, "Live Preview telemetry unavailable (Live Server not initialized or preview panel closed).", [])
            }
            var lines: [String] = [
                "Live Server Status: \(telemetry.isRunning ? "RUNNING" : "STOPPED")",
                "URL: \(telemetry.url ?? "(none)")",
                "Port: \(telemetry.port.map(String.init) ?? "(none)")"
            ]
            if telemetry.consoleErrors.isEmpty {
                lines.append("F12 JS Console Errors: (none)")
            } else {
                lines.append("F12 JS Console Errors (\(telemetry.consoleErrors.count)):\n" + telemetry.consoleErrors.suffix(20).map { "- \($0)" }.joined(separator: "\n"))
            }
            if telemetry.networkErrors.isEmpty {
                lines.append("Failed Network Requests: (none)")
            } else {
                lines.append("Failed Network Requests (\(telemetry.networkErrors.count)):\n" + telemetry.networkErrors.suffix(20).map { "- \($0)" }.joined(separator: "\n"))
            }
            return (true, lines.joined(separator: "\n"), [])

        case .runHTTPRequest:
            let rawURL = (invocation.arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let telemetry = Self.livePreviewTelemetryProvider?()
            let livePort = (telemetry?.isRunning == true) ? telemetry?.port : nil
            guard AgentToolkitV3Core.isAllowedAgentHTTPURL(rawURL, allowedLiveServerPort: livePort),
                  let url = URL(string: rawURL) else {
                return (false, "Blocked unsafe HTTP URL (SSRF guard): \(rawURL)", [])
            }
            let rawMethod = (invocation.arguments["method"] ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let method = rawMethod.isEmpty ? "GET" : rawMethod
            return await executeAgentHTTPRequest(
                url: url,
                method: method,
                headersJSON: invocation.arguments["headers"],
                body: invocation.arguments["body"],
                allowedLiveServerPort: livePort
            )

        case .gitLog, .gitLogAndBranch:
            let limit = max(1, min(30, Int(invocation.arguments["limit"] ?? "15") ?? 15))
            let includeConflicts = Self.parseBoolArg(invocation.arguments["include_conflicts"], default: true)
            var sections: [String] = []
            var fetchedFromSSH = false

            if sshService.isConnected, let remoteDir = sshService.remoteDirectoryBound(to: workspace.rootURL) {
                let branchRes = await sshService.executeGitCommandOnVPS(["branch", "--show-current"], in: remoteDir, timeoutSeconds: 15)
                let logRes = await sshService.executeGitCommandOnVPS(["log", "-n", "\(limit)", "--oneline"], in: remoteDir, timeoutSeconds: 15)
                if branchRes.exitCode == 0 || logRes.exitCode == 0 {
                    fetchedFromSSH = true
                    let branch = branchRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    sections.append("Branch (VPS): \(branch.isEmpty ? "(detached)" : branch)")
                    let logOut = logRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    sections.append("Recent Commits (last \(limit)):\n" + (logOut.isEmpty ? "(no commits)" : logOut))
                }
            }

            if !fetchedFromSSH {
                if let gitService {
                    if gitService.commits.isEmpty {
                        await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
                    }
                    sections.append("Branch: \(gitService.currentBranch) • Changed files: \(gitService.changedFiles.count)")
                    let formatter = ISO8601DateFormatter()
                    let commitLines = gitService.commits.prefix(limit).map { c in
                        "[\(String(c.id.prefix(8)))] \(formatter.string(from: c.timestamp)) • \(c.message)"
                    }
                    sections.append("Recent Commits:\n" + (commitLines.isEmpty ? "(no local commits recorded yet)" : commitLines.joined(separator: "\n")))
                } else {
                    sections.append("Git service unavailable.")
                }
            }

            if includeConflicts {
                // Scan workspace files for Git merge conflict markers
                var conflictedFiles: [String] = []
                let files = workspace.flattenFiles(in: workspace.fileTree)
                for fileURL in files.prefix(150) {
                    let rel = workspace.relativePath(for: fileURL)
                    if AgentContextSecretGuard.isSensitivePath(rel) { continue }
                    if Self.hasSymlinkInRelativeChain(rel, under: workspace.rootURL) { continue }
                    if let text = readLiveText(url: fileURL, workspace: workspace, maxBytes: 256 * 1024),
                       GitMergeConflictCore.hasConflictMarkers(text) {
                        conflictedFiles.append(rel)
                        if conflictedFiles.count >= 25 { break }
                    }
                }
                if conflictedFiles.isEmpty {
                    sections.append("Merge Conflicts: none detected.")
                } else {
                    sections.append("Merge Conflicts (\(conflictedFiles.count) file(s)):\n" + conflictedFiles.map { "- \($0)" }.joined(separator: "\n"))
                }
            }
            return (true, sections.joined(separator: "\n\n"), [])

        case .resolveMergeConflict:
            guard let rawPath = invocation.arguments["path"],
                  let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, "Cannot edit read-only large file: \(target.rel)", [])
            }
            guard let liveText = readLiveText(url: target.url, workspace: workspace, maxBytes: 1024 * 1024) else {
                return (false, "Could not read file: \(target.rel)", [])
            }
            let modeArg = (invocation.arguments["mode"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let choiceArg = (invocation.arguments["choice"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let parsedLive = GitMergeConflictCore.parse(liveText)
            guard !parsedLive.conflicts.isEmpty else {
                return (true, "No Git merge conflict markers found in \(target.rel).", [])
            }

            if modeArg == "inspect" || (modeArg.isEmpty && choiceArg.isEmpty) {
                let hunkSummaries = parsedLive.conflicts.map { block -> String in
                    let curLabel = block.currentLabel.isEmpty ? "CURRENT" : block.currentLabel
                    let incLabel = block.incomingLabel.isEmpty ? "INCOMING" : block.incomingLabel
                    return """
                    Conflict #\(block.index) (lines \(block.startLine)–\(block.endLine)): \(curLabel) vs \(incLabel)
                    --- CURRENT ---
                    \(String(block.currentContent.prefix(400)))
                    --- INCOMING ---
                    \(String(block.incomingContent.prefix(400)))
                    """
                }.joined(separator: "\n\n")
                return (true, "Found \(parsedLive.conflicts.count) conflict(s) in \(target.rel):\n\n\(hunkSummaries)", [])
            }

            let resolvedChoice: MergeConflictChoice
            switch choiceArg {
            case "keep_current", "keepcurrent", "current", "ours":
                resolvedChoice = .keepCurrent
            case "keep_incoming", "keepincoming", "incoming", "theirs":
                resolvedChoice = .keepIncoming
            case "keep_both", "keepboth", "both":
                resolvedChoice = .keepBoth
            case "custom":
                resolvedChoice = .custom
            default:
                return (false, "Invalid 'choice' ('\(choiceArg)'). Use keep_current, keep_incoming, keep_both, or custom.", [])
            }

            let customContent = invocation.arguments["custom_content"] ?? invocation.rawBody
            if resolvedChoice == .custom && invocation.arguments["custom_content"] == nil && invocation.rawBody.isEmpty {
                return (false, "Choice 'custom' requires a 'custom_content' argument.", [])
            }

            guard await workspace.saveAllTabsAsync() else {
                return (false, "Could not save open editor tabs before resolving conflict in \(target.rel).", [])
            }
            guard let diskText = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024) else {
                return (false, "Target file unreadable on disk: \(target.rel)", [])
            }
            var doc = GitMergeConflictCore.parse(diskText)
            guard !doc.conflicts.isEmpty else {
                return (true, "No merge conflicts remained in \(target.rel).", [])
            }

            if let rawIdx = invocation.arguments["conflict_index"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawIdx.isEmpty {
                guard let idx = Int(rawIdx), idx >= 0 && idx < doc.conflicts.count else {
                    return (false, "Invalid conflict_index '\(rawIdx)' (file has \(doc.conflicts.count) conflict(s), 0-based).", [])
                }
                doc.conflicts[idx].choice = resolvedChoice
                if resolvedChoice == .custom {
                    doc.conflicts[idx].customResolution = customContent
                }
            } else {
                for i in doc.conflicts.indices {
                    doc.conflicts[i].choice = resolvedChoice
                    if resolvedChoice == .custom {
                        doc.conflicts[i].customResolution = customContent
                    }
                }
            }

            let resolvedOutput = GitMergeConflictCore.applyResolutions(in: doc)
            let change = ProjectFileChange(path: target.rel, before: diskText, after: resolvedOutput)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Resolve Conflict \(target.rel)", workspace: workspace)
                return (true, "Resolved conflict(s) in \(target.rel) using '\(choiceArg)' (remaining unresolved: \(doc.unresolvedCount), checkpoint saved).", [target.rel])
            } catch {
                return (false, "Failed to save resolved conflict: \(error.localizedDescription)", [])
            }

        case .inspectBuildErrors:
            var parts: [String] = []
            if let providerText = Self.latestBuildDiagnosticsProvider?().trimmingCharacters(in: .whitespacesAndNewlines),
               !providerText.isEmpty {
                parts.append("Latest Build Diagnostics:\n\(String(providerText.prefix(2500)))")
            }
            if let theosService {
                let status = theosService.buildStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
                let errLines = theosService.buildLog
                    .components(separatedBy: "\n")
                    .filter { line in
                        let low = line.lowercased()
                        return low.contains(": error:") || low.contains("fatal error:") || low.contains("ld: ") || low.contains("make: ***")
                    }
                if !errLines.isEmpty {
                    parts.append("Theos Build Errors (\(status)):\n" + errLines.prefix(25).joined(separator: "\n"))
                }
            }
            let liveConsole = runner.consoleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let consoleSource = liveConsole.isEmpty ? lastConsoleOutput : liveConsole
            let consoleTrimmed = consoleSource.trimmingCharacters(in: .whitespacesAndNewlines)
            if !consoleTrimmed.isEmpty {
                parts.append("Latest Console Output:\n\(String(consoleTrimmed.suffix(2000)))")
            }
            let diagTrimmed = diagnosticsSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !diagTrimmed.isEmpty {
                parts.append("Workspace Diagnostics:\n\(String(diagTrimmed.prefix(2000)))")
            } else if let intelligence, !intelligence.diagnostics.isEmpty, let tab = workspace.activeTab {
                let rel = workspace.relativePath(for: tab.fileURL)
                let canon = WorkspaceManager.canonicalPath(tab.fileURL)
                if !AgentContextSecretGuard.isSensitivePath(rel)
                    && !AgentContextSecretGuard.isSensitivePath(canon) {
                    let lines = intelligence.diagnostics.prefix(25).map { d in
                        "\(rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)"
                    }
                    parts.append("Active File Diagnostics:\n" + lines.joined(separator: "\n"))
                }
            }
            return (true, parts.isEmpty ? "No build or syntax errors detected." : parts.joined(separator: "\n\n"), [])

        case .runTests, .runProjectTests:
            let explicitPath = (invocation.arguments["path"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let explicitCmd = (invocation.arguments["command"] ?? invocation.rawBody).trimmingCharacters(in: .whitespacesAndNewlines)

            // 1. Offline QuickJS / SQLite test file execution when a local .js/.sql file path is provided
            if !explicitPath.isEmpty {
                guard let target = resolveSafeFile(explicitPath, workspace: workspace),
                      let source = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Could not read local test file: \(explicitPath)", [])
                }
                let ext = target.url.pathExtension.lowercased()
                if ext == "js" || ext == "mjs" || ext == "cjs" {
                    let res = await runner.executeCodeSnapshot(
                        code: source,
                        language: .javascript,
                        fileName: target.rel,
                        stdin: "",
                        sshService: nil,
                        projectRoot: workspace.rootURL,
                        entryPath: target.rel,
                        bypassCache: true
                    )
                    return (!res.failed, "Local QuickJS Test (\(target.rel)) • Exit \(res.failed ? 1 : 0) • \(res.durationMs)ms\n\(String(res.output.suffix(4000)))", [])
                } else if ext == "sql" {
                    let cancelFlag = AgentCancelFlag()
                    let sqlResult = await withTaskCancellationHandler {
                        await Task.detached(priority: .userInitiated) {
                            SQLiteRunnerCore.execute(
                                sql: source,
                                databasePath: ":memory:",
                                timeoutSeconds: 6.0,
                                maxRowsPerQuery: 200,
                                isCancelled: { cancelFlag.isCancelled }
                            )
                        }.value
                    } onCancel: {
                        cancelFlag.cancel()
                    }
                    return (!sqlResult.failed, "Local SQLite Test (\(target.rel)) • Exit \(sqlResult.failed ? 1 : 0) • \(sqlResult.statementsExecuted) stmt(s)\n\(String(sqlResult.output.suffix(4000)))", [])
                }
            }

            if !explicitPath.isEmpty {
                return (false, "Unsupported local test path. Use a standalone JS/SQL test or request the project command separately.", [])
            }
            if !explicitCmd.isEmpty && !sshService.isConnected {
                return (false, "SSH unavailable. The requested command did not run. Do not substitute an unrelated local test.", [])
            }
            // 2. SSH VPS test suite execution (pytest / npm test / swift test / cargo test / go test)
            let detectedCmd: String = {
                if !explicitCmd.isEmpty { return explicitCmd }
                let snapCmd = AgentTestSnapshot.suggestedCommand(root: workspace.rootURL)
                if !snapCmd.isEmpty { return snapCmd }
                return ProjectTestPresets.detect(in: workspace.rootURL).first?.command ?? ""
            }()

            if sshService.isConnected {
                guard !detectedCmd.isEmpty else {
                    return (false, "Could not auto-detect a project test command. Pass 'command' (e.g. 'pytest -q', 'npm test', 'swift test') or a local .js/.sql 'path'.", [])
                }
                if let result = await projectAgent.runTest(command: detectedCmd, workspace: workspace, ssh: sshService) {
                    let statusTag = result.exitCode == 0 ? "PASSED" : "FAILED"
                    return (
                        result.exitCode == 0,
                        "Test Command: \(detectedCmd)\nExit Code: \(result.exitCode) (\(statusTag))\n\n\(String(result.evidence.suffix(4000)))",
                        []
                    )
                }
                return (false, projectAgent.errorMessage ?? "SSH test command failed to execute.", [])
            }

            // 3. Offline fallback: auto-discover a local .js or .sql test file if SSH is disconnected
            let candidateFiles = workspace.flattenFiles(in: workspace.fileTree)
            if let localJSTest = candidateFiles.first(where: { url in
                let name = url.lastPathComponent.lowercased()
                return name == "test.js" || name == "tests.js" || name.hasSuffix(".test.js") || name.hasSuffix(".spec.js")
            }), let safe = resolveSafeFile(workspace.relativePath(for: localJSTest), workspace: workspace),
               let source = readLiveText(url: safe.url, workspace: workspace, maxBytes: 512 * 1024) {
                let res = await runner.executeCodeSnapshot(
                    code: source,
                    language: .javascript,
                    fileName: safe.rel,
                    stdin: "",
                    sshService: nil,
                    projectRoot: workspace.rootURL,
                    entryPath: safe.rel,
                    bypassCache: true
                )
                return (!res.failed, "Offline QuickJS Test (\(safe.rel)) • Exit \(res.failed ? 1 : 0) • \(res.durationMs)ms\n\(String(res.output.suffix(4000)))", [])
            }

            let hintCmd = detectedCmd.isEmpty ? "project tests" : "'\(detectedCmd)'"
            return (false, "No SSH VPS connected to run \(hintCmd), and no offline .js/.sql test file found. Connect an SSH VPS or pass a local .js/.sql 'path'.", [])

        case .updateAgentTodo:
            let rawTodos = invocation.arguments["todos"] ?? invocation.arguments["items"] ?? invocation.rawBody
            let parsed = AgentToolkitV3Core.parseTodoItems(from: rawTodos)
            liveTodoItems = parsed
            let doneCount = parsed.filter { $0.status == .done }.count
            if let active = parsed.first(where: { $0.status == .inProgress }) {
                liveActivityLabel = active.title
            }
            let lines = parsed.map { item -> String in
                let box: String
                switch item.status {
                case .done: box = "[x]"
                case .inProgress: box = "[~]"
                case .pending: box = "[ ]"
                }
                return "\(box) \(item.title)"
            }
            return (true, "Updated checklist (\(doneCount)/\(parsed.count) done):\n" + (lines.isEmpty ? "(empty)" : lines.joined(separator: "\n")), [])

        case .delegateExplore:
            let question = (invocation.arguments["question"] ?? invocation.arguments["query"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else {
                return (false, "Missing 'question' argument for delegate_explore.", [])
            }
            let focusDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            let focusFiles = OnDeviceAgentPolicyEvaluator.parsePathList(from: invocation.arguments["focus_files"] ?? "")
            return await runReadOnlyExploreSubAgent(
                question: question,
                directory: focusDir,
                focusFiles: focusFiles,
                runID: runID,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: lastConsoleOutput,
                diagnosticsSummary: diagnosticsSummary,
                aiService: aiService
            )

        case .saveProjectMemory:
            let rawNote = (invocation.arguments["note"] ?? invocation.arguments["content"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawNote.isEmpty else {
                return (false, "Missing 'note' argument for save_project_memory.", [])
            }
            let category = (invocation.arguments["category"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let formattedNote = category.isEmpty ? rawNote : "[\(category)] \(rawNote)"
            if let err = AIMemoryService.shared.addMemory(
                content: formattedNote,
                scope: .project,
                workspaceRoot: workspace.rootURL
            ) {
                return (false, "Could not save project memory: \(err)", [])
            }
            await projectAgent.record("Project Memory", String(formattedNote.prefix(120)), project: workspace.rootURL)
            return (true, "Saved project memory: \(String(formattedNote.prefix(240)))", [])

        case .mcpTool:
            let qName = (invocation.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !qName.isEmpty else {
                return (false, "Missing qualified MCP tool name.", [])
            }
            let rawArgsJSON = (invocation.arguments["arguments_json"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var argsDict: [String: Any] = [:]
            if !rawArgsJSON.isEmpty,
               let data = rawArgsJSON.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                argsDict = parsed
            }
            do {
                let mcpResult = try await MCPClientService.shared.callTool(qualifiedName: qName, arguments: argsDict)
                let auditStatus = mcpResult.isError ? "error" : "ok"
                await projectAgent.record("MCP Tool", "\(qName) (\(auditStatus))", project: workspace.rootURL)
                let text = mcpResult.contentText.isEmpty ? "(MCP tool returned empty output)" : mcpResult.contentText
                return (!mcpResult.isError, text, [])
            } catch {
                await projectAgent.record("MCP Tool", "\(qName) (failed: \(error.localizedDescription))", project: workspace.rootURL)
                return (false, "MCP tool '\(qName)' failed: \(error.localizedDescription)", [])
            }
        }
    }

    private func searchInBatches(
        workspace: WorkspaceManager, runID: UUID, query: String, subDir: String,
        useRegex: Bool, glob: String?, caseSensitive: Bool, contextLines: Int, maxMatches: Int
    ) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
        let root = workspace.rootURL
        let files = workspace.flattenFiles(in: workspace.fileTree)
        let advanced = useRegex || glob != nil || contextLines > 0
        let pattern = useRegex ? query : NSRegularExpression.escapedPattern(for: query)
        let needle = caseSensitive ? query : query.lowercased()
        let cancelled = (false, "Search cancelled.", [String]())
        var index = 0
        var scanned = 0
        var hits: [String] = []
        let limit = advanced ? 250 : files.count
        repeat {
            guard !Task.isCancelled, activeRunID == runID, workspace.rootURL == root else { return cancelled }
            var candidates: [(path: String, url: URL, live: String?)] = []
            let stop = min(files.count, index + 4)
            while index < stop, scanned < limit {
                let url = files[index]
                index += 1
                let rel = workspace.relativePath(for: url)
                if !subDir.isEmpty && subDir != "." && !rel.hasPrefix(subDir + "/") && rel != subDir { continue }
                if let glob, !AgentToolkitV3Core.matchGlob(rel, pattern: glob) { continue }
                guard let safe = resolveSafeFile(rel, workspace: workspace) else { continue }
                let tab = workspace.openTabs.first { $0.fileURL.standardizedFileURL == safe.url.standardizedFileURL }
                candidates.append((safe.rel, safe.url, tab?.isReadOnlyLargeFile == true ? nil : tab?.content))
                scanned += 1
            }
            let remaining = maxMatches - hits.count
            let worker = Task.detached(priority: .userInitiated) { [candidates] () throws -> [String] in
                var batch: [(path: String, content: String)] = []
                var streamed = [String]()
                for candidate in candidates {
                    try Task.checkCancellation()
                    guard let text = candidate.live ?? TextFileTransaction.readSnapshot(at: candidate.url, maxBytes: 2 * 1024 * 1024),
                          text.utf8.count <= 2 * 1024 * 1024 else {
                        let extra = try LargeSourceIndex.search(candidate.url, live: candidate.live, path: candidate.path,
                                                               pattern: useRegex ? pattern : query, regex: useRegex,
                                                               sensitive: caseSensitive, limit: remaining - streamed.count)
                        streamed += extra
                        if streamed.count >= remaining { return streamed }
                        continue
                    }
                    batch.append((candidate.path, text))
                }
                if advanced {
                    let matches = try AgentToolkitV3Core.grepRegex(
                        files: batch, pattern: pattern, glob: glob, caseSensitive: caseSensitive,
                        contextLines: contextLines, maxMatches: remaining - streamed.count)
                    return streamed + matches.map { hit -> String in
                        if contextLines > 0 && !hit.contextLines.isEmpty {
                            let ctx = hit.contextLines.map { "  \(String($0.prefix(160)))" }.joined(separator: "\n")
                            return "• \(hit.path):\(hit.line)\n\(ctx)"
                        }
                        return "\(hit.path):\(hit.line): \(String(hit.matchedLine.trimmingCharacters(in: .whitespaces).prefix(160)))"
                    }
                }
                var lines = streamed
                for file in batch {
                    try Task.checkCancellation()
                    for (idx, line) in file.content.components(separatedBy: "\n").enumerated() {
                        if (caseSensitive ? line : line.lowercased()).contains(needle) {
                            lines.append("\(file.path):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(140))")
                            if lines.count == remaining { return lines }
                        }
                    }
                }
                return lines
            }
            do {
                let result = try await withTaskCancellationHandler(operation: {
                    try await worker.value
                }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, activeRunID == runID, workspace.rootURL == root else { return cancelled }
                hits.append(contentsOf: result)
            } catch is CancellationError { return cancelled }
            catch { return (false, "Invalid regex pattern '\(query)': \(error.localizedDescription)", []) }
        } while index < files.count && scanned < limit && hits.count < maxMatches
        if !advanced { return (true, hits.isEmpty ? "No matches for '\(query)'." : hits.joined(separator: "\n"), []) }
        guard !hits.isEmpty else { return (true, "No matches for '\(query)' across \(scanned) file(s).", []) }
        return (true, "Matched \(hits.count) hit(s) for '\(query)':\n\(hits.joined(separator: "\n"))", [])
    }
}


extension OnDeviceAgentService {
    private func readAgentWindow(_ target: (rel: String, url: URL), _ workspace: WorkspaceManager,
                                 _ first: Int, _ last: Int?, _ count: Int, lookup: String? = nil) async -> (Bool, String) {
        let root = workspace.rootURL
        let tab = workspace.openTabs.first { WorkspaceManager.canonicalPath($0.fileURL) == WorkspaceManager.canonicalPath(target.url) }
        let readOnly = tab?.isReadOnlyLargeFile == true
        let buffer = readOnly ? nil : tab?.content
        let job = Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            do {
                let body = try AgentLineWindow.readTool(target.url, buffer, first, last, count, lookup: lookup)
                return (true, AgentLineWindow.fileResult(path: target.rel, body: body, readOnly: readOnly))
            } catch {
                return (false, "\(target.rel): \(error.localizedDescription)")
            }
        }
        let result = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
        guard !Task.isCancelled, workspace.rootURL == root else { return (false, "Workspace changed or cancelled.") }
        return result
    }
}
