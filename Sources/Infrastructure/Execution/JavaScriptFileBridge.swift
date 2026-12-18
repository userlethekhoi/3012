import Foundation

/// Synchronous, bounded native operations, invoked only on the VM's queue.
enum JavaScriptFileBridge {
    private static let blockedSegments: Set<String> = [
        ".git", ".3012meta", ".3012", ".3012vault", ".ssh", ".aws"
    ]

    private static func isBlockedPath(_ path: String) -> Bool {
        if ProjectFileAccess.isSensitivePath(path) {
            return true
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        for segment in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            var clean = segment.lowercased()
            while clean.hasSuffix(".") || clean.hasSuffix(" ") {
                clean.removeLast()
            }
            if blockedSegments.contains(clean) {
                return true
            }
        }
        return false
    }

    static func call(_ operation: String, arguments: [Any], root: URL) -> String {
        func string(_ index: Int) -> String { arguments.indices.contains(index) ? (arguments[index] as? String ?? "") : "" }
        do {
            let raw = string(0)
            guard !raw.hasPrefix("/") else { throw ProjectAgentFailure.invalidPath(raw) }
            // Preserve common './file' usage without allowing '..' or absolute escapes.
            let clean = raw.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            if clean.isEmpty, operation == "exists" { return InterruptibleJavaScriptRuntime.json(FileManager.default.fileExists(atPath: root.path)) }
            guard !isBlockedPath(raw), !isBlockedPath(clean) else {
                throw ProjectAgentFailure.invalidPath(raw)
            }
            let target = try ProjectFileAccess.target(clean, root: root)
            let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
            let canonicalPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
            var ancestor = target
            var suffix: [String] = []
            while !FileManager.default.fileExists(atPath: ancestor.path) {
                suffix.insert(ancestor.lastPathComponent, at: 0)
                let parent = ancestor.deletingLastPathComponent()
                guard parent.path != ancestor.path else { throw ProjectAgentFailure.invalidPath(raw) }
                ancestor = parent
            }
            var resolvedTarget = ancestor.resolvingSymlinksInPath().standardizedFileURL
            for component in suffix { resolvedTarget.appendPathComponent(component) }
            let canonicalTarget = resolvedTarget.path
            guard canonicalTarget.hasPrefix(canonicalPrefix) else {
                throw ProjectAgentFailure.invalidPath(raw)
            }
            let canonicalRelative = String(canonicalTarget.dropFirst(canonicalPrefix.count))
            guard !isBlockedPath(canonicalRelative) else {
                throw ProjectAgentFailure.invalidPath(raw)
            }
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
