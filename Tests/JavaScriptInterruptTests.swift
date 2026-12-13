import Foundation

@main
enum JavaScriptInterruptTests {
    static func main() async throws {
        let loader = try String(contentsOfFile: "Sources/Resources/JavaScript/commonjs_loader.js", encoding: .utf8)
        func invocation(_ code: String) -> String {
            "__3012RunCommonJS(" + InterruptibleJavaScriptRuntime.literal(code) + ", 'main.js');"
        }
        let samples = [
            "while(true) {}",
            "while(true) console.log('')",
            "eval('while(true){}')",
            "new Function('while(true){}')()",
            "for(;;) { try { while(true) {} } catch(e) {} }",
            "Promise.resolve().then(() => { while(true) {} });",
            "function again(){ Promise.resolve().then(again); } again();",
            "console.log('before'); /^(a+)+$/.test('a'.repeat(200000) + '!');",
            "console.log({toString(){while(true){}}})",
            "throw {toString(){while(true){}}}"
        ]
        for source in samples {
            let runtime = InterruptibleJavaScriptRuntime(root: nil)
            let start = Date()
            let outcome = await runtime.execute([InterruptibleJavaScriptRuntime.bootstrap, loader, invocation(source)], timeoutMS: 60)
            precondition(outcome.code == 3, "Expected real timeout: \(outcome.message)")
            precondition(Date().timeIntervalSince(start) < 3)
            precondition(appjs_live_count() == 0, "Timed out engine must already be freed")
        }
        for _ in 0..<12 {
            let runtime = InterruptibleJavaScriptRuntime(root: nil)
            let task = Task { await runtime.execute([InterruptibleJavaScriptRuntime.bootstrap, "while(true){}"], timeoutMS: 10_000) }
            try await Task.sleep(nanoseconds: 30_000_000)
            let start = Date()
            runtime.close()
            let result = await task.value
            precondition(result.code == 2)
            precondition(Date().timeIntervalSince(start) < 2)
            precondition(appjs_live_count() == 0)
            let next = InterruptibleJavaScriptRuntime(root: nil)
            let normal = await next.execute([InterruptibleJavaScriptRuntime.bootstrap, loader, invocation("console.log(6*7)")])
            precondition(!normal.failed && next.drainOutput() == "42")
        }
        let cancelled = InterruptibleJavaScriptRuntime(root: nil)
        let cancelledTask = Task { await cancelled.execute(["while(true){}"], timeoutMS: 10_000) }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        precondition(cancelledResult.code == 2 && appjs_live_count() == 0)
        let persistent = InterruptibleJavaScriptRuntime(root: nil)
        let finished = LockedSignal()
        let callbackFinished = LockedSignal()
        persistent.onTerminal = { outcome in callbackFinished.set(code: outcome.code) }
        persistent.evaluate("globalThis.callback = () => { while(true){} };", completion: { _ in finished.set() })
        while !finished.value { try await Task.sleep(nanoseconds: 1_000_000) }
        persistent.evaluate("callback()", timeoutMS: 50)
        try await persistent.closeAfterTimeout()
        precondition(callbackFinished.value && callbackFinished.code == 3)
        precondition(appjs_live_count() == 0)
        var pool: [InterruptibleJavaScriptRuntime] = []
        for _ in 0..<4 {
            let runtime = InterruptibleJavaScriptRuntime(root: nil)
            let result = await withCheckedContinuation { continuation in runtime.evaluate("1+1") { continuation.resume(returning: $0) } }
            precondition(!result.failed)
            pool.append(runtime)
        }
        let fifth = InterruptibleJavaScriptRuntime(root: nil)
        let rejected = await fifth.execute(["1+1"])
        precondition(rejected.failed && appjs_live_count() == 4)
        for runtime in pool { await runtime.closeAndWait() }
        precondition(appjs_live_count() == 0)
        var idleOwner: InterruptibleJavaScriptRuntime? = InterruptibleJavaScriptRuntime(root: nil)
        let idleResult = await withCheckedContinuation { continuation in idleOwner!.evaluate("1+1") { continuation.resume(returning: $0) } }
        precondition(!idleResult.failed)
        idleOwner = nil // Scene/service teardown must not leak an idle C VM or consume a pool slot.
        for _ in 0..<100 where appjs_live_count() != 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        precondition(appjs_live_count() == 0)
        for source in [
            "new ArrayBuffer(128*1024*1024)",
            "function recurse(){ recurse() } recurse()",
            "2n ** 1000000n",
            "Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0)"
        ] {
            let runtime = InterruptibleJavaScriptRuntime(root: nil)
            let result = await runtime.execute([source], timeoutMS: 100)
            precondition(result.failed && appjs_live_count() == 0)
        }
        // CommonJS resolution, JSON, cycles, Unicode still execute in the new engine.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "exports.n = require('./data.json').n;".write(to: root.appendingPathComponent("lib.js"), atomically: true, encoding: .utf8)
        try "{\"n\":\"Tiếng Việt 🙂\"}".write(to: root.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
        let module = InterruptibleJavaScriptRuntime(root: root)
        let outcome = await module.execute([InterruptibleJavaScriptRuntime.bootstrap, loader, invocation("console.log(require('./lib').n); console.log(require('./lib') === require('./lib')); ")])
        precondition(!outcome.failed && module.drainOutput() == "Tiếng Việt 🙂\ntrue")
        precondition(JavaScriptFileBridge.call("write", arguments: ["./fs.txt", "data"], root: root) == "true")
        precondition(JavaScriptFileBridge.call("append", arguments: ["./fs.txt", "!"], root: root) == "true")
        precondition(JavaScriptFileBridge.call("read", arguments: ["./fs.txt"], root: root) == "\"data!\"")
        precondition(JavaScriptFileBridge.call("write", arguments: ["../escape.txt", "must not write"], root: root) == "false")
        let big = root.appendingPathComponent("big.txt")
        try Data(repeating: 65, count: 1_048_577).write(to: big)
        precondition(JavaScriptFileBridge.call("append", arguments: ["big.txt", "!"], root: root) == "false")
        let size = try FileManager.default.attributesOfItem(atPath: big.path)[.size] as! NSNumber
        precondition(size.intValue == 1_048_577)
        let noisy = InterruptibleJavaScriptRuntime(root: nil)
        let noisyResult = await noisy.execute([InterruptibleJavaScriptRuntime.bootstrap, "for(let i=0;i<10000;i++) console.log('')"])
        let noisyOutput = noisy.drainOutput()
        precondition(!noisyResult.failed && noisyOutput.contains("truncated") && noisyOutput.utf8.count < 4096)
        print("Interruptible JS passed: real loop/regex/microtask timeouts; Stop and Task cancellation; 12 stop/rerun cycles; persistent callback; memory/stack/BigInt/Atomics bounds; CommonJS/JSON/Unicode; zero live VMs after acknowledgment.")
    }
}

private final class LockedSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private var result = -1
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    var code: Int { lock.lock(); defer { lock.unlock() }; return result }
    func set(code: Int = 0) { lock.lock(); flag = true; result = code; lock.unlock() }
}
private extension InterruptibleJavaScriptRuntime {
    func closeAfterTimeout() async throws {
        try await Task.sleep(nanoseconds: 150_000_000)
        await closeAndWait()
    }
}
