import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The VM is confined to one serial queue. Only the C atomic stop flag crosses threads.
final class InterruptibleJavaScriptRuntime: @unchecked Sendable {
    struct Outcome: Sendable {
        let code: Int
        let message: String
        var failed: Bool { code != 0 }
    }
    private let queue = DispatchQueue(label: "com.dev.app3012.javascript", qos: .userInitiated)
    private let control: OpaquePointer
    private var engine: OpaquePointer? // queue only
    private let lock = NSLock()
    private var closing = false
    private var terminal: Outcome?
    private var pending = 0
    private var lines: [String] = []
    private var bytes = 0
    private var truncated = false
    private var consoleError = false
    private let resolver: CommonJSModuleResolver?
    private let host: ((String, [Any]) -> String)?
    var onTerminal: (@Sendable (Outcome) -> Void)? // Set before first evaluate.

    init(root: URL?, host: ((String, [Any]) -> String)? = nil) {
        self.control = appjs_control_new()!
        self.resolver = root.map(CommonJSModuleResolver.init(root:))
        self.host = host
    }
    deinit {
        // Queued evaluations retain self, so a remaining engine is idle here.
        if let engine { appjs_control_cancel(control); appjs_free(engine) }
        appjs_control_free(control)
    }

    var isClosing: Bool { lock.lock(); defer { lock.unlock() }; return closing }
    var hadConsoleError: Bool { lock.lock(); defer { lock.unlock() }; return consoleError }
    private func emit(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        guard !closing else { return }
        let line = String(text.prefix(8192))
        let cost = line.utf8.count + 1 // Empty log lines still consume array slots and separators.
        guard lines.count < 2048, bytes + cost <= 128 * 1024 else {
            if !truncated { lines.append("[Output truncated at 128 KiB]"); truncated = true }
            return
        }
        lines.append(line); bytes += cost
    }
    func drainOutput() -> String {
        lock.lock(); defer { lock.unlock() }
        let result = lines.joined(separator: "\n")
        lines.removeAll(keepingCapacity: false); bytes = 0; truncated = false
        return result
    }
    static func json(_ value: Any) -> String {
        (try? String(decoding: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), as: UTF8.self)) ?? "null"
    }
    static func literal(_ value: String) -> String { json(value) }

    private func native(_ operation: String, _ argumentJSON: String) -> String {
        guard !isClosing else { return "null" }
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentJSON.utf8))) as? [Any] ?? []
        if operation == "log" {
            let level = args.first as? String ?? "log"
            let text = args.count > 1 ? (args[1] as? String ?? "") : ""
            if level == "error" { lock.lock(); consoleError = true; lock.unlock() }
            emit((level == "error" ? "[Error] " : level == "warn" ? "[WARN] " : "") + text)
            return "null"
        }
        if operation == "resolve" {
            do {
                guard let resolver, args.count == 2, let name = args[0] as? String, let parent = args[1] as? String else {
                    throw ProjectAgentFailure.recovery("Open a project to use require(); Node built-ins need Node.js on VPS.")
                }
                return String(decoding: try JSONEncoder().encode(resolver.resolve(name, from: parent)), as: UTF8.self)
            } catch { return Self.json(["error": error.localizedDescription]) }
        }
        return host?(operation, args) ?? Self.json(["__error": "Unsupported local native operation: " + operation])
    }

    func evaluate(_ script: String, timeoutMS: UInt32 = 10_000, completion: (@Sendable (Outcome) -> Void)? = nil) {
        lock.lock()
        if closing { lock.unlock(); completion?(Outcome(code: 2, message: "[JavaScript Stopped] Runtime closed.")); return }
        if pending >= 64 {
            let outcome = Outcome(code: 1, message: "[Runtime Error] Callback backlog exceeded (64).")
            closing = true
            let shouldNotify = (terminal == nil)
            if shouldNotify {
                terminal = outcome
            }
            lock.unlock()
            appjs_control_cancel(control)
            queue.async { [self] in
                dispose()
                if shouldNotify {
                    onTerminal?(outcome)
                }
                completion?(outcome)
            }
            return
        }
        pending += 1
        lock.unlock()
        queue.async { [self] in
            defer { lock.lock(); pending -= 1; lock.unlock() }
            lock.lock(); let previous = terminal; let stopped = closing; lock.unlock()
            if let previous { completion?(previous); return }
            if stopped { completion?(Outcome(code: 2, message: "[JavaScript Stopped] Execution ended.")); return }
            if engine == nil {
                engine = appjs_new(control, { opaque, operation, arguments in
                    guard let opaque, let operation, let arguments else { return nil }
                    let owner = Unmanaged<InterruptibleJavaScriptRuntime>.fromOpaque(opaque).takeUnretainedValue()
                    return strdup(owner.native(String(cString: operation), String(cString: arguments)))
                }, Unmanaged.passUnretained(self).toOpaque())
            }
            let result: Outcome
            if let engine {
                let code = Int(script.withCString { appjs_eval(engine, $0, timeoutMS) })
                let detail = String(cString: appjs_error(engine))
                let message = code == 2 ? "[JavaScript Stopped] VM execution interrupted."
                    : code == 3 ? "[JavaScript Timeout] Execution interrupted after the time limit."
                    : code == 0 ? "" : "[JS Exception] " + detail
                result = Outcome(code: code, message: message)
            } else {
                result = Outcome(code: isClosing ? 2 : 1, message: "[Runtime Error] Local VM unavailable (maximum 4 engines / 32 MiB per engine).")
            }
            if result.failed {
                dispose()
                lock.lock()
                let shouldNotify = (terminal == nil)
                if shouldNotify { terminal = result }
                closing = true
                lock.unlock()
                if shouldNotify { onTerminal?(result) }
            }
            completion?(result) // Failed eval has unwound and VM has been freed before acknowledgment.
        }
    }
    private func dispose() { if let engine { appjs_free(engine); self.engine = nil } }
    func close(_ completion: (@Sendable () -> Void)? = nil) {
        lock.lock(); closing = true; lock.unlock()
        appjs_control_cancel(control) // No dispatch to the blocked VM queue is required to interrupt it.
        queue.async { [self] in dispose(); completion?() }
    }
    func closeAndWait() async { await withCheckedContinuation { continuation in close { continuation.resume() } } }
    func execute(_ scripts: [String], timeoutMS: UInt32 = 10_000) async -> Outcome {
        await withTaskCancellationHandler(operation: {
            var result = Outcome(code: 0, message: "")
            for script in scripts {
                result = await withCheckedContinuation { continuation in evaluate(script, timeoutMS: timeoutMS) { continuation.resume(returning: $0) } }
                if result.failed { break }
            }
            await closeAndWait()
            return result
        }, onCancel: { self.close() })
    }

    static let bootstrap = #"""
    globalThis.__native = function(op, args) {
      const result = JSON.parse(__3012Native(op, JSON.stringify(args)));
      if (result && result.__error) throw new Error(result.__error);
      return result;
    };
    globalThis.console = {};
    for (const level of ['log','info','warn','error']) {
      console[level] = (...args) => __native('log', [level, args.map(x => String(x)).join(' ')]);
    }
    globalThis.print = console.log;
    globalThis.__3012ResolveModule = (name, parent) => JSON.stringify(__native('resolve', [name, parent]));
    """#
}
