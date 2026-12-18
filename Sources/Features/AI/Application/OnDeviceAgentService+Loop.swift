import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    // MARK: - Unified Streaming Multi-Turn Agent Loop

    func executeUnifiedLoop(
        runID: UUID,
        initialProfile: AIProviderProfile,
        assistantMessageID: UUID,
        userPrompt: String,
        mode: AgentChatMode,
        attachedImages: [AIAttachmentImage],
        boundRoot: URL,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService?,
        theosService: TheosBuildService?,
        lastConsoleOutput: String,
        diagnosticsSummary: String,
        forceAutonomousFixLoop: Bool = false,
        overrideMaxTurns: Int? = nil
    ) async {
        defer {
            if self.activeRunID == runID && self.activeAssistantMessageID == assistantMessageID {
                self.finalizeActiveStreamingMessage(interrupted: Task.isCancelled)
            }
        }

        let boundRootCanon = WorkspaceManager.canonicalPath(boundRoot)
        let workspaceChangedNotice = L10n.tr(
            "Dự án đã đổi — đã dừng Agent để bảo vệ dữ liệu.",
            "Workspace changed — Agent stopped safely."
        )
        await projectAgent.activate(boundRoot)
        guard self.activeRunID == runID, !Task.isCancelled else { return }
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
            abortForWorkspaceSwitch(
                assistantMessageID: assistantMessageID,
                in: aiService,
                visibleNarrative: "",
                notice: workspaceChangedNotice
            )
            return
        }

        let rawWorkspaceRuleDocs = WorkspaceRulesLoader.load(from: boundRoot, maxTotalChars: 4000)

        // Zero-stall semantic retrieval & Repo Map: use warm in-memory index (<2ms) if ready; otherwise prewarm in background without blocking Turn 1!
        let activeFileRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let safeActiveFileContent: String? = {
            guard let tab = workspace.activeTab,
                  !tab.isReadOnlyLargeFile,
                  let rel = activeFileRel,
                  !AgentContextSecretGuard.isSensitivePath(rel),
                  !Self.hasSymlinkInRelativeChain(rel, under: boundRoot) else {
                return nil
            }
            return tab.content
        }()
        let semanticContextBlock: String
        let repoMapBlock: String
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == boundRootCanon {
            semanticContextBlock = Self.formatSemanticHits(cached.index.query(userPrompt, topK: 4), maxTotalChars: 5000)
            let focusSet: Set<String> = activeFileRel.map { [$0] } ?? []
            repoMapBlock = cached.index.generateRepoMap(maxChars: 3200, focusPaths: focusSet)
            let currentTreeCount = workspace.flattenFiles(in: workspace.fileTree).count
            let currentKey = computeSemanticIndexCacheKey(workspace: workspace, fileTreeCount: currentTreeCount, maxFiles: 400)
            if cached.key != currentKey {
                prewarmSemanticIndex(workspace: workspace)
            }
        } else {
            semanticContextBlock = ""
            repoMapBlock = ""
            prewarmSemanticIndex(workspace: workspace)
        }
        guard self.activeRunID == runID, !Task.isCancelled else { return }

        let resolvedSkillsBlock = aiService.resolveActiveSkills(in: userPrompt)
        let resolvedMentionsBlock = aiService.resolveMentionedFiles(
            in: userPrompt,
            activeFilePath: activeFileRel
        ) { rel in
            guard let target = self.resolveSafeFile(rel, workspace: workspace) else { return nil }
            return self.readLiveText(url: target.url, workspace: workspace, maxBytes: 256 * 1024)
        }

        let effectivePermission: AgentPermissionLevel = (mode == .agent) ? permissionLevel : .readOnly
        let isTheosProject = theosService?.isTheosWorkspace(boundRoot) ?? false
        let hasSQLFiles = workspaceHasSQLFiles(workspace)
        let liveTelemetry = Self.livePreviewTelemetryProvider?()
        let livePreviewRunning = liveTelemetry?.isRunning ?? false
        let hasMergeConflicts = workspaceHasOpenMergeConflicts(workspace)

        // Dynamic context-aware & schema-deduplicated tool selection (~1,500 tokens saved per turn).
        let builtInTools: [AgentToolKind] = AgentToolKind.allCases.filter { $0 != .mcpTool }
        let selectedToolNames = Set(AgentToolkitV3Core.selectDynamicToolNames(
            modeRaw: mode.rawValue,
            allToolNames: builtInTools.map(\.rawValue),
            sshConnected: sshService.isConnected,
            isTheosProject: isTheosProject,
            hasSQLFiles: hasSQLFiles,
            liveServerRunning: livePreviewRunning,
            hasMergeConflicts: hasMergeConflicts,
            compactDeduplicated: true
        ))
        let enabledTools: [AgentToolKind] = builtInTools.filter { selectedToolNames.contains($0.rawValue) }
        let enabledMCPTools: [MCPToolDescriptor] = (effectivePermission == .readOnly || mode == .ask)
            ? []
            : MCPClientService.shared.allEnabledTools

        let isAutonomousFixLoopActive = (mode == .agent) && (autonomousFixLoopEnabled || forceAutonomousFixLoop)
        let effectiveAutoVerify = autoVerifyAfterEdit || isAutonomousFixLoopActive
        let savedUserMemoryBlock = AIMemoryService.shared.memoryPromptContext(workspaceRoot: boundRoot)
        let filteredRuleDocs: [WorkspaceRuleDocument] = savedUserMemoryBlock.isEmpty ? rawWorkspaceRuleDocs : rawWorkspaceRuleDocs.compactMap { doc in
            let stripped = AIMemoryCore.stripManagedRulesBlock(doc.content)
            return stripped.isEmpty ? nil : WorkspaceRuleDocument(fileName: doc.fileName, content: stripped)
        }
        let workspaceRulesBlock = WorkspaceRulesLoader.mergedPromptBlock(from: filteredRuleDocs)

        // Keep `systemPrompt` 100% static across turns so Anthropic 3-breakpoint & OpenAI/Gemini prefix caches hit!
        let systemPrompt = buildUnifiedSystemPrompt(
            mode: mode,
            workspaceTree: workspace.workspaceSummaryTree(),
            activeFile: nil,
            permissionLevel: effectivePermission,
            sshConnected: sshService.isConnected,
            theosAvailable: isTheosProject,
            enabledTools: enabledTools,
            memoryContext: projectAgent.memory.context(maxCharacters: 3000),
            savedMemoryContext: savedUserMemoryBlock,
            workspaceRulesBlock: workspaceRulesBlock,
            customUserInstructions: aiService.customUserInstructions,
            semanticContextBlock: "",
            diagnosticsSummary: "",
            lastConsoleOutput: "",
            mcpTools: enabledMCPTools,
            autonomousFixLoopActive: isAutonomousFixLoopActive
        )

        let dynamicContextEnvelope = AgentPromptPartitioner.buildDynamicContextEnvelope(
            activeFilePath: activeFileRel,
            activeFileContent: safeActiveFileContent,
            resolvedSkills: resolvedSkillsBlock,
            resolvedMentions: resolvedMentionsBlock,
            repoMap: repoMapBlock,
            semanticHits: semanticContextBlock,
            diagnostics: diagnosticsSummary,
            consoleOutput: lastConsoleOutput
        )

        // Auto-compact long multi-turn threads before building history
        if aiService.currentContextUsage(systemPromptChars: systemPrompt.count).shouldAutoCompact {
            _ = aiService.compactActiveConversation(keepRecent: 6)
        }

        var turns = aiService.conversationHistoryTurns(maxTurns: 14)
        if turns.isEmpty {
            turns = [AIChatTurn(role: .user, text: userPrompt, attachments: attachedImages)]
        }
        if !dynamicContextEnvelope.isEmpty,
           let lastUserIdx = turns.lastIndex(where: { $0.role == .user }) {
            let lastUser = turns[lastUserIdx]
            turns[lastUserIdx] = AIChatTurn(
                role: .user,
                text: dynamicContextEnvelope + "\n\n" + lastUser.text,
                attachments: lastUser.attachments,
                toolCalls: lastUser.toolCalls,
                toolResults: lastUser.toolResults,
                reasoningBlocks: lastUser.reasoningBlocks
            )
        }

        let reasoningEffort = aiService.reasoningEffort
        let resolvedContextWindow = aiService.resolvedContextWindow(for: initialProfile)
        let allowedBuiltInToolNameList = enabledTools.map(\.rawValue)

        let effectiveMaxTurns: Int
        if let overrideMaxTurns, overrideMaxTurns >= 2 {
            effectiveMaxTurns = min(32, overrideMaxTurns)
        } else {
            switch mode {
            case .ask: effectiveMaxTurns = min(4, maxSteps)
            case .plan: effectiveMaxTurns = min(6, maxSteps)
            case .agent: effectiveMaxTurns = isAutonomousFixLoopActive ? max(maxSteps, 16) : maxSteps
            }
        }

        var executedTools = 0
        var shouldStopLoop = false
        var fullVisibleNarrative = ""
        var fullThinkingNarrative = ""
        var totalThinkingSec: Double = 0
        var editedPathsThisRun: Set<String> = []
        var selfHealCycles = 0
        var lastCheckpointID: UUID? = nil
        var lastResolvedTurnMetadata: (modelLabel: String, providerLabel: String, providerBrandID: String?)? = nil
        var doomDetector = AgentDoomLoopDetector()
        var fileVersionTracker = AgentFileVersionTracker()
        if let rel = activeFileRel, let body = safeActiveFileContent {
            fileVersionTracker.recordRead(path: rel, content: body)
        }

        func convertTurnsForGovernor(_ chatTurns: [AIChatTurn]) -> [AgentStructuredProtocolTurn] {
            chatTurns.map { t in
                AgentStructuredProtocolTurn(
                    role: t.role.rawValue,
                    text: t.text,
                    images: [],
                    toolCalls: t.toolCalls,
                    toolResults: t.toolResults,
                    reasoningBlocks: t.reasoningBlocks
                )
            }
        }

        func applyGovernorOptimization(forceCompact: Bool) -> Bool {
            let proto = convertTurnsForGovernor(turns)
            let opt = AgentLoopContextGovernor.evaluateAndOptimize(
                systemPrompt: systemPrompt,
                turns: proto,
                modelID: initialProfile.resolvedModelID,
                explicitWindowTokens: resolvedContextWindow,
                forceCompact: forceCompact
            )
            guard opt.didPruneToolOutputs || opt.didCompactHistory else { return false }
            // Preserve user image attachments on the final user turn when rebuilding
            let tailAttachments: [AIAttachmentImage] = turns.last(where: { $0.role == .user && !$0.attachments.isEmpty })?.attachments ?? []
            var rebuilt: [AIChatTurn] = opt.turns.map { pt in
                AIChatTurn(
                    role: pt.role == "assistant" ? .assistant : .user,
                    text: pt.text,
                    attachments: [],
                    toolCalls: pt.toolCalls,
                    toolResults: pt.toolResults,
                    reasoningBlocks: pt.reasoningBlocks
                )
            }
            if !tailAttachments.isEmpty,
               let lastPlainUser = rebuilt.lastIndex(where: { $0.role == .user && $0.toolResults.isEmpty }) {
                let target = rebuilt[lastPlainUser]
                rebuilt[lastPlainUser] = AIChatTurn(
                    role: .user,
                    text: target.text,
                    attachments: tailAttachments,
                    toolCalls: target.toolCalls,
                    toolResults: target.toolResults,
                    reasoningBlocks: target.reasoningBlocks
                )
            }
            turns = rebuilt
            return true
        }

        func syncApprovedPlanProgress(mutatedPaths: [String], markAllDone: Bool = false) {
            guard var plan = activePlan, plan.isApproved, !plan.steps.isEmpty else { return }
            var changed = false
            if markAllDone {
                for idx in plan.steps.indices where plan.steps[idx].status != .done {
                    plan.steps[idx].status = .done
                    changed = true
                }
            } else {
                if !mutatedPaths.isEmpty {
                    for idx in plan.steps.indices where plan.steps[idx].status != .done {
                        let haystack = (plan.steps[idx].title + " " + plan.steps[idx].detail).lowercased()
                        let hit = mutatedPaths.contains { rel in
                            let base = (rel as NSString).lastPathComponent.lowercased()
                            return haystack.contains(rel.lowercased()) || (!base.isEmpty && haystack.contains(base))
                        }
                        if hit {
                            plan.steps[idx].status = .done
                            changed = true
                        }
                    }
                }
                if !plan.steps.contains(where: { $0.status == .inProgress }),
                   let nextPending = plan.steps.firstIndex(where: { $0.status == .pending }) {
                    plan.steps[nextPending].status = .inProgress
                    changed = true
                }
            }
            guard changed else { return }
            activePlan = plan
            if let planMsgID = aiService.messages.last(where: { $0.executionPlan?.id == plan.id })?.id {
                aiService.mutateMessage(planMsgID) { $0.executionPlan = plan }
            }
        }

        if mode == .agent, activePlan?.isApproved == true {
            syncApprovedPlanProgress(mutatedPaths: [], markAllDone: false)
        }

        for turn in 1...effectiveMaxTurns {
            if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                abortForWorkspaceSwitch(
                    assistantMessageID: assistantMessageID,
                    in: aiService,
                    visibleNarrative: fullVisibleNarrative,
                    notice: workspaceChangedNotice
                )
                return
            }

            // Mid-loop context budget governor (65% tool-result pruning / 85% safe paired compaction)
            if turn > 1 {
                _ = applyGovernorOptimization(forceCompact: false)
            }

            currentTurn = turn
            currentToolSummary = ""
            let turnLabel = L10n.tr("Lượt \(turn)/\(effectiveMaxTurns): Đang suy luận…", "Turn \(turn)/\(effectiveMaxTurns): Reasoning…")
            statusBanner = turnLabel
            liveActivityLabel = L10n.tr("Đang suy luận…", "Reasoning…")
            aiService.streamState.setStatus(L10n.tr("Đang suy luận…", "Reasoning…"))

            var streamOutcome = await streamSingleTurnWithFallback(
                runID: runID,
                primaryProfileID: initialProfile.id,
                systemPrompt: systemPrompt,
                history: turns,
                tools: enabledTools,
                mcpTools: enabledMCPTools,
                reasoningEffort: reasoningEffort,
                aiService: aiService,
                assistantMessageID: assistantMessageID,
                priorNarrative: fullVisibleNarrative,
                priorThinking: fullThinkingNarrative
            )

            // Automatic 1x recovery on HTTP 400/413/422 context-length overflow via forced mid-loop compaction
            if case .failure(let firstFail) = streamOutcome,
               !firstFail.isCancelled,
               AgentRetryPolicy.isContextLengthError(
                   statusCode: firstFail.primaryError.statusCode,
                   errorMessage: firstFail.primaryError.localizedDescription
               ),
               applyGovernorOptimization(forceCompact: true) {
                let compactMsg = L10n.tr("Ngữ cảnh đầy — đang nén tự động và thử lại…", "Context limit hit — auto-compacting and retrying…")
                statusBanner = compactMsg
                liveActivityLabel = compactMsg
                aiService.streamState.setStatus(compactMsg)
                streamOutcome = await streamSingleTurnWithFallback(
                    runID: runID,
                    primaryProfileID: initialProfile.id,
                    systemPrompt: systemPrompt,
                    history: turns,
                    tools: enabledTools,
                    mcpTools: enabledMCPTools,
                    reasoningEffort: reasoningEffort,
                    aiService: aiService,
                    assistantMessageID: assistantMessageID,
                    priorNarrative: fullVisibleNarrative,
                    priorThinking: fullThinkingNarrative
                )
            }

            guard self.activeRunID == runID else { return }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                abortForWorkspaceSwitch(
                    assistantMessageID: assistantMessageID,
                    in: aiService,
                    visibleNarrative: fullVisibleNarrative,
                    notice: workspaceChangedNotice
                )
                return
            }
            if Task.isCancelled {
                commitStoppedMessage(
                    assistantMessageID: assistantMessageID,
                    in: aiService,
                    visibleNarrative: fullVisibleNarrative,
                    thinkingNarrative: fullThinkingNarrative,
                    thinkingDurationSec: totalThinkingSec,
                    resolvedMetadata: lastResolvedTurnMetadata
                )
                return
            }

            switch streamOutcome {
            case .failure(let failure):
                if failure.isCancelled {
                    commitStoppedMessage(
                        assistantMessageID: assistantMessageID,
                        in: aiService,
                        visibleNarrative: fullVisibleNarrative,
                        thinkingNarrative: fullThinkingNarrative,
                        thinkingDurationSec: totalThinkingSec,
                        resolvedMetadata: lastResolvedTurnMetadata
                    )
                    return
                }
                let errText = failure.displayError.localizedDescription
                let primaryErrText = failure.primaryError.localizedDescription
                let statusHint = (failure.primaryError.statusCode == 429) ? " (HTTP 429 rate limit)" : ""
                statusBanner = errText
                if fullVisibleNarrative.isEmpty {
                    fullVisibleNarrative = errText
                } else {
                    fullVisibleNarrative += "\n\n**Error:** \(errText)"
                }
                assistantNarrative = fullVisibleNarrative
                let currentCitations = turnWebCitations
                aiService.mutateMessage(assistantMessageID) {
                    $0.text = fullVisibleNarrative
                    $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                    $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                    if !currentCitations.isEmpty { $0.webCitations = currentCitations }
                    $0.isErrorReply = true
                    $0.isStreaming = false
                }
                aiService.evaluateQuotaFallback(
                    errorText: primaryErrText + statusHint,
                    for: initialProfile,
                    excluding: failure.failedBackupIDs
                )
                if aiService.streamState.activeMessageID == assistantMessageID {
                    aiService.streamState.finish()
                }
                aiService.bumpStreamRevision()
                return

            case .success(let turnOutput):
                lastUsedModelLabel = "\(turnOutput.displayProviderLabel) • \(turnOutput.modelLabel)"
                lastResolvedTurnMetadata = (
                    modelLabel: turnOutput.modelLabel,
                    providerLabel: turnOutput.displayProviderLabel,
                    providerBrandID: turnOutput.providerBrandID
                )
                if !turnOutput.thinkingText.isEmpty {
                    if !fullThinkingNarrative.isEmpty { fullThinkingNarrative += "\n\n" }
                    fullThinkingNarrative += turnOutput.thinkingText
                    totalThinkingSec += turnOutput.thinkingDurationSec
                }

                // Record telemetry via AIAgentService and ensure MultiAgentOrchestratorService is synced
                let promptCharsText = systemPrompt + "\n" + turns.map(\.text).joined(separator: "\n")
                aiService.recordTokenTelemetry(
                    projectPath: boundRoot.path,
                    providerName: turnOutput.profileName,
                    modelID: turnOutput.modelLabel,
                    promptText: promptCharsText,
                    outputText: turnOutput.text.isEmpty ? turnOutput.thinkingText : turnOutput.text,
                    exactInputTokens: turnOutput.inputTokens,
                    exactOutputTokens: turnOutput.outputTokens,
                    profileID: turnOutput.profileID
                )
                MultiAgentOrchestratorService.shared.reloadUsageFromPersistence()

                // Combine native tool calls (built-in + mcp__*) & XML <agent_tool> fallback invocations cleanly
                let xmlParsed = OnDeviceAgentToolParser.extract(from: turnOutput.text)
                var plannedCalls: [PlannedToolCall] = []
                var parseErrorToolResults: [AgentToolResultPayload] = []
                var seenNativeCallIDs: Set<String> = []
                var seenSemanticKeys: Set<String> = []
                let hasNativeToolCalls = !turnOutput.toolCalls.isEmpty

                func dedupKey(for inv: AgentToolInvocation) -> String {
                    let canonicalArgs = inv.arguments.keys.sorted().map {
                        "\($0)=\(inv.arguments[$0] ?? "")"
                    }.joined(separator: "\u{1F}")
                    return "\(inv.tool.rawValue)\u{1E}\(canonicalArgs)\u{1E}\(inv.rawBody)"
                }

                func makeAuthoritativeMCPCall(callID: String, qualifiedName: String, argumentsJSON: String, isNativeCall: Bool) -> PlannedToolCall {
                    let desc = MCPClientService.shared.descriptor(forQualifiedName: qualifiedName)
                    let resolvedArgs: [String: String] = [
                        "qualified_name": qualifiedName,
                        "arguments_json": argumentsJSON.isEmpty ? "{}" : argumentsJSON,
                        "server_name": desc?.serverName ?? "",
                        "tool_name": desc?.name ?? qualifiedName,
                        "read_only_hint": (desc?.readOnlyHint == true) ? "true" : "false",
                        "destructive_hint": (desc?.destructiveHint ?? true) ? "true" : "false"
                    ]
                    let inv = AgentToolInvocation(tool: .mcpTool, arguments: resolvedArgs, rawBody: argumentsJSON)
                    return PlannedToolCall(callID: callID, invocation: inv, mcpDescriptor: desc, isNativeCall: isNativeCall)
                }

                func appendNativePlannedCall(_ planned: PlannedToolCall) {
                    let semanticKey = dedupKey(for: planned.invocation)
                    let trimmedID = planned.callID.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedID.isEmpty {
                        // Never collapse distinct native tool calls with distinct non-empty callIDs.
                        if seenNativeCallIDs.insert(trimmedID).inserted {
                            seenSemanticKeys.insert(semanticKey)
                            plannedCalls.append(planned)
                        }
                    } else if seenSemanticKeys.insert(semanticKey).inserted {
                        plannedCalls.append(planned)
                    }
                }

                for nativeCall in turnOutput.toolCalls {
                    let trimmedName = nativeCall.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedName.hasPrefix("mcp__") || MCPClientCore.parseQualifiedToolName(trimmedName) != nil {
                        let planned = makeAuthoritativeMCPCall(
                            callID: nativeCall.id,
                            qualifiedName: trimmedName,
                            argumentsJSON: nativeCall.argumentsJSON,
                            isNativeCall: true
                        )
                        appendNativePlannedCall(planned)
                    } else {
                        switch nativeCall.toParsedInvocation(allowedToolNames: allowedBuiltInToolNameList) {
                        case .valid(let inv):
                            if inv.tool == .mcpTool {
                                let rawQualified = (inv.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                let qName = rawQualified.isEmpty
                                    ? (inv.arguments["tool_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                    : rawQualified
                                let rawArgs = inv.arguments["arguments_json"] ?? nativeCall.argumentsJSON
                                let planned = makeAuthoritativeMCPCall(
                                    callID: nativeCall.id,
                                    qualifiedName: qName,
                                    argumentsJSON: rawArgs,
                                    isNativeCall: true
                                )
                                appendNativePlannedCall(planned)
                            } else {
                                appendNativePlannedCall(PlannedToolCall(callID: nativeCall.id, invocation: inv, mcpDescriptor: nil, isNativeCall: true))
                            }
                        case .unknownTool(let rawName, let suggestions):
                            let hint = suggestions.isEmpty
                                ? "Use one of the declared tools."
                                : "Did you mean: \(suggestions.joined(separator: ", "))?"
                            parseErrorToolResults.append(AgentToolResultPayload(
                                callID: nativeCall.id,
                                toolName: rawName.isEmpty ? "unknown" : rawName,
                                output: "Error: Unknown tool '\(rawName)'. \(hint)",
                                isError: true
                            ))
                        case .invalidJSON(let toolName, let detail):
                            parseErrorToolResults.append(AgentToolResultPayload(
                                callID: nativeCall.id,
                                toolName: toolName,
                                output: "Error: Could not parse JSON arguments for '\(toolName)': \(detail). Please re-issue with valid JSON.",
                                isError: true
                            ))
                        }
                    }
                }
                for xmlInv in xmlParsed.invocations {
                    let planned: PlannedToolCall
                    if xmlInv.tool == .mcpTool {
                        let rawQualified = (xmlInv.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let qName = rawQualified.isEmpty
                            ? (xmlInv.arguments["tool_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            : rawQualified
                        let rawArgs = xmlInv.arguments["arguments_json"] ?? xmlInv.rawBody
                        planned = makeAuthoritativeMCPCall(
                            callID: xmlInv.id.uuidString,
                            qualifiedName: qName,
                            argumentsJSON: rawArgs,
                            isNativeCall: false
                        )
                    } else {
                        planned = PlannedToolCall(callID: xmlInv.id.uuidString, invocation: xmlInv, mcpDescriptor: nil, isNativeCall: false)
                    }
                    let key = dedupKey(for: planned.invocation)
                    if seenSemanticKeys.insert(key).inserted {
                        plannedCalls.append(planned)
                    }
                }

                // Extract any <execution_plan> block
                let extractedPlan = (mode == .plan || xmlParsed.cleanedText.contains("<execution_plan"))
                    ? AgentPlanParser.extract(from: xmlParsed.cleanedText)
                    : nil
                let cleanedForDisplay = extractedPlan != nil
                    ? AgentPlanParser.stripPlanTags(from: xmlParsed.cleanedText)
                    : xmlParsed.cleanedText

                if let extractedPlan {
                    activePlan = extractedPlan
                }

                if !cleanedForDisplay.isEmpty {
                    if !fullVisibleNarrative.isEmpty { fullVisibleNarrative += "\n\n" }
                    fullVisibleNarrative += cleanedForDisplay
                    assistantNarrative = fullVisibleNarrative
                }

                // Build structured assistant turn transcript for next model turn (preserves native tool_calls & reasoning signatures!)
                if hasNativeToolCalls {
                    turns.append(AIChatTurn(
                        role: .assistant,
                        text: turnOutput.text,
                        toolCalls: turnOutput.toolCalls,
                        reasoningBlocks: turnOutput.reasoningBlocks
                    ))
                } else {
                    turns.append(AIChatTurn(
                        role: .assistant,
                        text: turnOutput.text,
                        reasoningBlocks: turnOutput.reasoningBlocks
                    ))
                }

                // Update live message state
                let currentTextSnapshot = fullVisibleNarrative
                let currentThinkingSnapshot = fullThinkingNarrative
                let currentDurationSnapshot = totalThinkingSec
                let liveCitationsSnapshot = turnWebCitations
                aiService.mutateMessage(assistantMessageID) {
                    $0.modelLabel = turnOutput.modelLabel
                    $0.providerLabel = turnOutput.displayProviderLabel
                    $0.providerBrandID = turnOutput.providerBrandID
                    $0.text = currentTextSnapshot
                    $0.thinkingText = currentThinkingSnapshot.isEmpty ? nil : currentThinkingSnapshot
                    $0.thinkingDurationSec = currentDurationSnapshot > 0 ? currentDurationSnapshot : nil
                    if !liveCitationsSnapshot.isEmpty { $0.webCitations = liveCitationsSnapshot }
                    if let extractedPlan { $0.executionPlan = extractedPlan }
                    if let lastCheckpointID { $0.recordCheckpoint(lastCheckpointID) }
                }
                aiService.streamState.setBuffered(text: currentTextSnapshot, reasoning: currentThinkingSnapshot)
                aiService.streamState.flushNow()
                aiService.bumpStreamRevision()

                // If the model emitted only invalid/unknown native tool calls, feed structured errors back immediately!
                if plannedCalls.isEmpty && !parseErrorToolResults.isEmpty {
                    turns.append(AIChatTurn(
                        role: .user,
                        text: "Fix the tool name or JSON arguments and retry, or answer directly without tool calls.",
                        toolResults: parseErrorToolResults
                    ))
                    continue
                }

                // If the model emitted no tool calls: run optional autonomous post-edit verification before finishing
                if plannedCalls.isEmpty {
                    let maxSelfHealCycles = isAutonomousFixLoopActive ? max(4, effectiveMaxTurns - 2) : 2
                    if mode == .agent && effectiveAutoVerify && !editedPathsThisRun.isEmpty && selfHealCycles < maxSelfHealCycles && turn < effectiveMaxTurns {
                        let verifyErrors = runPostEditVerification(
                            editedPaths: Array(editedPathsThisRun).sorted(),
                            workspace: workspace,
                            includeRuntimeSignals: isAutonomousFixLoopActive
                        )
                        editedPathsThisRun.removeAll()
                        if !verifyErrors.isEmpty {
                            selfHealCycles += 1
                            let verifyStepID = UUID()
                            let summary = L10n.tr("Tự kiểm tra lỗi (\(verifyErrors.count) lỗi)", "Auto-verify (\(verifyErrors.count) error(s))")
                            let detailText = verifyErrors.joined(separator: "\n")
                            steps.append(OnDeviceAgentStep(
                                id: verifyStepID,
                                stepIndex: steps.count + 1,
                                tool: .getDiagnostics,
                                summary: summary,
                                status: .failed,
                                detail: detailText
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                            turns.append(AIChatTurn(
                                role: .user,
                                text: """
                                <auto_verify_diagnostics cycle="\(selfHealCycles)">
                                Automatic post-edit syntax/lint/runtime verification found error(s) in files you modified:
                                \(detailText)
                                </auto_verify_diagnostics>

                                Please inspect and fix these errors cleanly, then re-verify.
                                """
                            ))
                            continue
                        }
                    }

                    if mode == .agent && activePlan?.isApproved == true {
                        syncApprovedPlanProgress(mutatedPaths: [], markAllDone: true)
                    }
                    lastRunCheckpoint = nil

                    // Extract any <file_edit> / <file_patch> proposals left in prose
                    let (finalProse, parsedEdits) = AIAgentService.extractFileEdits(from: fullVisibleNarrative) { rel in
                        guard let target = self.resolveSafeFile(rel, workspace: workspace) else { return nil }
                        return self.readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024)
                    }
                    let scopedEdits = parsedEdits.map { item -> AgentProposedEdit in
                        var copy = item
                        copy.workspacePath = WorkspaceManager.canonicalPath(boundRoot)
                        copy.checkpointID = nil
                        return copy
                    }
                    let testProposal = AgentTestProposal.extract(from: finalProse)
                    let finalDisplay = testProposal.text.isEmpty
                        ? (activePlan != nil
                            ? L10n.tr("Đã lập kế hoạch bên dưới — bấm duyệt để chạy.", "Execution plan ready below — approve to execute.")
                            : (scopedEdits.isEmpty ? L10n.tr("Đã hoàn tất.", "Completed.") : L10n.tr("(Xem đề xuất bên dưới)", "(Review proposals below)")))
                        : testProposal.text

                    let finalCitations = turnWebCitations
                    aiService.mutateMessage(assistantMessageID) {
                        $0.modelLabel = turnOutput.modelLabel
                        $0.providerLabel = turnOutput.displayProviderLabel
                        $0.providerBrandID = turnOutput.providerBrandID
                        $0.text = finalDisplay
                        $0.proposedEdits = scopedEdits
                        $0.proposedTestCommand = testProposal.command
                        $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                        $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                        $0.webCitations = finalCitations
                        if let lastCheckpointID { $0.recordCheckpoint(lastCheckpointID) }
                        $0.isStreaming = false
                    }
                    if aiService.streamState.activeMessageID == assistantMessageID {
                        aiService.streamState.finish()
                    }
                    aiService.bumpStreamRevision()

                    statusBanner = L10n.tr(
                        "Hoàn tất sau \(turn) lượt (\(executedTools) công cụ) • \(turnOutput.modelLabel)",
                        "Completed in \(turn) turn(s) (\(executedTools) tool calls) • \(turnOutput.modelLabel)"
                    )
                    liveActivityLabel = ""
                    AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                        title: L10n.tr("AI Agent đã hoàn tất", "AI Agent Completed"),
                        body: L10n.tr(
                            "Hoàn tất sau \(turn) lượt (\(executedTools) công cụ) • \(String(finalDisplay.prefix(100)))",
                            "Completed in \(turn) turn(s) (\(executedTools) tool calls) • \(String(finalDisplay.prefix(100)))"
                        )
                    )
                    AgentBackgroundCoordinator.shared.triggerSuccessHaptic()
                    await projectAgent.record("On-Device Agent", "[\(mode.shortLabel)] \(String(userPrompt.prefix(80))) — \(executedTools) tools", project: boundRoot)
                    return
                }

                // Execute up to 12 tool invocations per turn using wave-partitioned parallelism:
                // contiguous runs of 2+ read-only tools execute concurrently (up to 6 tasks), while mutating tools execute serially at barriers!
                let maxBatchCalls = 12
                let batch = Array(plannedCalls.prefix(maxBatchCalls))
                let deferredCalls = plannedCalls.count > maxBatchCalls ? Array(plannedCalls.dropFirst(maxBatchCalls)) : []

                var nativeToolResults: [AgentToolResultPayload] = parseErrorToolResults
                var xmlToolFeedbackBlocks: [String] = []
                var doomNudges: [String] = []

                let turnLiveTelemetry = Self.livePreviewTelemetryProvider?()
                let activeLiveServerPort = (turnLiveTelemetry?.isRunning == true) ? turnLiveTelemetry?.port : nil

                // Partition batch into contiguous waves of parallel-read vs serial items
                enum BatchWave {
                    case parallelRead([PlannedToolCall])
                    case serial(PlannedToolCall)
                }
                var waves: [BatchWave] = []
                var pendingReadWave: [PlannedToolCall] = []
                func flushReadWave() {
                    if pendingReadWave.count >= 2 {
                        waves.append(.parallelRead(pendingReadWave))
                    } else if let single = pendingReadWave.first {
                        waves.append(.serial(single))
                    }
                    pendingReadWave.removeAll(keepingCapacity: true)
                }
                for planned in batch {
                    if isParallelReadOnlyEligible(
                        planned,
                        effectivePermission: effectivePermission,
                        activeLiveServerPort: activeLiveServerPort
                    ) {
                        pendingReadWave.append(planned)
                    } else {
                        flushReadWave()
                        waves.append(.serial(planned))
                    }
                }
                flushReadWave()

                func recordToolResult(planned: PlannedToolCall, ok: Bool, statusTag: String, rawOutput: String) {
                    let inv = planned.invocation
                    let toolLabel = inv.tool == .mcpTool ? (inv.arguments["qualified_name"] ?? inv.tool.rawValue) : inv.tool.rawValue
                    let clipped = AgentToolOutputClipper.clip(rawOutput, tool: inv.tool, maxChars: 8000)
                    if planned.isNativeCall {
                        nativeToolResults.append(AgentToolResultPayload(
                            callID: planned.callID,
                            toolName: toolLabel,
                            output: clipped,
                            isError: !ok
                        ))
                    } else {
                        xmlToolFeedbackBlocks.append("<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"\(statusTag)\">\n\(clipped)\n</tool_result>")
                    }
                }

                func updateSemanticIndexIncrementally(for mutatedPaths: [String]) {
                    guard let cached = semanticIndexCache,
                          cached.key.workspaceRootPath == boundRootCanon else {
                        semanticIndexMutationEpoch &+= 1
                        semanticIndexCache = nil
                        return
                    }
                    semanticIndexMutationEpoch &+= 1
                    for rel in mutatedPaths {
                        if let target = resolveSafeFile(rel, workspace: workspace),
                           let updatedText = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                            fileVersionTracker.recordWrite(path: target.rel, content: updatedText)
                            if let indexable = Self.readIndexableContent(url: target.url, rel: target.rel, openTabBuffer: updatedText) {
                                cached.index.upsertDocument(path: target.rel, content: indexable)
                            } else {
                                cached.index.removeDocument(path: target.rel)
                            }
                        } else {
                            cached.index.removeDocument(path: rel)
                        }
                    }
                    let newTreeCount = workspace.flattenFiles(in: workspace.fileTree).count
                    let updatedKey = computeSemanticIndexCacheKey(
                        workspace: workspace,
                        fileTreeCount: newTreeCount,
                        maxFiles: cached.key.maxFiles
                    )
                    semanticIndexCache = SemanticIndexCacheEntry(key: updatedKey, index: cached.index)
                }

                for wave in waves {
                    if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
                    switch wave {
                    case .parallelRead(let readBatch):
                        var stepIDByIndex: [Int: UUID] = [:]
                        var deniedByIndex: [Int: String] = [:]
                        var runnableItems: [(index: Int, planned: PlannedToolCall)] = []

                        for (idx, planned) in readBatch.enumerated() {
                            let inv = planned.invocation
                            let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                                invocation: inv,
                                level: effectivePermission,
                                sessionAllowedTools: sessionAllowedTools,
                                mcpReadOnlyHint: inv.tool == .mcpTool ? (planned.mcpDescriptor?.readOnlyHint ?? false) : nil,
                                mcpDestructiveHint: inv.tool == .mcpTool ? (planned.mcpDescriptor?.destructiveHint ?? true) : false,
                                allowedLiveServerPort: activeLiveServerPort
                            )
                            let stepID = UUID()
                            stepIDByIndex[idx] = stepID
                            switch decision {
                            case .allow:
                                steps.append(OnDeviceAgentStep(
                                    id: stepID,
                                    stepIndex: steps.count + 1,
                                    tool: inv.tool,
                                    summary: inv.targetSummary,
                                    status: .running,
                                    detail: ""
                                ))
                                runnableItems.append((idx, planned))
                            case .deny(let reason), .requireApproval(let reason):
                                steps.append(OnDeviceAgentStep(
                                    id: stepID,
                                    stepIndex: steps.count + 1,
                                    tool: inv.tool,
                                    summary: inv.targetSummary,
                                    status: .denied,
                                    detail: reason
                                ))
                                deniedByIndex[idx] = reason
                            }
                        }
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)

                        if !runnableItems.isEmpty {
                            currentToolSummary = L10n.tr(
                                "Chạy song song \(runnableItems.count) công cụ đọc",
                                "Running \(runnableItems.count) read tools in parallel"
                            )
                            statusBanner = currentToolSummary
                            liveActivityLabel = L10n.tr(
                                "Đang đọc \(runnableItems.count) nguồn song song…",
                                "Reading \(runnableItems.count) sources…"
                            )
                            aiService.streamState.setStatus(liveActivityLabel)
                        }

                        let maxConcurrency = 6
                        var resultsByIndex: [Int: (ok: Bool, output: String, durationMs: Int)] = [:]
                        await withTaskGroup(of: (index: Int, ok: Bool, output: String, durationMs: Int).self) { group in
                            var nextSlot = 0
                            var inFlight = 0

                            func enqueueNext() {
                                while nextSlot < runnableItems.count && inFlight < maxConcurrency {
                                    let item = runnableItems[nextSlot]
                                    nextSlot += 1
                                    inFlight += 1
                                    group.addTask { @MainActor [weak self] in
                                        guard let self,
                                              self.activeRunID == runID,
                                              !Task.isCancelled,
                                              WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                                            return (item.index, false, "Cancelled", 0)
                                        }
                                        let t0 = Date()
                                        let exec = await self.runTool(
                                            item.planned.invocation,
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
                                        let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                                        return (item.index, exec.ok, exec.output, elapsed)
                                    }
                                }
                            }

                            enqueueNext()
                            while let completed = await group.next() {
                                inFlight -= 1
                                resultsByIndex[completed.index] = (completed.ok, completed.output, completed.durationMs)
                                if let stepID = stepIDByIndex[completed.index] {
                                    updateStep(stepID) {
                                        $0.status = completed.ok ? .succeeded : .failed
                                        $0.detail = String(completed.output.prefix(2000))
                                        $0.durationMs = completed.durationMs
                                    }
                                }
                                if !Task.isCancelled && self.activeRunID == runID && WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon {
                                    enqueueNext()
                                }
                            }
                        }

                        guard self.activeRunID == runID else { return }
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                            abortForWorkspaceSwitch(
                                assistantMessageID: assistantMessageID,
                                in: aiService,
                                visibleNarrative: fullVisibleNarrative,
                                notice: workspaceChangedNotice
                            )
                            return
                        }
                        executedTools += resultsByIndex.count
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)

                        for (idx, planned) in readBatch.enumerated() {
                            if let deniedReason = deniedByIndex[idx] {
                                recordToolResult(planned: planned, ok: false, statusTag: "denied", rawOutput: deniedReason)
                            } else if let res = resultsByIndex[idx] {
                                if res.ok && planned.invocation.tool == .readFile,
                                   let rawPath = planned.invocation.arguments["path"],
                                   let target = resolveSafeFile(rawPath, workspace: workspace),
                                   let body = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                                    fileVersionTracker.recordRead(path: target.rel, content: body)
                                }
                                recordToolResult(planned: planned, ok: res.ok, statusTag: res.ok ? "ok" : "error", rawOutput: res.output)
                                switch doomDetector.recordToolOutcome(
                                    tool: planned.invocation.tool,
                                    canonicalKey: dedupKey(for: planned.invocation),
                                    succeeded: res.ok
                                ) {
                                case .ok: break
                                case .nudge(let msg): doomNudges.append(msg)
                                case .stop(let msg):
                                    doomNudges.append(msg)
                                    shouldStopLoop = true
                                }
                            }
                        }

                    case .serial(let planned):
                        let invocation = planned.invocation
                        if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                            abortForWorkspaceSwitch(
                                assistantMessageID: assistantMessageID,
                                in: aiService,
                                visibleNarrative: fullVisibleNarrative,
                                notice: workspaceChangedNotice
                            )
                            return
                        }

                        let toolLabel = invocation.tool == .mcpTool
                            ? (invocation.arguments["qualified_name"] ?? invocation.tool.rawValue)
                            : invocation.tool.rawValue
                        let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                            invocation: invocation,
                            level: effectivePermission,
                            sessionAllowedTools: sessionAllowedTools,
                            mcpReadOnlyHint: invocation.tool == .mcpTool ? (planned.mcpDescriptor?.readOnlyHint ?? false) : nil,
                            mcpDestructiveHint: invocation.tool == .mcpTool ? (planned.mcpDescriptor?.destructiveHint ?? true) : false,
                            allowedLiveServerPort: activeLiveServerPort
                        )
                        let stepNumber = steps.count + 1
                        let stepID = UUID()

                        switch decision {
                        case .deny(let reason):
                            steps.append(OnDeviceAgentStep(
                                id: stepID,
                                stepIndex: stepNumber,
                                tool: invocation.tool,
                                summary: invocation.targetSummary,
                                status: .denied,
                                detail: reason
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                            recordToolResult(planned: planned, ok: false, statusTag: "denied", rawOutput: reason)
                            continue

                        case .requireApproval(let reason):
                            steps.append(OnDeviceAgentStep(
                                id: stepID,
                                stepIndex: stepNumber,
                                tool: invocation.tool,
                                summary: invocation.targetSummary,
                                status: .awaitingApproval,
                                detail: reason
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                            currentToolSummary = "\(toolLabel): \(invocation.targetSummary)"
                            statusBanner = L10n.tr(
                                "Chờ bạn duyệt: \(toolLabel) (\(invocation.targetSummary))",
                                "Awaiting approval: \(toolLabel) (\(invocation.targetSummary))"
                            )
                            liveActivityLabel = L10n.tr(
                                "Chờ duyệt: \(invocation.tool.localizedName(isVietnamese: true))",
                                "Approval needed: \(invocation.tool.displayName)"
                            )
                            aiService.streamState.setStatus(liveActivityLabel)
                            let choice = await requestApproval(runID: runID, invocation: invocation, reason: reason)
                            guard self.activeRunID == runID else { return }
                            guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                                abortForWorkspaceSwitch(
                                    assistantMessageID: assistantMessageID,
                                    in: aiService,
                                    visibleNarrative: fullVisibleNarrative,
                                    notice: workspaceChangedNotice
                                )
                                return
                            }
                            switch choice {
                            case .approveOnce:
                                break
                            case .allowToolForSession:
                                sessionAllowedTools.insert(invocation.tool)
                            case .deny:
                                updateStep(stepID) {
                                    $0.status = .denied
                                    $0.detail = L10n.tr("Người dùng đã từ chối thao tác này.", "User denied this action.")
                                }
                                syncInlineToolSteps(to: assistantMessageID, in: aiService)
                                recordToolResult(planned: planned, ok: false, statusTag: "denied", rawOutput: "User denied execution.")
                                continue
                            case .stopRun:
                                updateStep(stepID) {
                                    $0.status = .denied
                                    $0.detail = L10n.tr("Đã dừng bởi người dùng.", "Stopped by user.")
                                }
                                syncInlineToolSteps(to: assistantMessageID, in: aiService)
                                shouldStopLoop = true
                                break
                            }

                        case .allow:
                            steps.append(OnDeviceAgentStep(
                                id: stepID,
                                stepIndex: stepNumber,
                                tool: invocation.tool,
                                summary: invocation.targetSummary,
                                status: .running,
                                detail: ""
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                        }

                        if shouldStopLoop || Task.isCancelled || self.activeRunID != runID { break }
                        updateStep(stepID) { $0.status = .running }
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)
                        currentToolSummary = "\(toolLabel): \(invocation.targetSummary)"
                        statusBanner = L10n.tr(
                            "Đang chạy \(toolLabel): \(invocation.targetSummary)",
                            "Running \(toolLabel): \(invocation.targetSummary)"
                        )
                        let shortAct = activityLabel(for: invocation)
                        liveActivityLabel = shortAct
                        aiService.streamState.setStatus(shortAct)

                        // Check file freshness before single-file mutations
                        var staleWarning: String? = nil
                        if invocation.tool == .patchFile || invocation.tool == .applyUnifiedDiff || invocation.tool == .writeFile,
                           let rawPath = invocation.arguments["path"],
                           let target = resolveSafeFile(rawPath, workspace: workspace),
                           let currentBody = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                            staleWarning = fileVersionTracker.staleWarningBeforeEdit(path: target.rel, currentContent: currentBody)
                        }

                        let t0 = Date()
                        let exec = await runTool(
                            invocation,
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
                        guard self.activeRunID == runID else { return }
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                            abortForWorkspaceSwitch(
                                assistantMessageID: assistantMessageID,
                                in: aiService,
                                visibleNarrative: fullVisibleNarrative,
                                notice: workspaceChangedNotice
                            )
                            return
                        }
                        let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
                        executedTools += 1

                        if exec.ok && invocation.tool == .readFile,
                           let rawPath = invocation.arguments["path"],
                           let target = resolveSafeFile(rawPath, workspace: workspace),
                           let body = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                            fileVersionTracker.recordRead(path: target.rel, content: body)
                        }

                        if exec.ok && !exec.mutatedPaths.isEmpty {
                            editedPathsThisRun.formUnion(exec.mutatedPaths)
                            for path in exec.mutatedPaths where !lastRunModifiedFiles.contains(path) {
                                lastRunModifiedFiles.append(path)
                            }
                            updateSemanticIndexIncrementally(for: exec.mutatedPaths)
                            syncApprovedPlanProgress(mutatedPaths: exec.mutatedPaths, markAllDone: false)
                            if let latestCP = projectAgent.checkpoints.first?.id {
                                lastCheckpointID = latestCP
                                if !lastRunCheckpointIDs.contains(latestCP) {
                                    lastRunCheckpointIDs.insert(latestCP, at: 0)
                                }
                                aiService.mutateMessage(assistantMessageID) {
                                    $0.recordCheckpoint(latestCP)
                                }
                            }
                        }

                        updateStep(stepID) {
                            $0.status = exec.ok ? .succeeded : .failed
                            $0.detail = String(exec.output.prefix(2000))
                            $0.durationMs = elapsedMs
                        }
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)
                        let outputWithFreshness = staleWarning.map { "\(exec.output)\n\n\($0)" } ?? exec.output
                        recordToolResult(planned: planned, ok: exec.ok, statusTag: exec.ok ? "ok" : "error", rawOutput: outputWithFreshness)

                        switch doomDetector.recordToolOutcome(
                            tool: invocation.tool,
                            canonicalKey: dedupKey(for: invocation),
                            succeeded: exec.ok
                        ) {
                        case .ok: break
                        case .nudge(let msg): doomNudges.append(msg)
                        case .stop(let msg):
                            doomNudges.append(msg)
                            shouldStopLoop = true
                        }
                    }
                }

                // Always emit matching deferred responses for any native tool calls beyond the 12-call cap
                // so OpenAI/Anthropic/Gemini never reject an unmatched tool_call_id!
                for deferred in deferredCalls {
                    recordToolResult(
                        planned: deferred,
                        ok: false,
                        statusTag: "deferred",
                        rawOutput: "Deferred: per-turn tool limit (\(maxBatchCalls)) reached. Re-issue this tool call on the next turn if still needed."
                    )
                }

                if shouldStopLoop || Task.isCancelled || self.activeRunID != runID { break }

                var trailingParts: [String] = []
                if !xmlToolFeedbackBlocks.isEmpty {
                    trailingParts.append(xmlToolFeedbackBlocks.joined(separator: "\n\n"))
                }
                if !doomNudges.isEmpty {
                    trailingParts.append("[Guardrail notice]\n" + doomNudges.joined(separator: "\n"))
                }
                if hasNativeToolCalls {
                    turns.append(AIChatTurn(
                        role: .user,
                        text: trailingParts.joined(separator: "\n\n"),
                        toolResults: nativeToolResults
                    ))
                } else {
                    trailingParts.append("Continue toward the user's goal. Call more tools if needed, or provide a concise final summary with no tool calls when complete.")
                    turns.append(AIChatTurn(
                        role: .user,
                        text: trailingParts.joined(separator: "\n\n")
                    ))
                }
            }
        }

        guard self.activeRunID == runID else { return }
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
            abortForWorkspaceSwitch(
                assistantMessageID: assistantMessageID,
                in: aiService,
                visibleNarrative: fullVisibleNarrative,
                notice: workspaceChangedNotice
            )
            return
        }
        if Task.isCancelled || shouldStopLoop {
            commitStoppedMessage(
                assistantMessageID: assistantMessageID,
                in: aiService,
                visibleNarrative: fullVisibleNarrative,
                thinkingNarrative: fullThinkingNarrative,
                thinkingDurationSec: totalThinkingSec,
                resolvedMetadata: lastResolvedTurnMetadata
            )
        } else {
            let remainingTodos = liveTodoItems
                .filter { $0.status != .done }
                .map(\.title)
            lastRunCheckpoint = AgentRunCheckpointSummary(
                originalGoal: userPrompt,
                mode: mode,
                turnsCompleted: effectiveMaxTurns,
                toolCallsCompleted: executedTools,
                modifiedFiles: lastRunModifiedFiles,
                remainingTodos: remainingTodos,
                lastNarrativeExcerpt: String(fullVisibleNarrative.suffix(500)),
                forceAutonomousFixLoop: forceAutonomousFixLoop
            )
            let budgetBanner = L10n.tr(
                "Đạt giới hạn \(effectiveMaxTurns) lượt (\(executedTools) công cụ). Bấm \"Tiếp tục (+8 lượt)\" bên dưới để chạy tiếp.",
                "Reached \(effectiveMaxTurns)-turn budget (\(executedTools) tool calls). Tap \"Continue (+8 turns)\" below to resume."
            )
            statusBanner = budgetBanner
            let resolvedMeta = lastResolvedTurnMetadata
            let finalCitations = turnWebCitations
            aiService.mutateMessage(assistantMessageID) {
                if let meta = resolvedMeta {
                    $0.modelLabel = meta.modelLabel
                    $0.providerLabel = meta.providerLabel
                    $0.providerBrandID = meta.providerBrandID
                }
                $0.text = fullVisibleNarrative.isEmpty ? budgetBanner : fullVisibleNarrative + "\n\n_\(budgetBanner)_"
                $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                if !finalCitations.isEmpty { $0.webCitations = finalCitations }
                $0.isStreaming = false
            }
            if aiService.streamState.activeMessageID == assistantMessageID {
                aiService.streamState.finish()
            }
            aiService.bumpStreamRevision()
            liveActivityLabel = ""
            AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                title: L10n.tr("AI Agent tạm dừng theo giới hạn lượt", "AI Agent Reached Turn Budget"),
                body: budgetBanner
            )
            AgentBackgroundCoordinator.shared.triggerSuccessHaptic()
        }
    }
}
