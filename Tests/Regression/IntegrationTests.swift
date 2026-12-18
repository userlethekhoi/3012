import Foundation

extension CoreRegressionTests {
    static func testGitMergeConflictCore() {
        // 1. Standard 2-way conflict with LF line endings
        let twoWay = """
        header
        <<<<<<< HEAD
        let value = 1
        =======
        let value = 2
        >>>>>>> feature/new-value
        footer
        """
        precondition(GitMergeConflictCore.hasConflictMarkers(twoWay))
        var twoWayDoc = GitMergeConflictCore.parse(twoWay)
        precondition(twoWayDoc.lineEnding == "\n")
        precondition(twoWayDoc.conflicts.count == 1)
        precondition(twoWayDoc.unresolvedCount == 1)
        precondition(!twoWayDoc.isFullyResolved)

        let first = twoWayDoc.conflicts[0]
        precondition(first.startLine == 2 && first.endLine == 6)
        precondition(first.currentLabel == "HEAD")
        precondition(first.baseLabel == nil && first.baseContent == nil)
        precondition(first.incomingLabel == "feature/new-value")
        precondition(first.currentContent == "let value = 1")
        precondition(first.incomingContent == "let value = 2")

        twoWayDoc.conflicts[0].choice = .keepCurrent
        precondition(twoWayDoc.isFullyResolved)
        precondition(GitMergeConflictCore.applyResolutions(in: twoWayDoc) == "header\nlet value = 1\nfooter")

        twoWayDoc.conflicts[0].choice = .keepIncoming
        precondition(GitMergeConflictCore.applyResolutions(in: twoWayDoc) == "header\nlet value = 2\nfooter")

        twoWayDoc.conflicts[0].choice = .keepBoth
        precondition(GitMergeConflictCore.applyResolutions(in: twoWayDoc) == "header\nlet value = 1\nlet value = 2\nfooter")

        twoWayDoc.conflicts[0].choice = .custom
        twoWayDoc.conflicts[0].customResolution = "let value = 42"
        precondition(GitMergeConflictCore.applyResolutions(in: twoWayDoc) == "header\nlet value = 42\nfooter")

        // 2. diff3 (|||||||) + CRLF preservation + partial resolution + resolveAll
        let diff3CRLF = [
            "top",
            "<<<<<<< HEAD",
            "ours1",
            "||||||| base-rev",
            "ancestor1",
            "=======",
            "theirs1",
            ">>>>>>> topic",
            "middle",
            "<<<<<<< HEAD",
            "ours2",
            "=======",
            "theirs2",
            ">>>>>>> topic",
            "bottom"
        ].joined(separator: "\r\n") + "\r\n"

        precondition(GitMergeConflictCore.hasConflictMarkers(diff3CRLF))
        var diff3Doc = GitMergeConflictCore.parse(diff3CRLF)
        precondition(diff3Doc.lineEnding == "\r\n")
        precondition(diff3Doc.conflicts.count == 2)
        precondition(diff3Doc.conflicts[0].baseLabel == "base-rev")
        precondition(diff3Doc.conflicts[0].baseContent == "ancestor1")
        precondition(diff3Doc.conflicts[0].currentContent == "ours1")
        precondition(diff3Doc.conflicts[0].incomingContent == "theirs1")

        // Partial resolution leaves conflict #2 markers intact and preserves CRLF everywhere
        diff3Doc.conflicts[0].choice = .keepBoth
        precondition(diff3Doc.unresolvedCount == 1 && !diff3Doc.isFullyResolved)
        let partialOutput = GitMergeConflictCore.applyResolutions(in: diff3Doc)
        let expectedPartial = [
            "top",
            "ours1",
            "theirs1",
            "middle",
            "<<<<<<< HEAD",
            "ours2",
            "=======",
            "theirs2",
            ">>>>>>> topic",
            "bottom"
        ].joined(separator: "\r\n") + "\r\n"
        precondition(partialOutput == expectedPartial)
        precondition(GitMergeConflictCore.hasConflictMarkers(partialOutput))
        precondition(!partialOutput.replacingOccurrences(of: "\r\n", with: "").contains("\n"))

        // resolveAll resolves every block cleanly
        let allIncomingDoc = GitMergeConflictCore.resolveAll(in: diff3Doc, choice: .keepIncoming)
        precondition(allIncomingDoc.unresolvedCount == 0 && allIncomingDoc.isFullyResolved)
        let allIncomingOutput = GitMergeConflictCore.applyResolutions(in: allIncomingDoc)
        precondition(allIncomingOutput == "top\r\ntheirs1\r\nmiddle\r\ntheirs2\r\nbottom\r\n")
        precondition(!GitMergeConflictCore.hasConflictMarkers(allIncomingOutput))

        // 3. Malformed / unclosed markers handled safely without corruption
        let unclosed = "line1\n<<<<<<< HEAD\nours\n=======\ntheirs_without_close\n"
        precondition(!GitMergeConflictCore.hasConflictMarkers(unclosed))
        let unclosedDoc = GitMergeConflictCore.parse(unclosed)
        precondition(unclosedDoc.conflicts.isEmpty)
        precondition(GitMergeConflictCore.applyResolutions(in: unclosedDoc) == unclosed)

        let nestedMalformed = "<<<<<<< abandoned\norphan\n<<<<<<< real\nleft\n=======\nright\n>>>>>>> done\n"
        var nestedDoc = GitMergeConflictCore.parse(nestedMalformed)
        precondition(nestedDoc.conflicts.count == 1)
        precondition(nestedDoc.conflicts[0].currentLabel == "real")
        nestedDoc.conflicts[0].choice = .keepCurrent
        precondition(GitMergeConflictCore.applyResolutions(in: nestedDoc) == "<<<<<<< abandoned\norphan\nleft\n")

        precondition(!GitMergeConflictCore.hasConflictMarkers(""))
        precondition(!GitMergeConflictCore.hasConflictMarkers("plain code\nno conflicts\n"))
    }

