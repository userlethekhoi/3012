import Foundation

extension AgentToolkitV3Core {
    // MARK: Dynamic Context-Aware Tool Selection

    public static func selectDynamicToolNames(
        modeRaw: String,
        allToolNames: [String],
        sshConnected: Bool,
        isTheosProject: Bool,
        hasSQLFiles: Bool,
        liveServerRunning: Bool,
        hasMergeConflicts: Bool,
        compactDeduplicated: Bool = false
    ) -> [String] {
        let mode = modeRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let legacyDuplicateNames: Set<String> = [
            "grep_regex",
            "git_log_and_branch",
            "run_project_tests"
        ]

        switch mode {
        case "ask":
            return []

        case "plan":
            var allowedPlanTools: Set<String> = [
                "list_files",
                "read_file",
                "read_multiple_files",
                "get_file_outline",
                "search_code",
                "grep_regex",
                "semantic_search",
                "find_symbol",
                "git_status",
                "git_diff",
                "git_log",
                "git_log_and_branch",
                "get_diagnostics",
                "inspect_build_errors",
                "update_agent_todo",
                "delegate_explore"
            ]
            if liveServerRunning {
                allowedPlanTools.insert("inspect_live_preview")
            }
            if compactDeduplicated {
                allowedPlanTools.subtract(legacyDuplicateNames)
            }
            return allToolNames.filter { allowedPlanTools.contains($0) }

        case "agent":
            var omittedTools: Set<String> = []
            if !isTheosProject {
                omittedTools.insert("trigger_theos_build")
            }
            if !sshConnected {
                omittedTools.insert("run_ssh_command")
            }
            if !hasSQLFiles {
                omittedTools.insert("run_local_sql")
            }
            if !liveServerRunning {
                omittedTools.insert("inspect_live_preview")
            }
            if !hasMergeConflicts {
                omittedTools.insert("resolve_merge_conflict")
            }
            if compactDeduplicated {
                omittedTools.formUnion(legacyDuplicateNames)
            }
            return allToolNames.filter { !omittedTools.contains($0) }

        default:
            return []
        }
    }

    // MARK: Agent Todo Checklist Parser

    public static func parseTodoItems(from rawJSON: String) -> [AgentTodoItem] {
        let maxItems = 20
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let cleaned = stripOuterCodeFence(trimmed)

        if let jsonItems = parseTodoItemsFromJSON(cleaned, maxItems: maxItems) {
            return jsonItems
        }

        return parseTodoItemsFromMarkdown(cleaned, maxItems: maxItems)
    }

    private static func stripOuterCodeFence(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        let lines = splitLinesNormalized(text)
        guard lines.count >= 2 else { return text }
        var start = 0
        if lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            start = 1
        }
        var end = lines.count
        if end > start && lines[end - 1].trimmingCharacters(in: .whitespaces) == "```" {
            end -= 1
        }
        return lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseTodoItemsFromJSON(_ text: String, maxItems: Int) -> [AgentTodoItem]? {
        guard let data = text.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }

        let rawArray: [Any]
        if let arr = jsonObject as? [Any] {
            rawArray = arr
        } else if let dict = jsonObject as? [String: Any] {
            if let arr = dict["items"] as? [Any] {
                rawArray = arr
            } else if let arr = dict["todos"] as? [Any] {
                rawArray = arr
            } else if let arr = dict["tasks"] as? [Any] {
                rawArray = arr
            } else {
                return nil
            }
        } else {
            return nil
        }

        var items: [AgentTodoItem] = []
        var usedIDs: Set<String> = []
        items.reserveCapacity(min(rawArray.count, maxItems))

        for entry in rawArray {
            guard items.count < maxItems else { break }
            guard let dict = entry as? [String: Any] else { continue }

            let titleKeys = ["title", "text", "task", "content", "label"]
            let rawTitle = titleKeys.lazy.compactMap { dict[$0] as? String }.first ?? ""
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            var rawID = ""
            if let idStr = dict["id"] as? String {
                rawID = idStr.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let idInt = strictJSONInt(dict["id"]) {
                rawID = String(idInt)
            } else if let raw = dict["id"], !(raw is NSNull), !isJSONBool(raw) {
                if let idNum = raw as? NSNumber, idNum.doubleValue.isFinite {
                    rawID = idNum.stringValue
                } else if let idDouble = raw as? Double, idDouble.isFinite {
                    rawID = String(idDouble)
                }
            }
            if rawID.isEmpty {
                rawID = "todo-\(items.count + 1)"
            }
            var uniqueID = rawID
            var suffix = 2
            while usedIDs.contains(uniqueID) {
                uniqueID = "\(rawID)-\(suffix)"
                suffix += 1
            }
            usedIDs.insert(uniqueID)

            let status = parseTodoStatus(from: dict)
            items.append(AgentTodoItem(id: uniqueID, title: title, status: status))
        }

        return items
    }

    private static func parseTodoStatus(from dict: [String: Any]) -> AgentTodoItem.Status {
        if let statusRaw = (dict["status"] as? String) ?? (dict["state"] as? String) {
            let normalized = statusRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch normalized {
            case "done", "completed", "complete", "finished", "x":
                return .done
            case "in_progress", "inprogress", "in-progress", "active", "working", "running", "doing", "~":
                return .inProgress
            default:
                return .pending
            }
        }
        if let doneBool = strictJSONBool(dict["done"]), doneBool {
            return .done
        }
        if let completedBool = strictJSONBool(dict["completed"]), completedBool {
            return .done
        }
        return .pending
    }

    private static func parseTodoItemsFromMarkdown(_ text: String, maxItems: Int) -> [AgentTodoItem] {
        guard let checkboxRegex = try? NSRegularExpression(
            pattern: #"^\s*(?:[-*+]|\d+\.)\s*\[([ xX~/\->]?)\]\s*(.+)$"#,
            options: []
        ) else {
            return []
        }

        let lines = splitLinesNormalized(text)
        var items: [AgentTodoItem] = []

        for line in lines {
            guard items.count < maxItems else { break }
            guard let groups = firstRegexMatchGroups(checkboxRegex, in: line), groups.count >= 3 else {
                continue
            }
            let marker = groups[1].trimmingCharacters(in: .whitespaces).lowercased()
            let title = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            let status: AgentTodoItem.Status
            switch marker {
            case "x":
                status = .done
            case "~", "/", "-", ">":
                status = .inProgress
            default:
                status = .pending
            }

            items.append(
                AgentTodoItem(
                    id: "todo-\(items.count + 1)",
                    title: title,
                    status: status
                )
            )
        }
        return items
    }

    // MARK: Shared Pure-Foundation Helpers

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

    static func splitLinesNormalized(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    static func firstRegexMatchGroups(_ regex: NSRegularExpression, in text: String) -> [String]? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        var groups: [String] = []
        groups.reserveCapacity(match.numberOfRanges)
        for i in 0..<match.numberOfRanges {
            let r = match.range(at: i)
            if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
                groups.append(String(text[swiftRange]))
            } else {
                groups.append("")
            }
        }
        return groups
    }
}
