import Foundation

// External adapters are test doubles; the foreground state machine and URLSession
// cancellation below are the actual CodeRunnerService implementation.
enum L10n {
    static func tr(_ vietnamese: String, _ english: String) -> String { english }
}
enum KeychainVault {
    static func loadString(forKey: String) -> String? { nil }
    static func saveString(_ value: String, forKey: String) {}
    static func delete(forKey: String) {}
}
enum WorkspaceManager {
    static func canonicalPath(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
}
@MainActor public final class SSHWorkspaceService {
    public var isConnected = true
    public var connectedProfile: Profile? = Profile()
    public struct Profile { public var host = "test.invalid" }
    var started = 0
    var cleanupAcknowledged = false
    public func executeProjectSnapshot(code: String, language: CodeLanguage, root: URL?, entry: String, stdin: String) async -> (output: String, exitCode: Int) {
        started += 1
        do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch {}
        await Task { try? await Task.sleep(nanoseconds: 200_000_000) }.value
        cleanupAcknowledged = true
        return ("[Stopped — no run processes remain]", 130)
    }
}
final class CompilerProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var urls: [URL] = []
    private static var success = false
    private static var failImmediately = false
    static func reset(success value: Bool, fail: Bool = false) { lock.lock(); urls = []; success = value; failImmediately = fail; lock.unlock() }
    static var requests: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.urls.append(request.url!); let success = Self.success; let fail = Self.failImmediately; Self.lock.unlock()
        if fail { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        if success {
            let data = Data(#"{"code":0,"stdout":[{"text":"rerun42"}],"stderr":[],"didExecute":true}"#.utf8)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

@main enum ForegroundRunTests {
    @MainActor static func main() async throws {
        _ = URLProtocol.registerClass(CompilerProtocol.self)
        CodeRunnerService.setTestURLProtocolClasses([CompilerProtocol.self])
        defer { CodeRunnerService.setTestURLProtocolClasses([]) }
        let runner = CodeRunnerService()
        runner.vpsEndpointURL = ""
        for language in [CodeLanguage.python, .cpp, .rust, .shell] {
            let ssh = SSHWorkspaceService()
            let task = Task { await runner.runCode(code: "", language: language, fileName: "main", sshService: ssh) }
            while ssh.started == 0 { await Task.yield() }
            runner.stopExecution()
            precondition(runner.isRunning && runner.isStopping && !ssh.cleanupAcknowledged)
            await runner.runCode(code: "", language: language, fileName: "main", sshService: ssh)
            precondition(ssh.started == 1, "Rerun must wait for cleanup")
            await task.value
            precondition(!runner.isRunning && !runner.isStopping && !runner.canStopExecution && ssh.cleanupAcknowledged)
        }
        for endpoint in ["", "https://private.invalid/run"] {
            runner.vpsEndpointURL = endpoint
            CompilerProtocol.reset(success: false)
            let task = Task { await runner.runCode(code: "while True: pass", language: .python, fileName: "main.py") }
            while CompilerProtocol.requests.isEmpty { await Task.yield() }
            precondition(runner.stopActionTitle == "Cancel request")
            runner.stopExecution()
            await task.value
            precondition(!runner.isRunning && !runner.canStopExecution)
            precondition(CompilerProtocol.requests.count == 1, "Cancelled request must not fall back or retry")
            precondition(runner.consoleOutput.contains("remote HTTP execution cannot be confirmed stopped"))
        }
        runner.vpsEndpointURL = ""
        CompilerProtocol.reset(success: false, fail: true)
        await runner.runCode(code: "print(42)", language: .python, fileName: "main.py")
        precondition(CompilerProtocol.requests.count == 1 && runner.consoleOutput.contains("Execution unconfirmed"))
        CompilerProtocol.reset(success: true)
        await runner.runCode(code: "print(42)", language: .python, fileName: "main.py")
        precondition(runner.consoleOutput.contains("rerun42") && !runner.isRunning && !runner.lastExecutionFailed)
        print("Foreground Run/Stop passed: wait for SSH cleanup, no overlapping rerun, HTTP cancellation without fallback, successful next run.")
    }
}