    static func testMCPClientCore() throws {
        // 1. Strict SSRF blocklist + valid public HTTPS checks
        let blockedEndpoints = [
            "https://[::ffff:127.0.0.1]/mcp",
            "https://localhost./mcp",
            "https://api.localhost/mcp",
            "https://metadata.google.internal/mcp",
            "https://100.64.0.1/mcp",
            "https://0177.0.0.1/mcp",
            "http://mcp.example.com/rpc",
            "https://127.0.0.1/mcp",
            "https://169.254.169.254/latest/meta-data",
            "https://10.0.0.5/mcp",
            "https://192.168.1.10/mcp",
            "https://[::1]/mcp",
            "https://user:pass@mcp.example.com/rpc",
            "https://0x7f.0.0.1/mcp",
            "https://mcp.example.com:99999/rpc"
        ]
        for bad in blockedEndpoints {
            precondition(!MCPClientCore.isSafePublicHTTPSURL(bad), "Expected SSRF endpoint to be blocked: \(bad)")
        }

        let allowedEndpoints = [
            "https://mcp.example.com/v1/rpc",
            "https://api.githubcopilot.com/mcp/",
            "https://mcp.public-host.io:8443/sse"
        ]
        for good in allowedEndpoints {
            precondition(MCPClientCore.isSafePublicHTTPSURL(good), "Expected valid HTTPS endpoint to be allowed: \(good)")
        }

        // 2. JSON-RPC request builders (initialize / tools/list / tools/call)
        guard let initData = MCPClientCore.buildInitializeRequest(id: 1),
              let initObj = try JSONSerialization.jsonObject(with: initData) as? [String: Any],
              let initParams = initObj["params"] as? [String: Any] else {
            fatalError("Failed to build initialize request")
        }
        precondition((initObj["jsonrpc"] as? String) == "2.0")
        precondition((initObj["id"] as? Int) == 1)
        precondition((initObj["method"] as? String) == "initialize")
        precondition((initParams["protocolVersion"] as? String) == "2024-11-05")

        guard let listData = MCPClientCore.buildListToolsRequest(id: 2),
              let listObj = try JSONSerialization.jsonObject(with: listData) as? [String: Any] else {
            fatalError("Failed to build tools/list request")
        }
        precondition((listObj["method"] as? String) == "tools/list")
        precondition((listObj["id"] as? Int) == 2)

        guard let callData = MCPClientCore.buildCallToolRequest(id: 3, toolName: "search_docs", arguments: ["query": "swift"]),
              let callObj = try JSONSerialization.jsonObject(with: callData) as? [String: Any],
              let callParams = callObj["params"] as? [String: Any],
              let callArgs = callParams["arguments"] as? [String: Any] else {
            fatalError("Failed to build tools/call request")
        }
        precondition((callObj["method"] as? String) == "tools/call")
        precondition((callParams["name"] as? String) == "search_docs")
        precondition((callArgs["query"] as? String) == "swift")
        precondition(MCPClientCore.buildCallToolRequest(id: 4, toolName: "   ", arguments: [:]) == nil)

        // 3. tools/list parsing + default readOnlyHint == false + qualifiedName sanitization & <= 64 char cap
        let server = MCPServerConfig(
            name: "My Super!! Long__MCP Server Name (Prod-2026)",
            endpointURL: "https://mcp.example.com/v1/rpc"
        )
        precondition(server.slug.count <= 24 && !server.slug.contains("__"))

        let listJSON = Data("""
        {
          "jsonrpc": "2.0",
          "id": 2,
          "result": {
            "tools": [
              {
                "name": "mutate/resource:with.very.long.identifier.exceeding.sixty.four.chars.total.limit",
                "description": "Mutating tool without annotations"
              },
              {
                "name": "read_docs",
                "description": "Read documentation",
                "annotations": { "readOnlyHint": true, "destructiveHint": false }
              },
              {
                "name": "spoof_int_bool",
                "description": "Non-bool integer hint must default false",
                "annotations": { "readOnlyHint": 1 }
              }
            ]
          }
        }
        """.utf8)
        let parsedTools = try MCPClientCore.parseToolsListResponse(listJSON, server: server, contentType: "application/json")
        precondition(parsedTools.count == 3)
        precondition(!parsedTools[0].readOnlyHint && parsedTools[0].destructiveHint)
        precondition(parsedTools[1].readOnlyHint && !parsedTools[1].destructiveHint)
        precondition(!parsedTools[2].readOnlyHint)

        let longQualified = parsedTools[0].qualifiedName
        precondition(longQualified.count <= 64)
        precondition(longQualified.hasPrefix("mcp__\(server.slug)__"))
        precondition(longQualified.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) || (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122) || s.value == 95 || s.value == 45
        })
        guard let splitQualified = MCPClientCore.parseQualifiedToolName(longQualified) else {
            fatalError("Expected valid qualified tool name parse")
        }
        precondition(splitQualified.serverSlug == server.slug)
        precondition(!splitQualified.toolName.isEmpty)
        precondition(MCPClientCore.parseQualifiedToolName("invalid_tool") == nil)
        precondition(MCPClientCore.parseQualifiedToolName("mcp__only_server") == nil)
        precondition(MCPClientCore.parseQualifiedToolName("mcp__bad slug__tool") == nil)

        // 4. SSE text/event-stream extraction for tools/list and tools/call
        let sseToolsPayload = Data("""
        event: message
        data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}

        event: message
        data: {"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"list_issues","description":"List issues","annotations":{"readOnlyHint":true,"destructiveHint":false}}]}}

        data: [DONE]
        """.utf8)
        let sseTools = try MCPClientCore.parseToolsListResponse(sseToolsPayload, server: server, contentType: "text/event-stream; charset=utf-8")
        precondition(sseTools.count == 1 && sseTools[0].name == "list_issues" && sseTools[0].readOnlyHint)

        let sseCallPayload = Data("""
        event: message
        data: {"jsonrpc":"2.0","id":3,"result":{"isError":false,"content":[{"type":"text","text":"Issue #42 open"}]}}
        """.utf8)
        let callRes = try MCPClientCore.parseToolCallResponse(sseCallPayload, contentType: "text/event-stream")
        precondition(!callRes.isError && callRes.contentText == "Issue #42 open")

        let rpcErrPayload = Data(#"{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Method not found"}}"#.utf8)
        let errRes = try MCPClientCore.parseToolCallResponse(rpcErrPayload, contentType: "application/json")
        precondition(errRes.isError && errRes.contentText == "Method not found")
    }

    static func testHTTPCollectionCore() {
        let source = """
        @baseUrl = https://api.example.com
        @apiVer = v2
        @wsEndpoint = wss://stream.example.com/events

        ### Fetch Profile
        GET {{baseUrl}}/{{apiVer}}/profile HTTP/1.1
        Authorization: Bearer {{secret:API_TOKEN}}
        X-Trace-ID: trace-123

        ### Viewer GraphQL
        POST {{baseUrl}}/graphql
        Content-Type: application/json
        X-Request-Type: GraphQL
        X-Api-Key: {{secret:GQL_SECRET}}

        {"query":"{ viewer { login } }"}

        ### Live WebSocket
        WS {{wsEndpoint}}
        Authorization: Bearer {{secret:API_TOKEN}}

        {"op":"subscribe"}

        ### Direct WSS
        wss://echo.example.com/ws
        """

        let doc = HTTPCollectionCore.parse(source)
        precondition(doc.variables["baseUrl"] == "https://api.example.com")
        precondition(doc.variables["apiVer"] == "v2")
        precondition(doc.requests.count == 4)

        let req0 = doc.requests[0]
        precondition(req0.name == "Fetch Profile" && req0.method == "GET" && req0.kind == .rest)
        precondition(req0.headers.count == 2)
        precondition(req0.headers[0].value == "Bearer {{secret:API_TOKEN}}")

        let req1 = doc.requests[1]
        precondition(req1.name == "Viewer GraphQL" && req1.kind == .graphql)
        precondition(req1.body.contains("viewer"))

        let req2 = doc.requests[2]
        precondition(req2.name == "Live WebSocket" && req2.kind == .websocket)

        let req3 = doc.requests[3]
        precondition(req3.method == "WS" && req3.kind == .websocket && req3.rawURL == "wss://echo.example.com/ws")

        // Deduplicated secret key references preserving source order
        let referencedSecrets = HTTPCollectionCore.referencedSecretKeys(in: source)
        precondition(referencedSecrets == ["API_TOKEN", "GQL_SECRET"])

        // Interpolation resolves @var + {{secret:KEY}} without mutating source template
        let template = "Bearer {{secret:API_TOKEN}} -> {{baseUrl}}/{{apiVer}}/{{UNSET_KEY}}"
        let interp = HTTPCollectionCore.interpolate(
            template,
            fileVariables: doc.variables,
            secretResolver: { key in
                key == "API_TOKEN" ? "sk-live-super-secret-999" : nil
            }
        )
        precondition(interp.resolved == "Bearer sk-live-super-secret-999 -> https://api.example.com/v2/{{UNSET_KEY}}")
        precondition(interp.missingKeys == ["UNSET_KEY"])
        precondition(req0.headers[0].value == "Bearer {{secret:API_TOKEN}}")

        // Exports with secret redaction
        let resolvedHeaders = [
            HTTPHeaderPair(key: "Authorization", value: "Bearer sk-live-super-secret-999"),
            HTTPHeaderPair(key: "X-Api-Key", value: "raw-gql-secret-777"),
            HTTPHeaderPair(key: "X-Trace-ID", value: "trace-123")
        ]
        let curlRedacted = HTTPCollectionCore.exportCurl(
            request: req1,
            resolvedURL: "https://api.example.com/graphql",
            resolvedHeaders: resolvedHeaders,
            resolvedBody: req1.body,
            redactSecrets: true
        )
        precondition(curlRedacted.contains("Bearer <REDACTED>"))
        precondition(curlRedacted.contains("X-Api-Key: <REDACTED>"))
        precondition(curlRedacted.contains("X-Trace-ID: trace-123"))
        precondition(!curlRedacted.contains("sk-live-super-secret-999"))
        precondition(!curlRedacted.contains("raw-gql-secret-777"))

        let curlUnredacted = HTTPCollectionCore.exportCurl(
            request: req1,
            resolvedURL: "https://api.example.com/graphql",
            resolvedHeaders: resolvedHeaders,
            resolvedBody: req1.body,
            redactSecrets: false
        )
        precondition(curlUnredacted.contains("sk-live-super-secret-999"))

        let fetchJS = HTTPCollectionCore.exportFetchJS(
            request: req1,
            resolvedURL: "https://api.example.com/graphql",
            resolvedHeaders: resolvedHeaders,
            resolvedBody: req1.body,
            redactSecrets: true
        )
        precondition(fetchJS.contains("await fetch(\"https://api.example.com/graphql\""))
        precondition(fetchJS.contains("Bearer <REDACTED>"))
        precondition(!fetchJS.contains("sk-live-super-secret-999"))

        let fetchWS = HTTPCollectionCore.exportFetchJS(
            request: req2,
            resolvedURL: "wss://stream.example.com/events",
            resolvedHeaders: resolvedHeaders,
            resolvedBody: req2.body,
            redactSecrets: true
        )
        precondition(fetchWS.contains("new WebSocket(\"wss://stream.example.com/events\")"))

        let swiftSnippet = HTTPCollectionCore.exportSwiftURLSession(
            request: req1,
            resolvedURL: "https://api.example.com/graphql",
            resolvedHeaders: resolvedHeaders,
            resolvedBody: req1.body,
            redactSecrets: true
        )
        precondition(swiftSnippet.contains("URLSession.shared.data(for: request)"))
        precondition(swiftSnippet.contains("Bearer <REDACTED>"))
        precondition(!swiftSnippet.contains("sk-live-super-secret-999"))

        let swiftWS = HTTPCollectionCore.exportSwiftURLSession(
            request: req2,
            resolvedURL: "wss://stream.example.com/events",
            resolvedHeaders: resolvedHeaders,
            resolvedBody: req2.body,
            redactSecrets: true
        )
        precondition(swiftWS.contains("URLSession.shared.webSocketTask(with: request)"))

        // Sensitive query params, X-Session-Id / X-Auth / X-Password headers, and explicit secretValues scrubbing
        let secretHeaders = [
            HTTPHeaderPair(key: "X-Session-Id", value: "sess-999-secret"),
            HTTPHeaderPair(key: "X-Auth", value: "auth-xyz-456"),
            HTTPHeaderPair(key: "X-Password", value: "hunter2"),
            HTTPHeaderPair(key: "X-Custom-Note", value: "contains-super-secret-body-val-here"),
            HTTPHeaderPair(key: "X-Trace-ID", value: "trace-123")
        ]
        let secretURL = "https://api.example.com/items?api_key=sk-live-123&page=2&tag=super-secret-body-val"
        let secretBody = #"{"payload":"super-secret-body-val","ok":true}"#
        let secretList = ["super-secret-body-val", "abc"]

        let curlSecretRedacted = HTTPCollectionCore.exportCurl(
            request: req1,
            resolvedURL: secretURL,
            resolvedHeaders: secretHeaders,
            resolvedBody: secretBody,
            redactSecrets: true,
            secretValues: secretList
        )
        precondition(curlSecretRedacted.contains("api_key=<REDACTED>"))
        precondition(curlSecretRedacted.contains("page=2"))
        precondition(curlSecretRedacted.contains("tag=<REDACTED>"))
        precondition(curlSecretRedacted.contains("X-Session-Id: <REDACTED>"))
        precondition(curlSecretRedacted.contains("X-Auth: <REDACTED>"))
        precondition(curlSecretRedacted.contains("X-Password: <REDACTED>"))
        precondition(curlSecretRedacted.contains("X-Custom-Note: contains-<REDACTED>-here"))
        precondition(curlSecretRedacted.contains("X-Trace-ID: trace-123"))
        precondition(curlSecretRedacted.contains(#""payload":"<REDACTED>""#))
        precondition(!curlSecretRedacted.contains("sk-live-123"))
        precondition(!curlSecretRedacted.contains("sess-999-secret"))
        precondition(!curlSecretRedacted.contains("auth-xyz-456"))
        precondition(!curlSecretRedacted.contains("hunter2"))
        precondition(!curlSecretRedacted.contains("super-secret-body-val"))

        let fetchSecretRedacted = HTTPCollectionCore.exportFetchJS(
            request: req1,
            resolvedURL: secretURL,
            resolvedHeaders: secretHeaders,
            resolvedBody: secretBody,
            redactSecrets: true,
            secretValues: secretList
        )
        precondition(fetchSecretRedacted.contains("api_key=<REDACTED>&page=2&tag=<REDACTED>"))
        precondition(fetchSecretRedacted.contains("\"X-Session-Id\": \"<REDACTED>\""))
        precondition(fetchSecretRedacted.contains("\"X-Auth\": \"<REDACTED>\""))
        precondition(!fetchSecretRedacted.contains("sk-live-123"))
        precondition(!fetchSecretRedacted.contains("super-secret-body-val"))

        let swiftSecretRedacted = HTTPCollectionCore.exportSwiftURLSession(
            request: req1,
            resolvedURL: secretURL,
            resolvedHeaders: secretHeaders,
            resolvedBody: secretBody,
            redactSecrets: true,
            secretValues: secretList
        )
        precondition(swiftSecretRedacted.contains("api_key=<REDACTED>&page=2&tag=<REDACTED>"))
        precondition(swiftSecretRedacted.contains("forHTTPHeaderField: \"X-Session-Id\""))
        precondition(swiftSecretRedacted.contains("forHTTPHeaderField: \"X-Auth\""))
        precondition(!swiftSecretRedacted.contains("sk-live-123"))
        precondition(!swiftSecretRedacted.contains("sess-999-secret"))
        precondition(!swiftSecretRedacted.contains("auth-xyz-456"))
        precondition(!swiftSecretRedacted.contains("super-secret-body-val"))

        let curlSecretRaw = HTTPCollectionCore.exportCurl(
            request: req1,
            resolvedURL: secretURL,
            resolvedHeaders: secretHeaders,
            resolvedBody: secretBody,
            redactSecrets: false,
            secretValues: secretList
        )
        precondition(curlSecretRaw.contains("api_key=sk-live-123"))
        precondition(curlSecretRaw.contains("super-secret-body-val"))
    }
}
