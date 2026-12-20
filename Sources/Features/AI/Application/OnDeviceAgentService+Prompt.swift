import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    // MARK: - Unified System Prompt Builder

    func buildUnifiedSystemPrompt(
        mode: AgentChatMode,
        workspaceTree: String,
        activeFile: String?,
        permissionLevel: AgentPermissionLevel,
        sshConnected: Bool,
        theosAvailable: Bool,
        enabledTools: [AgentToolKind],
        memoryContext: String,
        savedMemoryContext: String = "",
        workspaceRulesBlock: String,
        customUserInstructions: String,
        semanticContextBlock: String,
        diagnosticsSummary: String,
        lastConsoleOutput: String,
        mcpTools: [MCPToolDescriptor] = [],
        autonomousFixLoopActive: Bool = false
    ) -> String {
        let mcpSummaryBlock: String
        if mcpTools.isEmpty {
            mcpSummaryBlock = ""
        } else {
            let toolList = mcpTools.prefix(40).map { tool -> String in
                let modeTag = tool.readOnlyHint ? "read-only" : "mutating"
                return "`\(tool.qualifiedName)` (\(tool.serverName), \(modeTag))"
            }.joined(separator: ", ")
            mcpSummaryBlock = "\nMCP External Tools: \(toolList)."
        }

        let toolsSummaryBlock: String
        if enabledTools.isEmpty && mcpTools.isEmpty {
            toolsSummaryBlock = "Available Tools: None (direct answer mode)."
        } else {
            let readList = enabledTools.filter(\.isReadOnly).map { "`\($0.rawValue)`" }.joined(separator: ", ")
            let mutateList = enabledTools.filter { !$0.isReadOnly && $0.isFileMutation }.map { "`\($0.rawValue)`" }.joined(separator: ", ")
            let execList = enabledTools.filter { !$0.isReadOnly && !$0.isFileMutation }.map { "`\($0.rawValue)`" }.joined(separator: ", ")
            var lines: [String] = ["Available Tools:"]
            if !readList.isEmpty { lines.append("Read/Inspect: \(readList).") }
            if !mutateList.isEmpty { lines.append("Write/Mutate: \(mutateList).") }
            if !execList.isEmpty { lines.append("Run/Verify/Web: \(execList).") }
            toolsSummaryBlock = lines.joined(separator: "\n") + mcpSummaryBlock
        }

        let activeFileLine = activeFile.map { "\nActive Editor File: \($0)." } ?? ""
        var sections: [String] = [
            """
            You are an AI coding assistant with access to local workspace tools. Use tools when needed to inspect, search, edit, or verify code; be concise. \(AppLanguage.current.assistantInstruction)
            Current Mode: \(mode.shortLabel) | Permission Level: \(permissionLevel.shortBadge).
            SSH VPS Connected: \(sshConnected ? "YES" : "NO") | Theos Workspace: \(theosAvailable ? "YES" : "NO").\(activeFileLine)

            \(mode.systemInstruction)

            Tool Calling:
            - Prefer native function/tool calls when provided by the API.
            - If native tool calling is unavailable, emit structured XML tool tags:
              <agent_tool name="TOOL_NAME">{"arg":"value"}</agent_tool>
            - For `patch_file`: <agent_tool name="patch_file" path="rel/path">\n<<<<<<< SEARCH\nold\n=======\nnew\n>>>>>>> REPLACE\n</agent_tool>
            - For `apply_unified_diff`: <agent_tool name="apply_unified_diff" path="rel/path">\n@@ -1,3 +1,3 @@\n...\n</agent_tool>
            - For `write_file`: <agent_tool name="write_file" path="rel/path">\nfull content\n</agent_tool>

            \(toolsSummaryBlock)

            Hard Guardrails:
            - Always inspect files before modifying them. Never fabricate contents.
            - Prefer `patch_file`, `apply_unified_diff`, `multi_edit`, or `batch_replace_in_project` (atomic checkpoint) over rewriting whole files.
            - Never attempt to read or write `.env`, private keys, certificates, or paths outside the workspace.
            - Never fabricate test results; only report what tool output confirmed.
            - When finished, respond cleanly without any tool calls.
            """
        ]

        if autonomousFixLoopActive {
            sections.append("Autonomous Fix Loop enabled: after every code edit, verify via inspect_build_errors / inspect_live_preview / run_project_tests, patch any remaining errors using apply_unified_diff, and repeat until clean or stopped.")
        }

        let trimmedCustomInstructions = customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustomInstructions.isEmpty {
            sections.append("Custom User Instructions:\n\(String(trimmedCustomInstructions.prefix(2000)))")
        }
        let trimmedSavedMemory = savedMemoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSavedMemory.isEmpty {
            sections.append(trimmedSavedMemory)
        }
        let effectiveWorkspaceRules = trimmedSavedMemory.isEmpty
            ? workspaceRulesBlock
            : AIMemoryCore.stripManagedRulesBlock(workspaceRulesBlock)
        if !effectiveWorkspaceRules.isEmpty {
            sections.append(effectiveWorkspaceRules)
        }
        if !memoryContext.isEmpty {
            sections.append("Project Memory:\n\(memoryContext)")
        }
        sections.append("Workspace Tree:\n\(String(workspaceTree.prefix(3500)))")
        if !semanticContextBlock.isEmpty {
            sections.append("Auto-Retrieved Relevant Files:\n\(semanticContextBlock)")
        }
        if !diagnosticsSummary.isEmpty {
            sections.append("Current Diagnostics:\n\(String(diagnosticsSummary.prefix(2000)))")
        }
        let consoleTail = String(lastConsoleOutput.suffix(1500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !consoleTail.isEmpty {
            sections.append("Latest Console Output:\n\(consoleTail)")
        }
        return sections.joined(separator: "\n\n")
    }
}
