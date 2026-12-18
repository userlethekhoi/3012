import Foundation

extension CoreRegressionTests {
    static func testSecurityAndSyncCore() {
        // 1. #32 Pre-Commit Secret Scanner
        precondition(SecretSeverity.medium < .high && SecretSeverity.high < .critical)
        precondition(PreCommitSecretScanner.redactSecret("short123") == "[REDACTED]")
        precondition(PreCommitSecretScanner.redactSecret("1234567890") == "[REDACTED]")
        let redactedLong = PreCommitSecretScanner.redactSecret("  abcdEFGHijkl123\n\t")
        precondition(redactedLong == "abcd••••123")
        precondition(!redactedLong.contains("EFGHijkl"))

        // Dynamically constructed synthetic secret fixtures (avoids triggering static push protection)
        let awsAccess = ["AKIA", "99887766", "AABBCCDD"].joined()
        let awsSecret = ["wJalrXUtnFEMI/", "K7MDENG/bPxRfi", "CY9988776655"].joined()
        let ghPat = ["ghp", "_", String(repeating: "aB3d", count: 9)].joined()
        let ghFine = ["github_pat", "_", String(repeating: "z9Y8_", count: 6)].joined()
        let openaiProj = ["sk", "-proj-", String(repeating: "qW4r", count: 7)].joined()
        let openaiLegacy = ["sk", "-", String(repeating: "mN6p", count: 9)].joined()
        let anthropic = ["sk", "-ant-api03-", String(repeating: "kL8v", count: 7)].joined()
        let groq = ["gsk", "_", String(repeating: "tY5n", count: 6)].joined()
        let openrouter = ["sk", "-or-v1-", String(repeating: "pQ2w", count: 7)].joined()
        let googleKey = ["AIza", "SyD9x8K2mN7pQ4rT6vW1zA3bC5eF7gH9jK2"].joined()
        let stripeLive = ["sk", "_live_", String(repeating: "9zQ4", count: 6)].joined()
        let slackTok = ["xoxb", "-123456789012-987654321098-AbCdEfGhIjKlMnOp"].joined()
        let slackHook = ["https://hooks.slack", ".com/services/T12345678/B87654321/", String(repeating: "k9Lm", count: 6)].joined()
        let discordHook = ["https://discord", ".com/api/webhooks/123456789012345678/", String(repeating: "rT7yU", count: 9)].joined()
        let telegramBot = ["123456789", ":AA", String(repeating: "H8jK2", count: 7)].joined()
        let pemHeader = ["-----BEGIN ", "RSA PRIVATE KEY-----"].joined()
        let jwtVal = [
            "eyJ", "hbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.",
            "eyJ", "zdWIiOiJ1c2VyXzQyIiwicm9sZSI6ImFkbWluIn0.",
            "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        ].joined()
        let dbPass = ["SuperProdPass", "987654!"].joined()
        let dbURI = "postgres://appadmin:\(dbPass)@db.prod.internal:5432/main"
        let sendGrid = ["SG", ".", String(repeating: "a1B2", count: 5), ".", String(repeating: "c3D4", count: 5)].joined()
        let npmTok = ["npm", "_", String(repeating: "x7Z9", count: 9)].joined()
        let pypiTok = ["pypi", "-", String(repeating: "uV8w", count: 9)].joined()
        let hfTok = ["hf", "_", String(repeating: "jK4m", count: 7)].joined()
        let genericSecretVal = ["prodClientSecret", "_9f8e7d6c5b4a"].joined()

        let allSyntheticSecrets = [
            awsAccess, awsSecret, ghPat, ghFine, openaiProj, openaiLegacy, anthropic,
            groq, openrouter, googleKey, stripeLive, slackTok, slackHook, discordHook,
            telegramBot, jwtVal, dbPass, sendGrid, npmTok, pypiTok, hfTok, genericSecretVal
        ]

        let dirtySource = """
        const a1 = "\(awsAccess)";
        AWS_SECRET_ACCESS_KEY = "\(awsSecret)"
        const g1 = "\(ghPat)";
        const g2 = "\(ghFine)";
        const o1 = "\(openaiProj)";
        const o2 = "\(openaiLegacy)";
        const c1 = "\(anthropic)";
        const q1 = "\(groq)";
        const r1 = "\(openrouter)";
        const gk = "\(googleKey)";
        const st = "\(stripeLive)";
        const sl = "\(slackTok)";
        const sh = "\(slackHook)";
        const dh = "\(discordHook)";
        const tg = "\(telegramBot)";
        \(pemHeader)
        const jwt = "\(jwtVal)";
        DATABASE_URL = "\(dbURI)"
        const sg = "\(sendGrid)";
        const np = "\(npmTok)";
        const py = "\(pypiTok)";
        const hf = "\(hfTok)";
        "client_secret": "\(genericSecretVal)"
        """

        let findings = PreCommitSecretScanner.scanFile(relativePath: "Sources/Config.swift", content: dirtySource, maxFindings: 100)
        let ruleIDs = Set(findings.map(\.ruleID))
        let expectedRules: [String] = [
            "aws-access-key-id", "aws-secret-access-key", "github-token",
            "openai-api-key", "anthropic-api-key", "groq-api-key", "openrouter-api-key",
            "google-api-key", "stripe-secret-key", "slack-token", "slack-webhook",
            "discord-webhook", "telegram-bot-token", "pem-private-key", "hardcoded-jwt",
            "database-uri-credentials", "sendgrid-api-key", "npm-access-token",
            "pypi-api-token", "huggingface-token", "generic-secret-assignment"
        ]
        for expected in expectedRules {
            precondition(ruleIDs.contains(expected), "Missing expected secret rule detection: \(expected)")
        }

        // Strict non-leakage invariant: raw secrets must NEVER appear in redactedSnippet or formatted report
        let report = PreCommitSecretScanner.formatRedactedReport(findings)
        for secret in allSyntheticSecrets {
            for finding in findings {
                precondition(!finding.redactedSnippet.contains(secret), "Raw secret leaked in redactedSnippet for \(finding.ruleID)")
            }
            precondition(!report.contains(secret), "Raw secret leaked in formatted report")
        }
        precondition(findings.first?.severity == .critical)

        // C2 regression: '@' inside DB password & '?password=' query string must NEVER leak cleartext
        let atSecretPart = ["Secret", "123"].joined()
        let querySecretPart = ["Real", "Secret"].joined()
        let dbEdgeSource = """
        DB_A = "postgres://admin:pass@\(atSecretPart)@db.prod.com:5432/app"
        DB_B = "postgres://admin:pass123456@db.prod.com?password=\(querySecretPart)"
        """
        let dbEdgeFindings = PreCommitSecretScanner.scanFile(relativePath: "Sources/DBConfig.swift", content: dbEdgeSource)
        precondition(dbEdgeFindings.count == 2)
        let dbEdgeReport = PreCommitSecretScanner.formatRedactedReport(dbEdgeFindings)
        for f in dbEdgeFindings {
            precondition(!f.redactedSnippet.contains(atSecretPart), "Password after '@' leaked in DB redactedSnippet")
            precondition(!f.redactedSnippet.contains(querySecretPart), "Query secret leaked in DB redactedSnippet")
        }
        precondition(!dbEdgeReport.contains(atSecretPart) && !dbEdgeReport.contains(querySecretPart))

        // Sensitive filename detection vs safe template
        let envFindings = PreCommitSecretScanner.scanFile(relativePath: ".env.production", content: "APP_NAME=3012\n")
        precondition(envFindings.contains(where: { $0.ruleID == "sensitive-file-path" && $0.lineNumber == 0 }))
        let p12Findings = PreCommitSecretScanner.scanFile(relativePath: "certs/signing.p12", content: "")
        precondition(p12Findings.contains(where: { $0.ruleID == "sensitive-file-path" }))
        let safeExampleFindings = PreCommitSecretScanner.scanFile(relativePath: ".env.example", content: "API_KEY=\"YOUR_API_KEY_HERE\"\n")
        precondition(safeExampleFindings.isEmpty)

        // False-positive placeholder filtering
        let placeholderSource = """
        API_KEY = "YOUR_API_KEY_HERE"
        SECRET_KEY = "EXAMPLE_SECRET_123456"
        ACCESS_TOKEN = "PLACEHOLDER_TOKEN_VALUE"
        DB_PASSWORD = "CHANGEME_PASSWORD_99"
        AUTH_TOKEN = "XXXX-XXXX-XXXX-XXXX"
        CLIENT_SECRET = "****-****-****-****"
        SIGNING_SECRET = "<INSERT_REAL_SECRET>"
        const k = process.env.API_KEY;
        const envRef = "process.env.SECRET_KEY";
        DATABASE_URL = "postgres://user:changeme@localhost:5432/dev"
        """
        let fpFindings = PreCommitSecretScanner.scanFile(relativePath: "Sources/Defaults.swift", content: placeholderSource)
        precondition(fpFindings.isEmpty, "Placeholder values triggered false positives: \(fpFindings)")

        // Multi-file scan + bounding + empty report
        let multiFindings = PreCommitSecretScanner.scanFiles([
            ("b.swift", "const t = \"\(ghPat)\""),
            ("a.swift", "const k = \"\(awsAccess)\""),
            (".env", "PORT=8080")
        ], maxFindings: 2)
        precondition(multiFindings.count == 2)
        precondition(PreCommitSecretScanner.formatRedactedReport([]).contains("No secrets detected"))

        // 2. #33 OSV.dev Dependency CVE Auditor
        precondition(
            VulnerabilitySeverity.unknown < .low
                && VulnerabilitySeverity.low < .medium
                && VulnerabilitySeverity.medium < .high
                && VulnerabilitySeverity.high < .critical
        )

        let pkgJSON = """
        {
          "dependencies": {
            "lodash": "^4.17.20",
            "express": "~4.18.2",
            "axios": ">= 1.6.0 <2.0.0",
            "local-pkg": "workspace:*",
            "file-pkg": "file:../local",
            "link-pkg": "link:./foo",
            "git-pkg": "git+https://github.com/org/repo.git",
            "url-pkg": "https://example.com/pkg.tgz",
            "wild-pkg": "*",
            "latest-pkg": "latest",
            "next-pkg": "next"
          },
          "devDependencies": {
            "typescript": "=5.3.3"
          },
          "optionalDependencies": {
            "fsevents": "^2.3.3"
          }
        }
        """
        let npmDeps = DependencyAuditCore.parsePackageJSON(pkgJSON)
        precondition(npmDeps.count == 5)
        precondition(npmDeps.contains(where: { $0.ecosystem == .npm && $0.name == "lodash" && $0.version == "4.17.20" }))
        precondition(npmDeps.contains(where: { $0.ecosystem == .npm && $0.name == "express" && $0.version == "4.18.2" }))
        precondition(npmDeps.contains(where: { $0.ecosystem == .npm && $0.name == "axios" && $0.version == "1.6.0" }))
        precondition(npmDeps.contains(where: { $0.ecosystem == .npm && $0.name == "typescript" && $0.version == "5.3.3" }))
        precondition(npmDeps.contains(where: { $0.ecosystem == .npm && $0.name == "fsevents" && $0.version == "2.3.3" }))

        let reqTxt = """
        # Comment line
        -r base.txt
        -e ./local_pkg
        --index-url https://pypi.org/simple
        https://example.com/wheel.whl
        requests[security]==2.28.1 # inline comment
        urllib3!=1.25.0,>=1.26.5 ; python_version >= "3.8"
        django~=4.2.7
        pydantic===2.5.0
        certifi==2024.2.2 --hash=sha256:abcdef123456 \\
        unpinned_pkg
        """
        let pyDeps = DependencyAuditCore.parseRequirementsTxt(reqTxt)
        precondition(pyDeps.count == 5)
        precondition(pyDeps.contains(where: { $0.ecosystem == .pypi && $0.name == "requests" && $0.version == "2.28.1" }))
        precondition(pyDeps.contains(where: { $0.ecosystem == .pypi && $0.name == "urllib3" && $0.version == "1.26.5" }))
        precondition(pyDeps.contains(where: { $0.ecosystem == .pypi && $0.name == "django" && $0.version == "4.2.7" }))
        precondition(pyDeps.contains(where: { $0.ecosystem == .pypi && $0.name == "pydantic" && $0.version == "2.5.0" }))
        precondition(pyDeps.contains(where: { $0.ecosystem == .pypi && $0.name == "certifi" && $0.version == "2024.2.2" }))

        let cargoToml = """
        [package]
        name = "demo"
        version = "0.1.0"

        [dependencies]
        serde = "1.0.195"
        tokio = { version = "^1.35.1", features = ["full"] }
        my_alias = { package = "reqwest", version = "~0.11.23" }
        local_crate = { path = "../local_crate" }

        [dev-dependencies]
        insta = "=1.34.0"

        [build-dependencies]
        cc = ">=1.0.83"

        [dependencies.clap]
        version = "4.4.11"
        features = ["derive"]

        [[bin]]
        name = "not-a-crate"
        version = "9.9.9"
        path = "src/main.rs"

        [[test]]
        fake_dep = "1.2.3"
        """
        let rustDeps = DependencyAuditCore.parseCargoToml(cargoToml)
        precondition(rustDeps.count == 6)
        precondition(!rustDeps.contains(where: { $0.name == "not-a-crate" || $0.name == "fake_dep" }))
        precondition(rustDeps.contains(where: { $0.ecosystem == .cratesIO && $0.name == "serde" && $0.version == "1.0.195" }))
        precondition(rustDeps.contains(where: { $0.ecosystem == .cratesIO && $0.name == "tokio" && $0.version == "1.35.1" }))
        precondition(rustDeps.contains(where: { $0.ecosystem == .cratesIO && $0.name == "reqwest" && $0.version == "0.11.23" }))
        precondition(rustDeps.contains(where: { $0.ecosystem == .cratesIO && $0.name == "insta" && $0.version == "1.34.0" }))
        precondition(rustDeps.contains(where: { $0.ecosystem == .cratesIO && $0.name == "cc" && $0.version == "1.0.83" }))
        precondition(rustDeps.contains(where: { $0.ecosystem == .cratesIO && $0.name == "clap" && $0.version == "4.4.11" }))

        // C4 regression: strip embedded Git tokens & handle SCP URLs in Package.resolved
        let resolvedV2 = """
        {
          "version": 2,
          "pins": [
            {
              "identity": "swift-nio",
              "location": "git@github.com:apple/swift-nio.git",
              "state": { "revision": "abc123", "version": "2.62.0" }
            },
            {
              "identity": "private-kit",
              "location": "https://\(ghPat)@github.com/org/private-kit.git",
              "state": { "revision": "111222", "version": "1.4.0" }
            },
            {
              "identity": "branch-only",
              "location": "https://github.com/org/branch-only.git",
              "state": { "branch": "main", "revision": "def456" }
            }
          ]
        }
        """
        let swiftV2Deps = DependencyAuditCore.parsePackageResolved(resolvedV2)
        precondition(swiftV2Deps.count == 2)
        precondition(swiftV2Deps.contains(where: { $0.ecosystem == .swiftURL && $0.name == "github.com/apple/swift-nio" && $0.version == "2.62.0" }))
        precondition(swiftV2Deps.contains(where: { $0.ecosystem == .swiftURL && $0.name == "github.com/org/private-kit" && $0.version == "1.4.0" }))
        for dep in swiftV2Deps {
            precondition(!dep.name.contains(ghPat) && !dep.name.contains("@"), "Git credentials leaked into SwiftURL DependencySpec.name!")
        }

        let resolvedV1 = """
        {
          "version": 1,
          "object": {
            "pins": [
              {
                "package": "ZIPFoundation",
                "repositoryURL": "https://github.com/weichsel/ZIPFoundation.git",
                "state": { "version": "0.9.19" }
              }
            ]
          }
        }
        """
        let swiftV1Deps = DependencyAuditCore.parsePackageResolved(resolvedV1)
        precondition(swiftV1Deps.count == 1)
        precondition(swiftV1Deps[0].ecosystem == .swiftURL && swiftV1Deps[0].name == "github.com/weichsel/ZIPFoundation" && swiftV1Deps[0].version == "0.9.19")

        let goMod = """
        module example.com/myservice

        go 1.22

        require ()
        require ( "github.com/a/b" v1.2.3 )
        require github.com/gin-gonic/gin v1.9.1

        require (
            golang.org/x/net v0.17.0 // indirect
            github.com/golang-jwt/jwt/v5 v5.2.0
        )

        replace (
            github.com/old/mod v0.1.0 => ../local
        )
        """
        let goDeps = DependencyAuditCore.parseGoMod(goMod)
        precondition(goDeps.count == 4)
        precondition(goDeps.contains(where: { $0.ecosystem == .go && $0.name == "github.com/a/b" && $0.version == "1.2.3" }))
        precondition(goDeps.contains(where: { $0.ecosystem == .go && $0.name == "github.com/gin-gonic/gin" && $0.version == "1.9.1" }))
        precondition(goDeps.contains(where: { $0.ecosystem == .go && $0.name == "golang.org/x/net" && $0.version == "0.17.0" }))
        precondition(goDeps.contains(where: { $0.ecosystem == .go && $0.name == "github.com/golang-jwt/jwt/v5" && $0.version == "5.2.0" }))
        precondition(!goDeps.contains(where: { $0.name == "github.com/old/mod" }))

        // OSV querybatch request & response parsing
        precondition(DependencyAuditCore.buildOSVQueryBatchBody(dependencies: []) == nil)
        let batchDeps = [
            DependencySpec(ecosystem: .npm, name: "lodash", version: "4.17.20", sourceFile: "package.json"),
            DependencySpec(ecosystem: .go, name: "golang.org/x/net", version: "0.17.0", sourceFile: "go.mod")
        ]
        let batchBody = DependencyAuditCore.buildOSVQueryBatchBody(dependencies: batchDeps, maxBatchSize: 1)
        precondition(batchBody != nil)
        if let batchBody,
           let parsedObj = try? JSONSerialization.jsonObject(with: batchBody) as? [String: Any],
           let queries = parsedObj["queries"] as? [[String: Any]] {
            precondition(queries.count == 1)
            let pkg = queries[0]["package"] as? [String: Any]
            precondition(pkg?["name"] as? String == "lodash" && pkg?["ecosystem"] as? String == "npm")
            precondition(queries[0]["version"] as? String == "4.17.20")
        } else {
            fatalError("Failed decoding OSV querybatch JSON body")
        }

        let osvResponseJSON = """
        {
          "results": [
            {
              "vulns": [
                {
                  "id": "GHSA-35jh-r3h4-6jhm",
                  "summary": "Command Injection in lodash",
                  "database_specific": { "severity": "HIGH" },
                  "affected": [
                    {
                      "package": { "name": "lodash", "ecosystem": "npm" },
                      "ranges": [
                        { "type": "SEMVER", "events": [{ "introduced": "0" }, { "fixed": "4.17.21" }] }
                      ]
                    }
                  ],
                  "references": [
                    { "type": "ADVISORY", "url": "http://insecure.example.com/bad" },
                    { "type": "WEB", "url": "javascript:alert(1)" },
                    { "type": "ADVISORY", "url": "https://github.com/advisories/GHSA-35jh-r3h4-6jhm" }
                  ]
                }
              ]
            },
            {
              "vulns": [
                {
                  "id": "GO-2023-2102",
                  "severity": [{ "type": "CVSS_V3", "score": "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H" }],
                  "affected": [
                    {
                      "ranges": [
                        { "type": "SEMVER", "events": [{ "fixed": "0.18.0" }] }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let vulns = DependencyAuditCore.parseOSVQueryBatchResponse(Data(osvResponseJSON.utf8), dependencies: batchDeps)
        precondition(vulns.count == 2)
        // Sorted highest severity first: critical (GO-2023-2102) before high (GHSA-35jh-r3h4-6jhm)
        precondition(vulns[0].advisoryID == "GO-2023-2102" && vulns[0].severity == .critical && vulns[0].fixedVersion == "0.18.0")
        precondition(vulns[0].summary.isEmpty)
        precondition(vulns[0].advisoryURL == "https://osv.dev/vulnerability/GO-2023-2102")
        precondition(vulns[1].advisoryID == "GHSA-35jh-r3h4-6jhm" && vulns[1].severity == .high && vulns[1].fixedVersion == "4.17.21")
        precondition(vulns[1].advisoryURL == "https://github.com/advisories/GHSA-35jh-r3h4-6jhm")

        // I6 regression: strict captive-portal rejection + minimal /v1/querybatch hydration
        precondition(DependencyAuditCore.parseOSVQueryBatchResponseStrict(Data("<html>Captive Portal</html>".utf8), dependencies: batchDeps) == nil)
        precondition(DependencyAuditCore.parseOSVQueryBatchResponseStrict(Data("{}".utf8), dependencies: batchDeps) == nil)
        let minimalBatchJSON = #"{"results":[{"vulns":[{"id":"GHSA-min-1234","modified":"2026-01-01T00:00:00Z"}]},{}]}"#
        let minimalVulns = DependencyAuditCore.parseOSVQueryBatchResponseStrict(Data(minimalBatchJSON.utf8), dependencies: batchDeps)
        precondition(minimalVulns != nil && minimalVulns?.count == 1)
        precondition(minimalVulns?[0].advisoryID == "GHSA-min-1234" && minimalVulns?[0].summary.isEmpty == true && minimalVulns?[0].severity == .unknown)
        precondition(DependencyAuditCore.buildOSVVulnDetailURLString(advisoryID: "GHSA-min-1234") == "https://api.osv.dev/v1/vulns/GHSA-min-1234")
        precondition(DependencyAuditCore.buildOSVVulnDetailURLString(advisoryID: "../etc/passwd") == nil)
        precondition(DependencyAuditCore.buildOSVVulnDetailURLString(advisoryID: "GHSA..bad") == nil)
        let detailJSON = """
        {
          "id": "GHSA-min-1234",
          "summary": "Prototype pollution in lodash",
          "database_specific": { "severity": "CRITICAL" },
          "affected": [
            {
              "package": { "name": "lodash", "ecosystem": "npm" },
              "ranges": [{ "type": "SEMVER", "events": [{ "fixed": "4.17.22" }] }]
            }
          ],
          "references": [{ "type": "ADVISORY", "url": "https://github.com/advisories/GHSA-min-1234" }]
        }
        """
        if let baseMin = minimalVulns?.first {
            let hydrated = DependencyAuditCore.enrichVulnerability(baseMin, withDetailData: Data(detailJSON.utf8))
            precondition(hydrated.summary == "Prototype pollution in lodash")
            precondition(hydrated.severity == .critical)
            precondition(hydrated.fixedVersion == "4.17.22")
            precondition(hydrated.advisoryURL == "https://github.com/advisories/GHSA-min-1234")
        }

        // C3 regression: strict SSRF / public HTTPS validation
        let unsafeAdvisoryURLs = [
            "http://osv.dev/vulnerability/1",
            "https://127.0.0.1/secret",
            "https://127.0.0.2/secret",
            "https://0.1.2.3/secret",
            "https://100.64.0.1/cgnat",
            "https://224.0.0.1/multicast",
            "https://172.16.0.5/internal",
            "https://127.1/shorthand",
            "https://0x7f.0.0.1/hex",
            "https://0177.0.0.1/octal",
            "https://[::1]/local",
            "https://[::ffff:127.0.0.1]/mapped",
            "https://foo.localhost/adv",
            "https://metadata.google.internal/computeMetadata/v1/",
            "https://user:pass@osv.dev/adv"
        ]
        for badURL in unsafeAdvisoryURLs {
            precondition(!DependencyAuditCore.isSafeHTTPSAdvisoryURL(badURL), "Expected unsafe advisory URL rejection: \(badURL)")
        }
        precondition(DependencyAuditCore.isSafeHTTPSAdvisoryURL("https://nvd.nist.gov/vuln/detail/CVE-2024-0001"))

        // 3. #34 Cross-Device Settings Sync
        for allowedKey in CrossDeviceSyncCore.allowedNonSecretKeys {
            precondition(!CrossDeviceSyncCore.isForbiddenSecretKey(allowedKey), "Allowed key blocked by denylist: \(allowedKey)")
        }
        // C1 regression: device-local security & permission policy keys must NEVER be in allowlist
        let deviceLocalSecurityKeys = [
            "3012.security.biometricLockEnabled",
            "3012.security.privacyBlurEnabled",
            "3012.security.lockGracePeriodSeconds",
            "3012.security.preCommitSecretGuardEnabled",
            "3012.onDeviceAgent.permissionLevel"
        ]
        for secKey in deviceLocalSecurityKeys {
            precondition(!CrossDeviceSyncCore.allowedNonSecretKeys.contains(secKey), "Security/permission key must NOT be sync-allowlisted: \(secKey)")
        }
        precondition(CrossDeviceSyncCore.isForbiddenSecretKey("3012.security.preCommitSecretGuardEnabled"))

        let forbiddenKeys = [
            "github.token", "my.secret.value", "db.password", "ssh.passwd",
            "openai.apikey", "stripe.api_key", "app.keychain.item", "aws.credential",
            "tls.private.key", "signing.cert", "ios.p12.data", "rsa.pem",
            "http.cookie", "user.session.id", "oauth.auth.code", "slack.webhook.url",
            "vps.sshkey", "key.passphrase"
        ]
        for fk in forbiddenKeys {
            precondition(CrossDeviceSyncCore.isForbiddenSecretKey(fk), "Expected forbidden secret key: \(fk)")
        }

        precondition(CrossDeviceSyncCore.isSafeSyncValue("tokyo-night"))
        precondition(!CrossDeviceSyncCore.isSafeSyncValue(String(repeating: "a", count: 513)))
        precondition(!CrossDeviceSyncCore.isSafeSyncValue("bad\0val"))
        precondition(!CrossDeviceSyncCore.isSafeSyncValue("bad\nval"))
        precondition(!CrossDeviceSyncCore.isSafeSyncValue(ghPat))
        precondition(!CrossDeviceSyncCore.isSafeSyncValue(awsAccess))
        precondition(!CrossDeviceSyncCore.isSafeSyncValue(openaiProj))

        // I9 regression: numeric & format bounds validation
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("15.0", forKey: "3012.fontSize"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("99999", forKey: "3012.fontSize"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("5.0", forKey: "3012.fontSize"))
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("1.25", forKey: "3012.lineHeight"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("0.1", forKey: "3012.lineHeight"))
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("4", forKey: "3012.tabWidth"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("-5", forKey: "3012.tabWidth"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("64", forKey: "3012.tabWidth"))
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("25.0", forKey: "3012.ai.dailyBudgetUSD.v1"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("5000", forKey: "3012.ai.dailyBudgetUSD.v1"))
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("8", forKey: "3012.onDeviceAgent.maxSteps"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("99", forKey: "3012.onDeviceAgent.maxSteps"))
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("", forKey: "3012.customAccentHex"))
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("#0A84FF", forKey: "3012.customAccentHex"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("javascript:alert(1)", forKey: "3012.customAccentHex"))

        let rawDefaults: [String: String] = [
            "3012.themeID": "dracula",
            "3012.fontSize": "15.0",
            "3012.tabWidth": "4",
            "3012.editor.enableStickyScroll": "true",
            "3012.customAccentHex": "#0A84FF",
            "3012.security.biometricLockEnabled": "false",         // device-local security key -> scrubbed!
            "3012.security.privacyBlurEnabled": "false",           // device-local security key -> scrubbed!
            "3012.security.lockGracePeriodSeconds": "300",         // device-local security key -> scrubbed!
            "3012.security.preCommitSecretGuardEnabled": "false",  // device-local security key -> scrubbed!
            "3012.onDeviceAgent.permissionLevel": "3",             // device-local permission key -> scrubbed!
            "3012.fontName": ghPat,                                // pasted secret inside allowlisted string key -> scrubbed!
            "3012.wordWrap": "not-a-bool",                         // invalid type -> scrubbed!
            "3012.github.token": ghPat,                            // forbidden key -> scrubbed!
            "3012.unknown.customKey": "hello"                      // non-allowlisted -> scrubbed!
        ]
        let (exported, scrubbedCount) = CrossDeviceSyncCore.exportBundle(
            from: rawDefaults,
            appVersion: "6.0.0",
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        precondition(exported.schemaVersion == 1)
        precondition(exported.settings.count == 5)
        precondition(scrubbedCount == 9)
        precondition(exported.settings["3012.themeID"] == "dracula")
        precondition(exported.settings["3012.customAccentHex"] == "#0A84FF")
        for secKey in deviceLocalSecurityKeys {
            precondition(exported.settings[secKey] == nil)
        }
        precondition(exported.settings["3012.fontName"] == nil)
        precondition(exported.settings["3012.github.token"] == nil)

        let encodedJSON = CrossDeviceSyncCore.encodeBundleJSON(exported)
        precondition(encodedJSON != nil)
        let roundTripped = CrossDeviceSyncCore.decodeAndValidateBundleJSON(encodedJSON ?? "")
        precondition(roundTripped == exported)

        // Reject invalid schemaVersion & oversized JSON
        let badVersionJSON = #"{"schemaVersion":2,"exportedAtISO8601":"2026-01-01T00:00:00Z","appVersion":"6.0.0","settings":{"3012.themeID":"dracula"}}"#
        precondition(CrossDeviceSyncCore.decodeAndValidateBundleJSON(badVersionJSON) == nil)
        let oversizedJSON = String(repeating: " ", count: CrossDeviceSyncCore.maxBundleJSONBytes + 32)
        precondition(CrossDeviceSyncCore.decodeAndValidateBundleJSON(oversizedJSON) == nil)

        // Raw JSON with injected secret keys, device-local security downgrade keys & out-of-range values gets filtered strictly
        let injectedJSON = """
        {
          "schemaVersion": 1,
          "exportedAtISO8601": "2026-05-01T12:00:00Z",
          "appVersion": "6.0.0",
          "settings": {
            "3012.themeID": "nord",
            "3012.fontName": "\(openaiProj)",
            "3012.api_key": "\(ghPat)",
            "3012.security.biometricLockEnabled": "false",
            "3012.security.privacyBlurEnabled": "false",
            "3012.security.lockGracePeriodSeconds": "300",
            "3012.security.preCommitSecretGuardEnabled": "false",
            "3012.onDeviceAgent.permissionLevel": "3",
            "3012.fontSize": "99999",
            "3012.tabWidth": "-5",
            "3012.customAccentHex": "javascript:alert(1)"
          }
        }
        """
        let decodedWithReport = CrossDeviceSyncCore.decodeRawBundleWithRejectionReport(injectedJSON)
        precondition(decodedWithReport != nil)
        precondition(decodedWithReport?.bundle.settings == ["3012.themeID": "nord"])
        precondition(decodedWithReport?.rejectedKeys.count == 10)

        // Merge computation with explicit rejectedKeys verification
        let currentPrefs: [String: String] = [
            "3012.themeID": "tokyo-night",
            "3012.tabWidth": "2"
        ]
        let incomingDirect = SyncSettingsBundle(
            schemaVersion: 1,
            exportedAtISO8601: "2026-05-01T12:00:00Z",
            appVersion: "6.0.0",
            settings: [
                "3012.themeID": "dracula",
                "3012.tabWidth": "2",
                "3012.editor.enableVimQuickBar": "true",
                "3012.security.biometricLockEnabled": "false",
                "3012.onDeviceAgent.permissionLevel": "3",
                "3012.auth_token": "should_be_rejected",
                "3012.fontName": ghPat
            ]
        )
        let merge = CrossDeviceSyncCore.computeMerge(current: currentPrefs, incoming: incomingDirect)
        precondition(merge.addedKeys == ["3012.editor.enableVimQuickBar"])
        precondition(merge.updatedKeys == ["3012.themeID"])
        precondition(merge.unchangedKeys == ["3012.tabWidth"])
        precondition(merge.rejectedKeys == [
            "3012.auth_token",
            "3012.fontName",
            "3012.onDeviceAgent.permissionLevel",
            "3012.security.biometricLockEnabled"
        ])
        precondition(merge.mergedValues["3012.themeID"] == "dracula")
        precondition(merge.mergedValues["3012.editor.enableVimQuickBar"] == "true")
        precondition(merge.mergedValues["3012.auth_token"] == nil)
        precondition(merge.mergedValues["3012.fontName"] == nil)
        precondition(merge.mergedValues["3012.security.biometricLockEnabled"] == nil)
        precondition(merge.mergedValues["3012.onDeviceAgent.permissionLevel"] == nil)
    }
}
