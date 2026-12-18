import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    // MARK: - Bounded Read-Only Explore Sub-Agent (`delegate_explore`)

    func runReadOnlyExploreSubAgent(
        question: String,
        directory: String,
        focusFiles: [String],
        runID: UUID,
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
        guard let subProfile = aiService.resolvedProfileForIntent(.fastLookupOrCompact) ?? aiService.activeProfile else {
            return (false, "No AI provider configured for delegate_explore.", [])
        }
        guard subProfile.format != .codexAccount else {
            return (false, "delegate_explore is unavailable for Codex SSH bridge profiles.", [])
        }
        let credsRes = await aiService.resolveOutboundCredentials(for: subProfile.id)
        guard case .success(let creds) = credsRes else {
            if case .failure(let err) = credsRes {
                return (false, "delegate_explore credentials failed: \(err.localizedDescription)", [])
            }
            return (false, "delegate_explore credentials unavailable.", [])
        }

        let readOnlyTools: [AgentToolKind] = [
            .listFiles, .readFile, .readMultipleFiles, .searchCode,
            .semanticSearch, .findSymbol, .getFileOutline,
            .gitStatus, .gitDiff, .gitLog
        ]
        let readOnlySet = Set(readOnlyTools)
        let readOnlyNames = readOnlyTools.map(\.rawValue)

        var subSystem = """
        You are a fast, read-only codebase exploration sub-agent inside 3012 IDE.
        Investigate the user's question using ONLY the provided read-only tools, cite exact relative file paths and line numbers, and return a concise answer (under 1,800 characters).
        Never invent file contents or line numbers. When ready, respond directly without tool calls.
        """
        if !directory.isEmpty && directory != "." {
            subSystem += "\nPrioritize subdirectory: `\(directory)`."
        }

        var initialUserParts: [String] = ["Question: \(question)"]
        if !focusFiles.isEmpty {
            initialUserParts.append("Focus files to inspect first: \(focusFiles.prefix(5).joined(separator: ", "))")
        }
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == WorkspaceManager.canonicalPath(workspace.rootURL) {
            let map = cached.index.generateRepoMap(maxChars: 1600, focusPaths: Set(focusFiles))
            if !map.isEmpty {
                initialUserParts.append("Repo Map:\n\(map)")
            }
        }

        var subTurns: [AIChatTurn] = [
            AIChatTurn(role: .user, text: initialUserParts.joined(separator: "\n\n"))
        ]
        var finalSummary = ""
        let maxSubTurns = 4

        for _ in 1...maxSubTurns {
            if Task.isCancelled || self.activeRunID != runID {
                return (false, "Cancelled", [])
            }
            let stream = AIProviderClient.streamAgentEvents(
                profile: creds.profile,
                apiKey: creds.apiKey,
                systemPrompt: subSystem,
                history: subTurns,
                tools: readOnlyTools,
                mcpTools: [],
                extraHeaders: creds.extraHeaders,
                reasoningEffort: .fast
            )
            var turnText = ""
            var nativeCalls: [AgentNativeToolCall] = []
            do {
                for try await chunk in stream {
                    if Task.isCancelled || self.activeRunID != runID {
                        return (false, "Cancelled", [])
                    }
                    switch chunk {
                    case .text(let s): turnText += s
                    case .toolCall(let tc): nativeCalls.append(tc)
                    case .thinking, .reasoningSignature, .usage: break
                    }
                }
            } catch {
                if !finalSummary.isEmpty {
                    break
                }
                return (false, "delegate_explore stream failed: \(error.localizedDescription)", [])
            }

            let xmlParsed = OnDeviceAgentToolParser.extract(from: turnText)
            let cleaned = xmlParsed.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                finalSummary = cleaned
            }

            if nativeCalls.isEmpty && xmlParsed.invocations.isEmpty {
                let answer = finalSummary.isEmpty ? "(No findings returned)" : String(finalSummary.prefix(2000))
                return (true, "[Explore Sub-Agent • \(creds.model)]\n\(answer)", [])
            }

            let hasNative = !nativeCalls.isEmpty
            subTurns.append(AIChatTurn(
                role: .assistant,
                text: turnText,
                toolCalls: hasNative ? nativeCalls : []
            ))

            var nativeResults: [AgentToolResultPayload] = []
            var xmlBlocks: [String] = []
            var executedInSubTurn = 0

            for tc in nativeCalls {
                if executedInSubTurn >= 4 {
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: tc.name,
                        output: "Deferred: explore sub-agent max 4 tool calls per turn.",
                        isError: true
                    ))
                    continue
                }
                switch tc.toParsedInvocation(allowedToolNames: readOnlyNames) {
                case .valid(let inv):
                    guard readOnlySet.contains(inv.tool),
                          OnDeviceAgentPolicyEvaluator.evaluate(invocation: inv, level: .readOnly) == .allow else {
                        nativeResults.append(AgentToolResultPayload(
                            callID: tc.id,
                            toolName: inv.tool.rawValue,
                            output: "Denied: explore sub-agent is strictly read-only.",
                            isError: true
                        ))
                        continue
                    }
                    executedInSubTurn += 1
                    let res = await runTool(
                        inv,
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
                    let clipped = AgentToolOutputClipper.clip(res.output, tool: inv.tool, maxChars: 3500)
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: inv.tool.rawValue,
                        output: clipped,
                        isError: !res.ok
                    ))
                case .unknownTool(let rawName, let suggestions):
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: rawName,
                        output: "Unknown read-only tool '\(rawName)'. Available: \(suggestions.joined(separator: ", ")).",
                        isError: true
                    ))
                case .invalidJSON(let name, let detail):
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: name,
                        output: "Invalid JSON for '\(name)': \(detail)",
                        isError: true
                    ))
                }
            }

            if !hasNative {
                for inv in xmlParsed.invocations.prefix(4) {
                    guard readOnlySet.contains(inv.tool),
                          OnDeviceAgentPolicyEvaluator.evaluate(invocation: inv, level: .readOnly) == .allow else {
                        xmlBlocks.append("<tool_result tool=\"\(inv.tool.rawValue)\" status=\"denied\">Read-only sub-agent.</tool_result>")
                        continue
                    }
                    let res = await runTool(
                        inv,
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
                    let clipped = AgentToolOutputClipper.clip(res.output, tool: inv.tool, maxChars: 3500)
                    xmlBlocks.append("<tool_result tool=\"\(inv.tool.rawValue)\" status=\"\(res.ok ? "ok" : "error")\">\n\(clipped)\n</tool_result>")
                }
            }

            if hasNative {
                subTurns.append(AIChatTurn(role: .user, text: "", toolResults: nativeResults))
            } else {
                subTurns.append(AIChatTurn(
                    role: .user,
                    text: xmlBlocks.joined(separator: "\n\n") + "\n\nProvide a concise cited answer when ready."
                ))
            }
        }

        let fallbackOut = finalSummary.isEmpty
            ? "Explore sub-agent reached its 4-turn limit without a final summary. Inspect key files directly."
            : String(finalSummary.prefix(2000))
        return (true, "[Explore Sub-Agent • \(creds.model)]\n\(fallbackOut)", [])
    }

    static func inspectExistingTextSnapshotForCheckpoint(
        at url: URL,
        rel: String,
        mustExist: Bool
    ) -> (ok: Bool, snapshot: String?, error: String?) {
        var st = Darwin.stat()
        let existsOnDisk = Darwin.lstat(url.path, &st) == 0
        if !existsOnDisk {
            if mustExist {
                return (false, nil, "File does not exist: \(rel)")
            }
            return (true, nil, nil)
        }
        let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
        if fileType == UInt32(S_IFDIR) {
            return (false, nil, "Target path is a directory, not a regular file: \(rel)")
        }
        guard fileType == UInt32(S_IFREG) else {
            return (false, nil, "Target path is not a regular file (symlinks/special files are not allowed): \(rel)")
        }
        guard let snapshot = TextFileTransaction.readSnapshot(at: url, maxBytes: 2 * 1024 * 1024) else {
            return (false, nil, "Existing file '\(rel)' could not be snapshotted (must be UTF-8 text <= 2 MiB without NUL bytes) for safe checkpoint rollback.")
        }
        return (true, snapshot, nil)
    }

    nonisolated static func canonicalIPAddressString(_ rawAddress: String) -> String? {
        var cleaned = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        if let pct = cleaned.firstIndex(of: "%") {
            cleaned = String(cleaned[..<pct])
        }
        guard !cleaned.isEmpty else { return nil }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &addr4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return nil
            }
            return String(cString: buffer)
        }

        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return nil
            }
            return String(cString: buffer).lowercased()
        }

        return nil
    }

    nonisolated static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        guard let canonical = canonicalIPAddressString(rawAddress) else { return false }
        if canonical.contains(":") {
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(canonical)]/")
        }
        return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(canonical)/")
    }

    nonisolated static func resolveAndValidatePublicHost(_ host: String) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, "443", &hints, &resultPtr)
        guard status == 0, let first = resultPtr else { return false }
        defer { Darwin.freeaddrinfo(first) }

        var resolvedCount = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { return false }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                var addr = sin.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(ip)/") else {
                    return false
                }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                var addr = sin6.sin6_addr
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(ip)]/") else {
                    return false
                }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }
}
