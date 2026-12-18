import Foundation

extension CoreRegressionTests {
    static func testCommonJSResolution() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try "module.exports = 42;".write(to: root.appendingPathComponent("lib/math.js"), atomically: true, encoding: .utf8)
        try "{\"name\":\"Tiếng Việt 🙂\"}".write(to: root.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: root.appendingPathComponent("node_modules/example/src"), withIntermediateDirectories: true)
        try "{\"main\":\"src/main.js\"}".write(to: root.appendingPathComponent("node_modules/example/package.json"), atomically: true, encoding: .utf8)
        try "exports.ok = true;".write(to: root.appendingPathComponent("node_modules/example/src/main.js"), atomically: true, encoding: .utf8)
        let resolver = CommonJSModuleResolver(root: root)
        let module = try resolver.resolve("./lib/math", from: "main.js")
        precondition(module.path == "lib/math.js" && module.source.contains("42"))
        let json = try resolver.resolve("../config.json", from: "lib/math.js")
        precondition(json.json && json.source.contains("🙂"))
        let package = try resolver.resolve("example", from: "lib/math.js")
        precondition(package.path == "node_modules/example/src/main.js")
        expectFailure { _ = try resolver.resolve("../../outside", from: "main.js") }
        expectFailure { _ = try resolver.resolve("node:fs", from: "main.js") }
        expectFailure { _ = try resolver.resolve("readline-sync", from: "main.js") }
        try fm.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: root.deletingLastPathComponent())
        expectFailure { _ = try resolver.resolve("./escape/private.js", from: "main.js") }
    }

    static func testProviderBranding() {
        precondition(AIProviderBrand.provider("anthropic") == .claude)
        precondition(AIProviderBrand.provider("openai_responses") == .openai)
        precondition(AIProviderBrand.provider("custom") == nil)
        precondition(AIProviderBrand.model("openai/gpt-5.1-codex") == .codex)
        precondition(AIProviderBrand.model("deepseek/deepseek-chat") == .deepseek)
        precondition(AIProviderBrand.model("anthropic/claude-sonnet-4") == .claude)
        precondition(AIProviderBrand.model("private-company-model") == nil)
        precondition(AIProviderBrand.provider("antigravity") == .antigravity)
    }

    static func testEditorIdentityAndSmartRun() {
        var gate = EditorDocumentGate()
        let first = gate.begin("/project/first.cpp")
        precondition(!gate.acceptsEdits(for: "/project/first.cpp"))
        precondition(gate.commit(first, path: "/project/first.cpp"))
        precondition(gate.acceptsEdits(for: "/project/first.cpp"))
        let second = gate.begin("/project/main.py")
        precondition(!gate.acceptsEdits(for: "/project/first.cpp"))
        precondition(!gate.acceptsEdits(for: "/project/main.py"))
        precondition(!gate.commit(first, path: "/project/first.cpp"))
        precondition(gate.commit(second, path: "/project/main.py"))
        precondition(gate.acceptsEdits(for: "/project/main.py"))
        precondition(!gate.acceptsEdits(for: "/project/first.cpp"))
        let stale = gate.begin("/project/main.py")
        let latest = gate.begin("/project/main.py")
        precondition(!gate.commit(stale, path: "/project/main.py"))
        precondition(gate.commit(latest, path: "/project/main.py"))
        for entry in ["main.py", "server.js", "index.html", "README.md", "notebook.ipynb"] {
            precondition(!SmartRunRouting.usesTheos(entry: entry, projectIsTheos: true))
        }
        precondition(SmartRunRouting.usesTheos(entry: "Tweak.x", projectIsTheos: false))
        precondition(SmartRunRouting.usesTheos(entry: "main.mm", projectIsTheos: true))
        precondition(SmartRunRouting.usesTheos(entry: "Makefile", projectIsTheos: true))
        precondition(!SmartRunRouting.usesTheos(entry: "main.cpp", projectIsTheos: false))
    }

    static func testCodexAccountProtocol() throws {
        func challenge(_ url: String) -> CodexDeviceChallenge {
            CodexDeviceChallenge(loginId: "fixture", verificationUrl: url, userCode: "TEST-ONLY")
        }
        precondition(challenge("https://auth.openai.com/codex/device").trustedURL != nil)
        for bad in ["http://auth.openai.com/codex/device", "https://auth.openai.com.evil.test/codex/device",
                    "https://auth.openai.com@evil.test/codex/device", "https://auth.openai.com:8080/codex/device",
                    "https://auth.openai.com/oauth/token", "https://chatgpt.com/codex/device#fragment"] {
            precondition(challenge(bad).trustedURL == nil)
        }
        let id = UUID()
        let host = CodexAccountProtocol.hostKey(id: id, host: "example.invalid", port: 22, username: "dev")
        precondition(host != CodexAccountProtocol.hostKey(id: id, host: "other.invalid", port: 22, username: "dev"))
        precondition(host != CodexAccountProtocol.hostKey(id: id, host: "example.invalid", port: 2222, username: "dev"))
        precondition(CodexAccountProtocol.validRoot("/home/dev/.local/share/3012-codex/0123456789abcdef", clientID: "0123456789abcdef"))
        precondition(!CodexAccountProtocol.validRoot("/home/dev/../.local/share/3012-codex/0123456789abcdef", clientID: "0123456789abcdef"))
        let unicodeSuffix = try CodexAccountProtocol.suffix(previous: "Hello ", current: "Hello Tiếng Việt 🙂")
        let combiningSuffix = try CodexAccountProtocol.suffix(previous: "e", current: "e\u{301}")
        precondition(unicodeSuffix == "Tiếng Việt 🙂")
        precondition(combiningSuffix == "\u{301}")
        expectFailure { _ = try CodexAccountProtocol.suffix(previous: "prefix", current: "replacement") }
        let data = Data(#"{"result":{"protocol":1,"version":"0.177.3","ready":true,"account":{"type":"chatgpt","email":"test@example.invalid","planType":"plus"}}}"#.utf8)
        let status = try CodexAccountProtocol.decode(CodexAccountStatus.self, from: data)
        precondition(status.account?.isChatGPT == true && status.challenge == nil)
        precondition(status.bridgeRevision == nil && status.account?.workspaceName == nil)
        let business = try JSONDecoder().decode(CodexAccountMetadata.self, from: Data(#"{"type":"chatgpt","email":"same@example.invalid","planType":"team","workspaceName":"Team A"}"#.utf8))
        precondition(business.planLabel == "ChatGPT Business" && business.workspaceName == "Team A")
        let catalog = try JSONDecoder().decode(CodexWorkspaces.self, from: Data(#"{"selectedWorkspaceId":"ws-business","workspaces":[{"id":"ws-business","name":"Team A","kind":"workspace"},{"id":"ws-personal","name":null,"kind":"personal"}]}"#.utf8))
        precondition(catalog.selectedWorkspaceId == "ws-business" && catalog.workspaces[1].label.contains("Personal"))
        expectFailure { let _: CodexAccountStatus = try CodexAccountProtocol.decode(CodexAccountStatus.self, from: Data(#"{"error":"Sign in first"}"#.utf8)) }
        let preset = AIProviderPreset.all.first { $0.id == "codex" }!
        var profile = AIProviderProfile(preset: preset)
        profile.codexHostKey = host
        profile.codexWorkspaceID = "ws-business"
        precondition(!profile.requiresAPIKey && profile.format == .codexAccount)
        let roundTrip = try JSONDecoder().decode(AIProviderProfile.self, from: JSONEncoder().encode(profile))
        precondition(roundTrip.codexHostKey == host && roundTrip.id == profile.id && roundTrip.codexWorkspaceID == "ws-business")
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AIProviderProfile(preset: AIProviderPreset.all.first { $0.id == "deepseek" }!))) as! [String: Any]
        legacy.removeValue(forKey: "codexHostKey")
        legacy.removeValue(forKey: "codexWorkspaceID")
        let old = try JSONDecoder().decode(AIProviderProfile.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(old.codexHostKey == nil && old.codexWorkspaceID == nil && old.requiresAPIKey)
    }

    static func testNonDestructiveFileOperations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt")
        let target = root.appendingPathComponent("target.txt")
        try TextFileTransaction.write("source", to: source)
        try TextFileTransaction.write("keep target", to: target)
        expectFailure { try TextFileTransaction.moveWithoutReplacing(from: source, to: target) }
        expectFailure { try TextFileTransaction.restoreDeleted("old snapshot", to: target) }
        let sourceText = try String(contentsOf: source, encoding: .utf8)
        let targetText = try String(contentsOf: target, encoding: .utf8)
        precondition(sourceText == "source" && targetText == "keep target")
        try FileManager.default.removeItem(at: target)
        try TextFileTransaction.moveWithoutReplacing(from: source, to: target)
        precondition(!FileManager.default.fileExists(atPath: source.path))
        try TextFileTransaction.restoreDeleted("restored", to: source)
        let restored = try String(contentsOf: source, encoding: .utf8)
        precondition(restored == "restored")
        precondition(TextFileTransaction.readSnapshot(at: source, maxBytes: 8) == "restored")
        precondition(TextFileTransaction.readSnapshot(at: source, maxBytes: 7) == nil)
        let binary = root.appendingPathComponent("binary.dat")
        try Data([0, 65, 66]).write(to: binary)
        precondition(TextFileTransaction.readSnapshot(at: binary) == nil)
        let empty = root.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        precondition(TextFileTransaction.readSnapshot(at: empty) == "")
        let brokenLink = root.appendingPathComponent("broken")
        try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: root.appendingPathComponent("missing"))
        expectFailure { try TextFileTransaction.restoreDeleted("must not follow", to: brokenLink) }
        expectFailure { try TextFileTransaction.moveWithoutReplacing(from: source, to: brokenLink) }
        let old = Data("old".utf8), edited = Data("edited".utf8), incoming = Data("remote".utf8)
        try TextFileTransaction.validatePull(existing: old, baseline: "old", incoming: incoming, path: "clean.txt")
        try TextFileTransaction.validatePull(existing: incoming, baseline: "old", incoming: incoming, path: "already.txt")
        try TextFileTransaction.validatePull(existing: nil, baseline: nil, incoming: incoming, path: "new.txt")
        expectFailure { try TextFileTransaction.validatePull(existing: edited, baseline: "old", incoming: incoming, path: "dirty.txt") }
        expectFailure { try TextFileTransaction.validatePull(existing: edited, baseline: nil, incoming: incoming, path: "untracked.bin") }
        expectFailure { try TextFileTransaction.validatePull(existing: nil, baseline: "old", incoming: incoming, path: "locally-deleted.txt") }
    }
}
