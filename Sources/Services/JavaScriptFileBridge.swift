import Foundation

/// Synchronous, bounded native operations, invoked only on the VM's queue.
enum JavaScriptFileBridge {
    static func call(_ operation: String, arguments: [Any], root: URL) -> String {
        func string(_ index: Int) -> String { arguments.indices.contains(index) ? (arguments[index] as? String ?? "") : "" }
        do {
            let raw = string(0)
            guard !raw.hasPrefix("/") else { throw ProjectAgentFailure.invalidPath(raw) }
            // Preserve common './file' usage without allowing '..' or absolute escapes.
            let clean = raw.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            if clean.isEmpty, operation == "exists" { return InterruptibleJavaScriptRuntime.json(FileManager.default.fileExists(atPath: root.path)) }
            let target = try ProjectFileAccess.target(clean, root: root)
            if operation == "exists" { return InterruptibleJavaScriptRuntime.json(FileManager.default.fileExists(atPath: target.path)) }
            if operation == "read" { return TextFileTransaction.readSnapshot(at: target, maxBytes: 1_048_576).map { InterruptibleJavaScriptRuntime.json($0) } ?? "null" }
            guard operation == "write" || operation == "append" else { return "false" }
            let content = string(1)
            var prefix = ""
            if operation == "append", FileManager.default.fileExists(atPath: target.path) {
                guard let existing = TextFileTransaction.readSnapshot(at: target, maxBytes: 1_048_576) else { return "false" }
                prefix = existing
            }
            guard prefix.utf8.count + content.utf8.count <= 1_048_576 else { return "false" }
            try TextFileTransaction.write(prefix + content, to: target)
            return "true"
        } catch { return operation == "read" ? "null" : "false" }
    }
}
