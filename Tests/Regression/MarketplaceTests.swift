import Foundation

extension CoreRegressionTests {
    static func testEcosystemMarketplaceCore() {
        // 0. Shared strict public HTTPS SSRF validator
        precondition(ecosystemIsSafePublicHTTPSURL("https://gateway.example.com/v1"))
        precondition(ecosystemIsSafePublicHTTPSURL("https://api.example.com:8443/v1/models"))
        precondition(ecosystemIsSafePublicHTTPSURL("https://1.1.1.1/v1"))
        precondition(ecosystemIsSafePublicHTTPSURL("https://xn--bcher-kva.xn--p1ai/api"))

        let blockedURLs: [String] = [
            "http://gateway.example.com/v1",
            "https://127.0.0.1/v1",
            "https://127.0.0.0x1/v1",
            "https://0177.0.0.1/v1",
            "https://127.1/v1",
            "https://169.254.169.254/latest/meta-data",
            "https://169.254.43518/latest",
            "https://10.0.0.5/v1",
            "https://100.64.0.1/v1",
            "https://172.16.0.1/v1",
            "https://192.0.0.1/v1",
            "https://192.0.2.1/v1",
            "https://192.168.1.10/v1",
            "https://198.18.0.1/v1",
            "https://198.51.100.1/v1",
            "https://203.0.113.1/v1",
            "https://0.0.0.0/v1",
            "https://224.0.0.1/v1",
            "https://[::1]/v1",
            "https://[0:0:0:0:0:ffff:169.254.169.254]/v1",
            "https://localhost/v1",
            "https://foo.localhost/v1",
            "https://box.local/v1",
            "https://svc.internal/v1",
            "https://user:pass@gateway.example.com/v1",
            "https://@gateway.example.com/v1",
            "https://gateway.example.com/v1\nX-Evil: 1",
            "https://gateway.example.com/v1 with space",
            "https://gateway.example.com\\v1"
        ]
        for bad in blockedURLs {
            precondition(!ecosystemIsSafePublicHTTPSURL(bad), "SSRF URL should be rejected: \(bad)")
            precondition(!AIGatewayConnectorCore.isSafePublicHTTPSURL(bad), "Gateway SSRF URL should be rejected: \(bad)")
        }

        // 1. #39 3012 AI Gateway Connector
        let gwConfig = AIGatewayConfig(
            displayName: "My Gateway",
            baseURLString: "https://gw.example.com",
            defaultModel: "gpt-4o-mini",
            organizationID: "org-3012"
        )
        let gwData = try? JSONEncoder().encode(gwConfig)
        precondition(gwData != nil)
        let decodedGW = gwData.flatMap { try? JSONDecoder().decode(AIGatewayConfig.self, from: $0) }
        precondition(decodedGW == gwConfig)

        precondition(AIGatewayConnectorCore.normalizeBaseURL("https://gw.example.com///") == "https://gw.example.com")
        precondition(AIGatewayConnectorCore.normalizeBaseURL("https://gw.example.com/v1/chat/completions/") == "https://gw.example.com")
        precondition(AIGatewayConnectorCore.normalizeBaseURL("https://gw.example.com/v1/") == "https://gw.example.com/v1")
        precondition(AIGatewayConnectorCore.normalizeBaseURL("https://gw.example.com?foo=bar") == nil)
        precondition(AIGatewayConnectorCore.normalizeBaseURL("http://gw.example.com") == nil)

        precondition(AIGatewayConnectorCore.chatCompletionsURL(fromBaseURL: "https://gw.example.com") == "https://gw.example.com/v1/chat/completions")
        precondition(AIGatewayConnectorCore.chatCompletionsURL(fromBaseURL: "https://gw.example.com/v1/") == "https://gw.example.com/v1/chat/completions")
        precondition(AIGatewayConnectorCore.openAICompatibleBaseURL(fromBaseURL: "https://gw.example.com") == "https://gw.example.com/v1")
        precondition(AIGatewayConnectorCore.openAICompatibleBaseURL(fromBaseURL: "https://gw.example.com/v1") == "https://gw.example.com/v1")

        let quotaReq = AIGatewayConnectorCore.buildQuotaRequest(baseURL: "https://gw.example.com", bearerToken: "tok_abc_123")
        precondition(quotaReq?.urlString == "https://gw.example.com/v1/quota")
        precondition(quotaReq?.headers["Authorization"] == "Bearer tok_abc_123")
        precondition(AIGatewayConnectorCore.buildQuotaRequest(baseURL: "https://gw.example.com", bearerToken: "") == nil)
        precondition(AIGatewayConnectorCore.buildQuotaRequest(baseURL: "https://gw.example.com", bearerToken: "bad\ntoken") == nil)
        precondition(AIGatewayConnectorCore.buildQuotaRequest(baseURL: "https://127.0.0.1", bearerToken: "tok_abc_123") == nil)

        let modelsReq = AIGatewayConnectorCore.buildModelsRequest(baseURL: "https://gw.example.com/v1", bearerToken: "tok_abc_123")
        precondition(modelsReq?.urlString == "https://gw.example.com/v1/models")

        let validQuotaJSON = Data(#"{"plan_name":"Pro Open-Core","used_credits":25.5,"total_credits":100.0,"used_tokens_today":42000,"reset_at":"2026-06-01T00:00:00Z","available_models":["gpt-4o","claude-sonnet-4"]}"#.utf8)
        let parsedQuota = AIGatewayConnectorCore.parseQuotaSnapshot(validQuotaJSON)
        precondition(parsedQuota != nil)
        precondition(parsedQuota?.planName == "Pro Open-Core")
        precondition(abs((parsedQuota?.remainingCredits ?? 0) - 74.5) < 0.001)
        precondition(abs((parsedQuota?.usagePercent ?? 0) - 25.5) < 0.001)
        precondition(parsedQuota?.usedTokensToday == 42000)
        precondition(parsedQuota?.availableModels == ["gpt-4o", "claude-sonnet-4"])

        // Clamp usagePercent 0...100 and reject JSON booleans
        let overQuotaJSON = Data(#"{"used_credits":150,"total_credits":100,"usage_percent":185.0}"#.utf8)
        precondition(AIGatewayConnectorCore.parseQuotaSnapshot(overQuotaJSON)?.usagePercent == 100.0)
        let boolQuotaJSON = Data(#"{"used_credits":true,"total_credits":100}"#.utf8)
        precondition(AIGatewayConnectorCore.parseQuotaSnapshot(boolQuotaJSON) == nil)
        let boolTokensJSON = Data(#"{"used_credits":10,"total_credits":100,"used_tokens_today":false}"#.utf8)
        precondition(AIGatewayConnectorCore.parseQuotaSnapshot(boolTokensJSON) == nil)
        precondition(AIGatewayConnectorCore.parseQuotaSnapshot(Data("{}".utf8)) == nil)

        let modelsJSON = Data(#"{"data":[{"id":"gpt-4o"},{"id":"deepseek-r1"},{"id":"gpt-4o"},{"id":""}]}"#.utf8)
        precondition(AIGatewayConnectorCore.parseModelsList(modelsJSON) == ["gpt-4o", "deepseek-r1"])

        // 2. #40 Instant Cloud Linux Sandbox Connector
        precondition(CloudSandboxConnectorCore.isValidSandboxID("sbx_dev-01"))
        precondition(!CloudSandboxConnectorCore.isValidSandboxID(""))
        precondition(!CloudSandboxConnectorCore.isValidSandboxID("-leading"))
        precondition(!CloudSandboxConnectorCore.isValidSandboxID("a..b"))
        precondition(!CloudSandboxConnectorCore.isValidSandboxID("sbx/evil"))
        precondition(!CloudSandboxConnectorCore.isValidSandboxID(String(repeating: "a", count: 97)))

        precondition(CloudSandboxConnectorCore.isValidRegion("us-east-1"))
        precondition(CloudSandboxConnectorCore.isValidRegion("sg"))
        precondition(!CloudSandboxConnectorCore.isValidRegion("a"))
        precondition(!CloudSandboxConnectorCore.isValidRegion("-us"))
        precondition(!CloudSandboxConnectorCore.isValidRegion("us-"))
        precondition(!CloudSandboxConnectorCore.isValidRegion("US-EAST"))

        precondition(CloudSandboxConnectorCore.buildEndpointURL(baseURL: "https://broker.example.com/", pathSuffix: "/v1/sandboxes") == "https://broker.example.com/v1/sandboxes")
        precondition(CloudSandboxConnectorCore.buildEndpointURL(baseURL: "https://broker.example.com", pathSuffix: "/v1/../admin") == nil)
        precondition(CloudSandboxConnectorCore.buildEndpointURL(baseURL: "https://127.0.0.1", pathSuffix: "/v1/sandboxes") == nil)
        precondition(CloudSandboxConnectorCore.buildEndpointURL(baseURL: "https://broker.example.com", pathSuffix: "//evil.com") == nil)

        let provDataLow = CloudSandboxConnectorCore.buildProvisionPayload(template: .pythonAI, region: "eu-west", ttlMinutes: 3)
        precondition(provDataLow != nil)
        let provDictLow = provDataLow.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        precondition(provDictLow?["template"] as? String == "python-ai")
        precondition(provDictLow?["ttl_minutes"] as? Int == 15)

        let provDataHigh = CloudSandboxConnectorCore.buildProvisionPayload(template: .cppRust, region: "us-east", ttlMinutes: 999)
        let provDictHigh = provDataHigh.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        precondition(provDictHigh?["ttl_minutes"] as? Int == 240)
        precondition(CloudSandboxConnectorCore.buildProvisionPayload(template: .ubuntuFull, region: "bad_region!", ttlMinutes: 60) == nil)

        let execData = CloudSandboxConnectorCore.buildExecPayload(command: "python3 --version", timeoutSeconds: 500)
        let execDict = execData.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        precondition(execDict?["timeout_seconds"] as? Int == 120)
        precondition(CloudSandboxConnectorCore.buildExecPayload(command: "   ", timeoutSeconds: 30) == nil)
        precondition(CloudSandboxConnectorCore.buildExecPayload(command: "echo \0 hi", timeoutSeconds: 30) == nil)
        precondition(CloudSandboxConnectorCore.buildExecPayload(command: String(repeating: "x", count: 8193), timeoutSeconds: 30) == nil)

        let sandboxGoodJSON = Data(#"{"id":"sbx_01","template":"node-ts","status":"running","region":"us-east","ssh_host":"ssh.sandbox.example.com","ssh_port":2222,"ssh_user":"dev","preview_url":"https://preview-01.example.com","expires_at":"2026-06-01T12:00:00Z","cpu_cores":4,"memory_mb":4096}"#.utf8)
        let parsedSbx = CloudSandboxConnectorCore.parseSandboxSession(sandboxGoodJSON)
        precondition(parsedSbx?.id == "sbx_01" && parsedSbx?.template == .nodeTS && parsedSbx?.sshPort == 2222)
        precondition(parsedSbx?.previewURL == "https://preview-01.example.com")
        precondition(parsedSbx.flatMap { CloudSandboxConnectorCore.safeSSHCommand(for: $0) } == "ssh -p 2222 -- dev@ssh.sandbox.example.com")

        // C1 regression: SSH username, host & safeSSHCommand validation (rejects options/shell/private IPs)
        precondition(CloudSandboxConnectorCore.isValidSSHUsername("dev_01.user-a"))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername(""))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername("-oProxyCommand=id"))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername(".hidden"))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername("user;id"))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername("user|cat"))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername("$(whoami)"))
        precondition(!CloudSandboxConnectorCore.isValidSSHUsername("`id`"))

        precondition(CloudSandboxConnectorCore.isValidSSHHost("ssh.sandbox.example.com"))
        precondition(CloudSandboxConnectorCore.isValidSSHHost("1.1.1.1"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("-oProxyCommand=id"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("--"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("host;rm"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("host|id"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("$(id).example.com"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("`id`.example.com"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("127.0.0.1"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("198.18.0.1"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("192.0.2.1"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("SSH.EXAMPLE.COM"))
        precondition(!CloudSandboxConnectorCore.isValidSSHHost("[::1]"))

        let hostileSSHHostJSON = Data(#"{"id":"sbx_evil1","ssh_host":"-oProxyCommand=id","ssh_port":22,"ssh_user":"dev"}"#.utf8)
        precondition(CloudSandboxConnectorCore.parseSandboxSession(hostileSSHHostJSON) == nil)
        let hostileSSHUserJSON = Data(#"{"id":"sbx_evil2","ssh_host":"ssh.example.com","ssh_port":22,"ssh_user":"-oProxyCommand=id"}"#.utf8)
        precondition(CloudSandboxConnectorCore.parseSandboxSession(hostileSSHUserJSON) == nil)
        let loopbackSSHJSON = Data(#"{"id":"sbx_evil3","ssh_host":"127.0.0.1","ssh_port":22,"ssh_user":"dev"}"#.utf8)
        precondition(CloudSandboxConnectorCore.parseSandboxSession(loopbackSSHJSON) == nil)
        let hostileSession = CloudSandboxSession(
            id: "sbx_raw", template: .ubuntuFull, status: "running", region: "us-east",
            sshHost: "ssh.example.com;id", sshPort: 22, sshUser: "dev",
            previewURL: nil, expiresAtISO8601: nil, cpuCores: 2, memoryMB: 2048
        )
        precondition(CloudSandboxConnectorCore.safeSSHCommand(for: hostileSession) == nil)

        // Unsafe preview URL is stripped; invalid port or JSON bool port rejects session
        let sandboxUnsafePreviewJSON = Data(#"{"id":"sbx_02","template":"ubuntu-full","status":"running","region":"us-east","ssh_host":"ssh.example.com","ssh_port":22,"ssh_user":"dev","preview_url":"http://127.0.0.1:8080"}"#.utf8)
        let parsedUnsafePreview = CloudSandboxConnectorCore.parseSandboxSession(sandboxUnsafePreviewJSON)
        precondition(parsedUnsafePreview != nil && parsedUnsafePreview?.previewURL == nil)

        let sandboxBadPortJSON = Data(#"{"id":"sbx_03","ssh_host":"ssh.example.com","ssh_port":70000}"#.utf8)
        precondition(CloudSandboxConnectorCore.parseSandboxSession(sandboxBadPortJSON) == nil)
        let sandboxBoolPortJSON = Data(#"{"id":"sbx_04","ssh_host":"ssh.example.com","ssh_port":true}"#.utf8)
        precondition(CloudSandboxConnectorCore.parseSandboxSession(sandboxBoolPortJSON) == nil)

        // I4 regression: strict sandbox list distinguishes empty valid JSON from captive portal / malformed responses
        let sandboxListJSON = Data(#"{"sandboxes":[{"id":"sbx_a","ssh_host":"a.example.com","ssh_port":22},{"id":"sbx_a","ssh_host":"dup.example.com","ssh_port":22},{"id":"../bad","ssh_host":"bad.example.com","ssh_port":22},{"id":"sbx_b","ssh_host":"b.example.com","ssh_port":2222}]}"#.utf8)
        let parsedListStrict = CloudSandboxConnectorCore.parseSandboxListStrict(sandboxListJSON)
        precondition(parsedListStrict != nil && parsedListStrict?.count == 2 && parsedListStrict?[0].id == "sbx_a" && parsedListStrict?[1].id == "sbx_b")
        precondition(CloudSandboxConnectorCore.parseSandboxList(sandboxListJSON).count == 2)
        precondition(CloudSandboxConnectorCore.parseSandboxListStrict(Data(#"{"sandboxes":[]}"#.utf8)) == [])
        precondition(CloudSandboxConnectorCore.parseSandboxListStrict(Data("<html>Captive Portal</html>".utf8)) == nil)
        precondition(CloudSandboxConnectorCore.parseSandboxListStrict(Data("{}".utf8)) == nil)
        precondition(CloudSandboxConnectorCore.parseSandboxListStrict(Data(#"{"sandboxes":"not-array"}"#.utf8)) == nil)
        precondition(CloudSandboxConnectorCore.parseSandboxListStrict(Data()) == nil)

        let execResultJSON = Data(#"{"exit_code":0,"stdout":"Python 3.12.4\n","stderr":"","duration_ms":84}"#.utf8)
        let parsedExec = CloudSandboxConnectorCore.parseExecResult(execResultJSON)
        precondition(parsedExec?.exitCode == 0 && parsedExec?.durationMs == 84 && parsedExec?.stdout.contains("3.12.4") == true)
        precondition(CloudSandboxConnectorCore.parseExecResult(Data(#"{"exit_code":true,"stdout":"bad"}"#.utf8)) == nil)

        // 3. #41 Community Themes, Skills & Templates Marketplace
        let builtIn = CommunityMarketplaceCore.builtInCatalog
        precondition(builtIn.count == 12)
        precondition(builtIn.filter { $0.kind == .theme }.count == 4)
        precondition(builtIn.filter { $0.kind == .skill }.count == 4)
        precondition(builtIn.filter { $0.kind == .template }.count == 4)
        for item in builtIn {
            if let hp = item.homepageURL {
                precondition(ecosystemIsSafePublicHTTPSURL(hp))
            }
            switch item.kind {
            case .theme:
                precondition(item.accentHex != nil && CommunityMarketplaceCore.isValidHexColor(item.accentHex ?? ""))
            case .skill:
                precondition(CommunityMarketplaceCore.safeSkillRelativePath(for: item)?.hasPrefix(".3012/skills/") == true)
                precondition(!(item.skillMarkdown ?? "").isEmpty)
            case .template:
                let installFiles = CommunityMarketplaceCore.safeTemplateInstallFiles(for: item, folderName: "MyStarter")
                precondition(installFiles != nil && !(installFiles?.isEmpty ?? true))
            }
        }

        precondition(CommunityMarketplaceCore.isValidHexColor("#10B981"))
        precondition(!CommunityMarketplaceCore.isValidHexColor("#FFF"))
        precondition(!CommunityMarketplaceCore.isValidHexColor("10B981"))
        precondition(!CommunityMarketplaceCore.isValidHexColor("#ZZZZZZ"))

        precondition(CommunityMarketplaceCore.isAllowedInstallRelativePath("src/app.py"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath("../escape.py"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".git/config"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".ssh/id_rsa"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".aws/credentials"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".3012/skills/x.md"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".3012meta/agent.json"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".ExternalMirror/a.txt"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath(".env"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath("sub/.env.local"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath("certs/key.p12"))
        precondition(!CommunityMarketplaceCore.isAllowedInstallRelativePath("bad\npath.txt"))

        // Remote catalog JSON parsing, SecretGuard/path-traversal filtering & duplicate ID disambiguation
        let remoteJSON = Data(#"""
        {
          "items": [
            {
              "id": "dup-theme",
              "kind": "theme",
              "name": "Nord Mint",
              "author": "Alice",
              "version": "1.0.0",
              "summary": "Cool mint accent",
              "accentHex": "#14b8a6",
              "homepageURL": "https://example.com/nord-mint"
            },
            {
              "id": "dup-theme",
              "kind": "theme",
              "name": "Nord Mint Fork",
              "author": "Bob",
              "version": "1.1.0",
              "summary": "Duplicate ID test",
              "accentHex": "#22d3ee",
              "homepageURL": "http://127.0.0.1/evil"
            },
            {
              "id": "bad-hex-theme",
              "kind": "theme",
              "name": "Broken",
              "summary": "Invalid hex rejected",
              "accentHex": "not-a-hex"
            },
            {
              "id": "mixed-template",
              "kind": "template",
              "name": "Mixed Safety Starter",
              "summary": "Filters unsafe files",
              "templateFiles": [
                {"relativePath": "index.html", "content": "<h1>Safe</h1>"},
                {"relativePath": "../outside.sh", "content": "rm -rf /"},
                {"relativePath": ".env.production", "content": "SECRET=1"},
                {"relativePath": ".git/hooks/pre-commit", "content": "evil"},
                {"relativePath": "secrets.p12", "content": "cert"}
              ]
            }
          ]
        }
        """#.utf8)
        let remoteParsed = CommunityMarketplaceCore.parseRemoteCatalogJSON(remoteJSON)
        precondition(remoteParsed != nil && remoteParsed?.count == 3)
        precondition(remoteParsed?[0].id == "dup-theme" && remoteParsed?[0].accentHex == "#14B8A6" && remoteParsed?[0].homepageURL == "https://example.com/nord-mint")
        precondition(remoteParsed?[1].id == "dup-theme-2" && remoteParsed?[1].homepageURL == nil)
        precondition(remoteParsed?[2].id == "mixed-template" && remoteParsed?[2].templateFiles.count == 1 && remoteParsed?[2].templateFiles[0].relativePath == "index.html")

        // Oversized remote catalog JSON rejected
        let oversizedData = Data(repeating: 0x20, count: CommunityMarketplaceCore.maxCatalogJSONBytes + 1)
        precondition(CommunityMarketplaceCore.parseRemoteCatalogJSON(oversizedData) == nil)

        // Filter catalog & template folder validation + case-insensitive collision rejection
        precondition(CommunityMarketplaceCore.filterCatalog(builtIn, kind: .template, query: "fastapi").count == 1)
        precondition(CommunityMarketplaceCore.filterCatalog(builtIn, kind: nil, query: "swift").count >= 1)

        let collidingTemplate = MarketplaceCatalogItem(
            id: "collide",
            kind: .template,
            name: "Collide",
            author: "Test",
            version: "1.0.0",
            summary: "Case collision",
            templateFiles: [
                MarketplaceTemplateFile(relativePath: "README.md", content: "A"),
                MarketplaceTemplateFile(relativePath: "readme.md", content: "B")
            ]
        )
        precondition(CommunityMarketplaceCore.safeTemplateInstallFiles(for: collidingTemplate, folderName: "SafeDir") == nil)

        // I5 regression: file-vs-directory prefix collision rejected in both safeTemplateInstallFiles & parseRemoteCatalogJSON
        let fileDirCollisionTemplate = MarketplaceCatalogItem(
            id: "file-dir-collide",
            kind: .template,
            name: "FileDirCollide",
            author: "Test",
            version: "1.0.0",
            summary: "Prefix collision",
            templateFiles: [
                MarketplaceTemplateFile(relativePath: "src", content: "file content"),
                MarketplaceTemplateFile(relativePath: "SRC/app.py", content: "print(1)")
            ]
        )
        precondition(CommunityMarketplaceCore.safeTemplateInstallFiles(for: fileDirCollisionTemplate, folderName: "SafeDir") == nil)
        let remoteFileDirCollisionJSON = Data(#"""
        {
          "items": [
            {
              "id": "prefix-collide",
              "kind": "template",
              "name": "Prefix Collide",
              "summary": "Should drop colliding child",
              "templateFiles": [
                {"relativePath": "src", "content": "file"},
                {"relativePath": "SRC/app.py", "content": "print(1)"},
                {"relativePath": "README.md", "content": "ok"}
              ]
            },
            {
              "id": "!!!",
              "kind": "skill",
              "name": "Unslugifiable Skill",
              "summary": "Dropped before ID allocation",
              "skillMarkdown": "Valid text"
            }
          ]
        }
        """#.utf8)
        let parsedCollisionCatalog = CommunityMarketplaceCore.parseRemoteCatalogJSON(remoteFileDirCollisionJSON)
        precondition(parsedCollisionCatalog?.count == 1)
        precondition(parsedCollisionCatalog?[0].templateFiles.map(\.relativePath) == ["src", "README.md"])

        // M10 regression: skillMarkdown > maxSkillMarkdownBytes (64 KiB) rejected
        let oversizedSkillText = String(repeating: "a", count: CommunityMarketplaceCore.maxSkillMarkdownBytes + 1)
        let oversizedSkillJSON = try? JSONSerialization.data(withJSONObject: [
            "items": [[
                "id": "huge-skill",
                "kind": "skill",
                "name": "Huge Skill",
                "summary": "Exceeds 64 KiB",
                "skillMarkdown": oversizedSkillText
            ]]
        ])
        precondition(oversizedSkillJSON != nil)
        precondition(CommunityMarketplaceCore.parseRemoteCatalogJSON(oversizedSkillJSON ?? Data())?.isEmpty == true)
        if let sampleTemplate = builtIn.first(where: { $0.kind == .template }) {
            precondition(CommunityMarketplaceCore.safeTemplateInstallFiles(for: sampleTemplate, folderName: ".hidden") == nil)
            precondition(CommunityMarketplaceCore.safeTemplateInstallFiles(for: sampleTemplate, folderName: "-dash") == nil)
            precondition(CommunityMarketplaceCore.safeTemplateInstallFiles(for: sampleTemplate, folderName: "../escape") == nil)
            precondition(CommunityMarketplaceCore.safeTemplateInstallFiles(for: sampleTemplate, folderName: "a/b") == nil)
        } else {
            fatalError("Built-in catalog missing templates")
        }

        // 4. #42 Project Showcase Card & Changelog Generator
        precondition(ShowcaseCardCore.isAllowedShowcaseRelativePath("Sources/App.swift"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".git/HEAD"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".ssh/id_ed25519"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".aws/credentials"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".3012/skills/a.md"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".3012meta/mem.json"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".ExternalMirror/x.txt"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".env.local"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath("node_modules/pkg/index.js"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".build/debug/app"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath("DerivedData/x.swift"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath("Pods/Lib/a.swift"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath("target/debug/main.rs"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath(".venv/lib/site.py"))
        precondition(!ShowcaseCardCore.isAllowedShowcaseRelativePath("venv/bin/activate"))

        // Int.max saturation & case-insensitive language merging
        let overflowStats = ShowcaseCardCore.analyzeWorkspaceFiles([
            ("Sources/A.swift", Int.max),
            ("Sources/B.SWIFT", 120),
            ("Tests/AppTests.swift", 50),
            ("node_modules/ignored.js", 9999),
            (".env", 10)
        ], projectName: "App3012")
        precondition(overflowStats.totalFiles == 3)
        precondition(overflowStats.totalLines == Int.max)
        precondition(overflowStats.languages.count == 1)
        precondition(overflowStats.languages[0].id == "swift" && overflowStats.languages[0].language == "Swift")
        precondition(overflowStats.languages[0].fileCount == 3 && overflowStats.languages[0].lineCount == Int.max)
        precondition(overflowStats.topLevelEntries == ["Sources", "Tests"])
        precondition(overflowStats.highlights.contains(where: { $0.contains("test suite") }))

        // C2 regression: 64-bit Int.max renders intact (no 32-bit %d truncation to -1)
        let overflowReadmeMD = ShowcaseCardCore.generateMarkdown(
            stats: overflowStats,
            style: .githubReadme,
            versionTag: "v1.0.0",
            tagline: "Saturation test",
            mermaidDiagram: ""
        )
        precondition(overflowReadmeMD.contains("\(Int.max)"))
        precondition(!overflowReadmeMD.contains("| -1 |"))

        // Mermaid sanitization & node bounding (I9 regression: strips \, \u{0085}, \u{2028}, \u{2029})
        let sanitizedSpecial = ShowcaseCardCore.sanitizeMermaidLabel("Dir\\Sub\u{0085}A\u{2028}B\u{2029}C")
        precondition(!sanitizedSpecial.contains("\\"))
        precondition(!sanitizedSpecial.contains("\u{0085}"))
        precondition(!sanitizedSpecial.contains("\u{2028}"))
        precondition(!sanitizedSpecial.contains("\u{2029}"))
        precondition(sanitizedSpecial == "Dir Sub A B C")
        let mermaid = ShowcaseCardCore.generateMermaidArchitecture(
            projectName: "My [App] --> \"Evil\" #1; <script>\nInject",
            relativePaths: [
                "Sources/Core[1];-->.swift",
                "Tests/Unit.swift",
                ".env",
                "README.md"
            ],
            maxNodes: 10
        )
        precondition(mermaid.hasPrefix("flowchart LR\n"))
        precondition(!mermaid.contains("<script>"))
        precondition(!mermaid.contains(";"))
        precondition(!mermaid.contains("#1"))
        precondition(!mermaid.contains(".env"))
        precondition(!mermaid.contains("\"Evil\""))

        // All 4 Markdown showcase post styles
        let normalStats = ShowcaseCardCore.analyzeWorkspaceFiles([
            ("Sources/Main.swift", 400),
            ("Sources/Net.swift", 200),
            ("Web/app.ts", 300),
            ("Dockerfile", 25),
            ("README.md", 75)
        ], projectName: "3012 Demo")

        for style in ShowcasePostStyle.allCases {
            let md = ShowcaseCardCore.generateMarkdown(
                stats: normalStats,
                style: style,
                versionTag: "v2.4.0",
                tagline: "Ship fast from iPhone & iPad.",
                mermaidDiagram: mermaid
            )
            precondition(!md.isEmpty)
            precondition(md.contains("3012 Demo"))
            precondition(md.contains("v2.4.0"))
            precondition(md.contains("Ship fast from iPhone & iPad."))
        }
        let readmeMD = ShowcaseCardCore.generateMarkdown(stats: normalStats, style: .githubReadme, versionTag: "v2.4.0", tagline: "Fast IDE", mermaidDiagram: mermaid)
        precondition(readmeMD.contains("```mermaid") && readmeMD.contains("| Swift |"))
        let linkedInMD = ShowcaseCardCore.generateMarkdown(stats: normalStats, style: .linkedIn, versionTag: "v2.4.0", tagline: "Fast IDE", mermaidDiagram: mermaid)
        precondition(linkedInMD.contains("#OpenSource"))
        let xMD = ShowcaseCardCore.generateMarkdown(stats: normalStats, style: .xThread, versionTag: "v2.4.0", tagline: "Fast IDE", mermaidDiagram: mermaid)
        precondition(xMD.contains("1/") && xMD.contains("2/") && xMD.contains("4/"))
        let changelogMD = ShowcaseCardCore.generateMarkdown(stats: normalStats, style: .releaseChangelog, versionTag: "v2.4.0", tagline: "Fast IDE", mermaidDiagram: mermaid)
        precondition(changelogMD.contains("## [v2.4.0]"))
    }
}
