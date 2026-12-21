import Foundation

@main
enum CoreRegressionTests {
    static func main() async throws {
        try testFileConflictsAndWriteFailures()
        testDiff()
        try await testProjectMemory()
        try await testCheckpoints()
        try testTestSnapshotAndProtocol()
        try testCommonJSResolution()
        testProviderBranding()
        testEditorIdentityAndSmartRun()
        try testCodexAccountProtocol()
        try testNonDestructiveFileOperations()
        testAgentPatchAndSecretGuard()
        try testSnapshotTarArchive()
        try testProjectTestPresets()
        testCodeSnapCore()
        testOnDeviceAgentCore()
        testGitHubPRCore()
        testSQLiteRunnerCore()
        testWebhookInspectorCore()
        testSkillHubCore()
        try testAIWorkspaceIndexCore()
        try testEditorProToolsCore()
        #if canImport(Combine)
        await testProjectSearchViewModel()
        #endif
        try testGitProCore()
        testDebugAndTestingCore()
        testDevOpsAndNetCore()
        testSecurityAndSyncCore()
        testProductivityAndWalkthroughCore()
        testEcosystemMarketplaceCore()
        testCodeSnapV8Core()
        try testLocalAIAuthCore()
        testAgentEngineV2Core()
        testPhase0RegressionFixes()
        try testFreeLLMDirectoryCore()
        testGitMergeConflictCore()
        try testMCPClientCore()
        testHTTPCollectionCore()
        testAIStreamPerformanceCore()
        testOnDeviceAgentMCPPolicy()
        try testAgentToolkitV3Core()
        testAIQuotaAndUsageCore()
        testOnDeviceAgentV3ToolsPolicy()
        testAIWebSearchAndMemoryCore()
        try await testV960HardeningRegressions()
        try await testV970DeepHardeningRegressions()
        testV980Pass3HardeningRegressions()
        try testV990Pass4HardeningRegressions()
        testV910Pass5HardeningRegressions()
        try testV911Pass6HardeningRegressions()
        try testV912Pass7HardeningRegressions()
        try testV913Pass8HardeningRegressions()
        testV915CloudBootstrapRegressions()
        testV916CloudAccountAndQuotaRegressions()
        testV917ChatHistoryAndCloudHardeningRegressions()
        precondition(CloudHubLink(url: URL(string: "app3012://hub/project/alice/web-1")!)?.path == "alice/web-1")
        for raw in ["app3012://hub/project/alice/%2e%2e", "app3012://hub/project/a/bb?token=x", "app3012://evil/project/a/bb"] {
            precondition(CloudHubLink(url: URL(string: raw)!) == nil)
        }
        for path in ["../bad", "/absolute", "a//b", "a/.env", "a\\b", "a/.git/config", "a/../b"] {
            precondition(!CloudHubFile.safe(path))
        }
        precondition(CloudHubFile.safe("web/index.html"))
        for path in [".3012/skills/ios-security-audit.md", ".3012rules", "AGENTS.md"] {
            precondition(CloudHubFile.safe(path) && CloudHubFile(path: path, content: "").affectsAgent)
        }
        for path in [".3012/skills/../a.md", ".3012/skills/.hidden.md", ".3012/sync-backups/a", "auth.json", "ios/private.p12"] {
            precondition(!CloudHubFile.safe(path))
        }
        let dupes = ["a.js", "A.js"].map { CloudHubFile(path: $0, content: "x") }
        precondition((try? CloudHubFile.validate(dupes)) == nil)
        testV917AIAgentSuperchargeRegressions()
        try testAgentBatchFeedback()
        testLocalUnixTerminalCoreRegressions()
        #if os(Linux)
        try testLinuxRunner()
        #endif
        print("Core regression tests passed: file conflicts, ordered diff, project memory, multi-file checkpoints, test snapshots, SSH test protocol, file_patch/secret guard, tar archive, presets, CodeSnap, CodeSnapV8, LocalAIAuth, AgentEngineV2, Phase0RegressionFixes, FreeLLMDirectoryCore, CloudBootstrapCore, CloudAccountCore, GitMergeConflictCore, MCPClientCore, HTTPCollectionCore, AIStreamPerformanceCore, OnDeviceAgentMCPPolicy, AgentToolkitV3Core, AIQuotaAndUsageCore, OnDeviceAgentV3ToolsPolicy, AIWebSearchAndMemoryCore, V960HardeningRegressions, V970DeepHardeningRegressions, V980Pass3HardeningRegressions, V990Pass4HardeningRegressions, V910Pass5HardeningRegressions, V911Pass6HardeningRegressions, V912Pass7HardeningRegressions, V913Pass8HardeningRegressions, V915CloudBootstrapRegressions, V916CloudAccountAndQuotaRegressions, V917ChatHistoryAndCloudHardeningRegressions, V917AIAgentSuperchargeRegressions, OnDeviceAgent, GitHubPR, SQLite3, WebhookInspector, SkillHub, AIWorkspaceIndexCore, EditorProToolsCore, GitProCore, DebugAndTestingCore, DevOpsAndNetCore, SecurityAndSyncCore, ProductivityAndWalkthroughCore and EcosystemMarketplaceCore.")
    }

    static func expectFailure(file: StaticString = #file, line: UInt = #line, _ operation: () throws -> Void) {
        do {
            try operation()
            fatalError("Expected the operation to fail", file: file, line: line)
        } catch { /* Expected failure. */ }
    }

    static func expectAsyncFailure(file: StaticString = #file, line: UInt = #line, _ operation: () async throws -> Void) async {
        do { try await operation(); fatalError("Expected failure", file: file, line: line) } catch { }
    }

    static func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("3012-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
