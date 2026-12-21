import Foundation

extension CoreRegressionTests {
    static func testAgentBatchFeedback() throws {
        // Compact descriptions must preserve the same tool contract for every transport.
        let kinds: [AgentToolKind] = [.readFile, .searchCode, .patchFile, .runTests]
        let chat = AgentToolSchemaBuilder.openAIChatTools(for: kinds)
        let responses = AgentToolSchemaBuilder.openAIResponsesTools(for: kinds)
        let anthropic = AgentToolSchemaBuilder.anthropicTools(for: kinds)
        let gemini = AgentToolSchemaBuilder.geminiTools(for: kinds).first?["functionDeclarations"] as? [[String: Any]]
        let required = [["path"], ["query"], ["path", "patch"], []]
        let fields = [
            ["path":"string", "start_line":"integer", "end_line":"integer"],
            ["query":"string", "regex":"boolean", "directory":"string", "glob":"string",
             "case_sensitive":"boolean", "context_lines":"integer", "max_matches":"integer"],
            ["path":"string", "patch":"string"], ["path":"string", "command":"string"]
        ]
        for i in kinds.indices {
            let function = chat[i]["function"] as? [String: Any]
            let parameters = responses[i]["parameters"] as? [String: Any]
            precondition(responses[i]["name"] as? String == kinds[i].rawValue)
            precondition((parameters?["required"] as? [String] ?? []) == required[i])
            let properties = parameters?["properties"] as? [String: [String: Any]]
            precondition(properties?.compactMapValues { $0["type"] as? String } == fields[i])
            let expected = try JSONSerialization.data(withJSONObject: parameters ?? [:], options: .sortedKeys)
            for schema in [function?["parameters"], anthropic[i]["input_schema"], gemini?[i]["parameters"]] {
                let actual = try JSONSerialization.data(withJSONObject: schema ?? [:], options: .sortedKeys)
                precondition(actual == expected)
            }
        }
        let uncertain = AgentEditIntent.parse("Sync the item in config/app.json to rates.txt. Read both.")
        precondition(uncertain == .clarify("config/app.json", "rates.txt"))
        precondition(AgentEditIntent.parse("Đồng bộ dữ liệu giữa a.swift và b.swift").needsClarification)
        precondition(AgentEditIntent.parse("Sync from a.txt to b.txt") == .unspecified)
        precondition(AgentEditIntent.parse("Đồng bộ từ a.txt sang b.txt") == .unspecified)
        precondition(AgentEditIntent.parse("Explain a.txt and b.txt") == .unspecified)
        precondition(AgentEditIntent.parse("Fix sync.swift and syncTests.swift") == .unspecified)
        precondition(AgentEditIntent.parse("Sync only the R014 entry in shipping.json to rates.txt. Read both files first.").needsClarification)
        precondition(AgentEditIntent.parse("Edit shipping.json only. Use rates.txt as the source.") == .only("shipping.json"))
        precondition(AgentEditIntent.parse("Fix fee.py to match rule CODE_078 in read-only policy.txt.") == .unspecified)
        precondition(AgentEditIntent.parse("Chỉ sửa file app.js. Tham khảo lib.js") == .only("app.js"))
        let only = AgentEditIntent.parse("Edit app.js only. Read lib.js too.")
        precondition(only == .only("app.js"))
        let good = AgentToolInvocation(tool: .patchFile, arguments: ["path":"./app.js"])
        let bad = AgentToolInvocation(tool: .writeFile, arguments: ["path":"lib.js"])
        precondition(!only.shouldPause([good]) && only.shouldPause([good, bad]))
        precondition(only.shouldPause([AgentToolInvocation(tool: .multiEdit,
            arguments: ["edits": #"[{"path":"app.js"},{"path":"lib.js"}]"#])]))
        let direct = "Edit data.json only. Update SKU23 from read-only rates.txt. Read both files first."
        func directExcerpt(_ prompt: String, key: String? = "SKU23", allowReads: Bool = true) -> String? {
            AgentEditIntent.parse(prompt).confirmedContext(request: prompt, confirmation: prompt, key: key) { path in
                precondition(allowReads)
                return path == "data.json" ? "SKU23 old" : "SKU23 new"
            }
        }
        precondition(directExcerpt(direct)?.hasSuffix("Source: rates.txt\n1: SKU23 new") == true)
        precondition(directExcerpt("Chỉ sửa data.json. Lấy SKU23 từ rates.txt. Đọc cả hai file trước.") != nil)
        precondition(directExcerpt(direct, key: nil, allowReads: false) == nil)
        for unsupported in [
            direct + " Ask before patching.",
            direct + " Do not send file contents.",
            direct + " Check third.txt.",
            "Edit data.json only. Update SKU23 from rates.txt.",
            "Edit data.json only. Compare SKU23 with rates.txt. Read both files.",
            "Sync SKU23 in data.json to rates.txt. Read both files."
        ] {
            precondition(directExcerpt(unsupported, allowReads: false) == nil)
        }
        let originalRequest = "Sync SKU23 in data.json to rates.txt."
        let answer = "Edit data.json only. Use rates.txt as the source."
        let question = "Update data.json from rates.txt or the reverse?"
        func lookup(_ text: String, reply: String = "Update data.json from rates.txt or the reverse?") -> String {
            AgentEditIntent.lookupRequest(in: text, previousRequest: originalRequest, previousReply: reply)
        }
        precondition(lookup(answer, reply: question) == originalRequest)
        func excerpts(_ source: String?, target: String = "before\nSKU23 old\nafter") -> String? {
            AgentEditIntent.parse(answer).confirmedContext(request: lookup(answer), confirmation: answer, key: "SKU23") {
                $0 == "data.json" ? target : source
            }
        }
        let denied = "Edit data.json only. Do not read rates.txt."
        precondition(AgentEditIntent.parse(denied).confirmedContext(request: lookup(denied), confirmation: denied, key: "SKU23") {
            _ in preconditionFailure("Unexpected read of an unconfirmed source")
        } == nil)
        let reverse = "Chỉ sửa rates.txt, dùng data.json làm nguồn."
        let reversed = AgentEditIntent.parse(reverse).confirmedContext(request: lookup(reverse), confirmation: reverse, key: "SKU23") {
            $0 == "rates.txt" ? "SKU23 old" : "SKU23 new"
        }
        precondition(reversed?.contains("Target: rates.txt\n1: SKU23 old\nSource: data.json\n1: SKU23 new") == true)
        precondition(reversed?.contains("run_tests") == false)
        let fresh = excerpts("private\nSKU23 new\nother")
        precondition(fresh?.contains("Target: data.json\n1: before\n2: SKU23 old\n3: after") == true)
        precondition(fresh?.hasSuffix("Source: rates.txt\n2: SKU23 new") == true)
        precondition(fresh?.contains("private") == false)
        precondition(excerpts("SKU23 changed")?.hasSuffix("SKU23 changed") == true)
        precondition(excerpts(nil) == nil && excerpts("SKU24") == nil)
        precondition(excerpts("SKU23\nSKU23") == nil && excerpts("SKU23 SKU23") == nil)
        precondition(excerpts("SKU230") == nil && excerpts("XSKU23") == nil)
        precondition(excerpts("SKU23", target: "SKU23\nSKU23") == nil)
        precondition(excerpts("SKU23\n" + String(repeating: "x", count: 65536)) == nil)
        precondition(excerpts("SKU23 " + String(repeating: "x", count: 900)) == nil)
        precondition(AgentEditIntent.parse(answer).confirmedContext(request: answer, confirmation: answer, key: "SKU23") {
            _ in preconditionFailure("Unexpected read without a pending question")
        } == nil)
        precondition(lookup(answer, reply: "Done.") == answer)
        precondition(lookup(answer + " Use SKU42.") == answer + " Use SKU42.")
        precondition(lookup("Edit other.txt only.") == "Edit other.txt only.")
        precondition(!uncertain.readyToAsk(afterReading: ["config/app.json"]))
        precondition(!uncertain.readyToAsk(afterReading: ["app.json", "rates.txt"]))
        precondition(uncertain.readyToAsk(afterReading: ["config/app.json", "rates.txt"]))
        precondition(!only.readyToAsk(afterReading: ["app.js", "lib.js"]))
        precondition(uncertain.shouldPause([]) && uncertain.shouldPause([good]))
        precondition(uncertain.shouldPause([AgentToolInvocation(tool: .runTests, arguments: [:])]))
        precondition(!uncertain.shouldPause([AgentToolInvocation(tool: .readFile, arguments: ["path":"a.txt"])]))
        let read = AgentToolInvocation(tool: .readFile, arguments: ["path": "a.swift"])
        let write = AgentToolInvocation(tool: .patchFile, arguments: read.arguments)
        let other = AgentToolInvocation(tool: .readFile, arguments: ["path": "b.swift"])
        let body = String(repeating: "let x = 42\n", count: 500)
        var batch = AgentReadBatch()
        func send(_ call: AgentToolInvocation, _ text: String, ok: Bool = true, native: Bool = true) -> String {
            batch.feedback(call, output: text, ok: ok, native: native)
        }
        precondition(send(read, body) == body)
        let repeated = send(read, body)
        precondition(repeated.contains("Identical"))
        precondition(send(other, body) == body)
        precondition(send(read, body + "é") == body + "é")
        precondition(send(read, body + "e\u{301}").utf8.count == body.utf8.count + 3)
        precondition(send(read, body, native: false) == body)
        precondition(send(read, body, native: false) == repeated)
        precondition(send(read, body, ok: false) == body)
        precondition(send(read, body) == body)
        _ = send(write, "done")
        precondition(send(read, body) == body)
        precondition(send(read, body + "changed") == body + "changed")
        precondition(send(read, body) == body)
        let explore = AgentToolInvocation(tool: .delegateExplore, arguments: ["question": "find", "focus_files": "../outside.swift"])
        guard case .deny = OnDeviceAgentPolicyEvaluator.decision(for: explore, level: .readOnly)
        else { fatalError("Restricted focus file accepted") }
        let calls = ["one_id", "two_id"].map {
            AgentNativeToolCall(id: $0, name: "read_file", argumentsJSON: #"{"path":"a.swift"}"#)
        }
        let results = zip(calls, [body, repeated]).map {
            AgentToolResultPayload(callID: $0.id, toolName: $0.name, output: $1)
        }
        let image = AgentStructuredImagePayload(mimeType: "image/png", base64Data: "YWJj")
        let turns: [AgentStructuredProtocolTurn] = [
            .init(role: "user", text: "before", images: [image]),
            .init(role: "assistant", text: "ok"),
            .init(role: "user", text: "current", images: [image, image]),
            .init(role: "assistant", text: "", toolCalls: calls),
            .init(role: "user", text: "", toolResults: results),
            .init(role: "assistant", text: "done")
        ]
        let compact = AgentLoopContextGovernor.evaluateAndOptimize(systemPrompt: "", turns: turns, modelID: "", forceCompact: true)
        precondition(compact.sourceIndices == [2, 3, 4, 5])
        precondition(compact.turns.first?.images == [image, image])
        precondition(compact.turns[2].toolResults == results)
        let later = Array(turns.dropFirst(2)) + [
            AgentStructuredProtocolTurn(role: "user", text: "unrelated"),
            AgentStructuredProtocolTurn(role: "assistant", text: "ok"),
            AgentStructuredProtocolTurn(role: "user", text: "next")
        ]
        let retained = AgentLoopContextGovernor.evaluateAndOptimize(systemPrompt: "", turns: later, modelID: "", forceCompact: true)
        precondition(retained.sourceIndices.first == 0 && retained.turns.first?.images == [image, image])
        precondition(retained.turns.last?.images.isEmpty == true)
        typealias S = AgentStructuredMessageSerializer
        for messages in [S.buildOpenAIChatMessages(system: "", turns: turns, includeSystem: false),
                         S.buildOpenAIResponsesInput(turns: turns), S.buildAnthropicMessages(turns: turns, enablePromptCaching: true),
                         S.buildGeminiContents(turns: turns)] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: messages), as: UTF8.self)
            precondition(json.contains("Identical") && json.contains("let x = 42"))
        }
        guard case .deny = OnDeviceAgentPolicyEvaluator.decision(for: write, level: .readOnly),
              case .requireApproval = OnDeviceAgentPolicyEvaluator.decision(for: write, level: .askEveryAction)
        else { fatalError("Patch permissions changed") }
        let change = AgentFilePatchEngine.SearchReplaceHunk(search: "old", replace: "new")
        func receipt(_ before: String, _ after: String) -> String {
            AgentEditFeedback.appliedLine(before: before, after: after, hunks: [change])
        }
        precondition(receipt("a\r\nold\r\nb", "a\r\nnew\r\nb") == "\nApplied line 2: new")
        precondition(receipt("old", "not the replacement").isEmpty)
        precondition(receipt("new", "new").isEmpty)
        precondition(receipt("old\nold", "new\nnew").isEmpty)
        precondition(receipt("old", "new\nother").isEmpty)
        precondition(AgentEditFeedback.appliedLine(before: "old", after: "new", hunks: [change, change]).isEmpty)
        let original = "return 0"
        func patch(_ from: String, _ to: String) -> AgentFilePatchEngine.PatchApplyResult {
            AgentFilePatchEngine.apply(hunks: [.init(search: from, replace: to)], to: original)
        }
        guard case .failed = patch("absent symbol", "bad") else { fatalError("Missing anchor accepted") }
        precondition(patch(original, "return 42") == .applied("return 42"))
        print("Repeated read feedback UTF-8 bytes: \(body.utf8.count * 2) -> \(body.utf8.count + repeated.utf8.count)")
    }
}
