import Foundation

/// CommonJS source resolution only. JavaScriptCore is not a Node.js runtime.
final class CommonJSModuleResolver {
    struct Source: Encodable { let path: String; let source: String; let json: Bool }
    let root: URL
    private var loaded: [String: Source] = [:]
    private var bytes = 0
    init(root: URL) { self.root = root.standardizedFileURL }

    func resolve(_ request: String, from parent: String) throws -> Source {
        guard !request.isEmpty, !request.contains("\\"), !request.contains("\0"), !request.hasPrefix("/") else {
            throw ProjectAgentFailure.invalidPath(request)
        }
        guard !request.hasPrefix("node:") else { throw unsupported(request) }
        let base = try ProjectFileAccess.target(parent, root: root).deletingLastPathComponent()
        if request.hasPrefix("./") || request.hasPrefix("../") {
            return try loadCandidate(base.appendingPathComponent(request).standardizedFileURL)
        }
        // Bare specifiers resolve installed pure-JS packages; no implicit network installs.
        guard !request.split(separator: "/").contains("..") else { throw ProjectAgentFailure.invalidPath(request) }
        var directory = base
        while directory.path == root.path || directory.path.hasPrefix(root.path + "/") {
            let candidate = directory.appendingPathComponent("node_modules").appendingPathComponent(request)
            if let module = try? loadCandidate(candidate) { return module }
            if directory == root { break }
            directory.deleteLastPathComponent()
        }
        throw unsupported(request)
    }
    private func unsupported(_ name: String) -> ProjectAgentFailure {
        .recovery("Cannot load '\(name)'. Local Run supports CommonJS .js/.cjs/.json and installed pure-JS packages. Node built-ins (fs, readline, path...), native modules and npm installs require Node.js on an SSH VPS. Browser HTML needs a bundler or ES modules.")
    }
    private func checked(_ url: URL) throws -> URL {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root.path + "/") else { throw ProjectAgentFailure.invalidPath(path) }
        return try ProjectFileAccess.target(String(path.dropFirst(root.path.count + 1)), root: root)
    }
    private func loadCandidate(_ candidate: URL) throws -> Source {
        let candidate = try checked(candidate)
        for url in [candidate, URL(fileURLWithPath: candidate.path + ".js"), URL(fileURLWithPath: candidate.path + ".cjs"), URL(fileURLWithPath: candidate.path + ".json")] {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue { return try load(url) }
        }
        let packageURL = candidate.appendingPathComponent("package.json")
        if FileManager.default.fileExists(atPath: packageURL.path) {
            let checkedPackage = try checked(packageURL)
            let packageRel = String(checkedPackage.path.dropFirst(root.path.count + 1))
            guard !hasSymlinkInRelativeChain(packageRel),
                  !Self.isSensitiveModulePath(packageRel) else {
                throw ProjectAgentFailure.invalidPath(packageRel)
            }
            let text = try ProjectFileAccess.text(at: checkedPackage) ?? "{}"
            if let data = text.data(using: .utf8), let package = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if package["type"] as? String == "module" { throw unsupported("ES module package") }
                if let main = package["main"] as? String, !main.isEmpty {
                    let entry = try checked(candidate.appendingPathComponent(main).standardizedFileURL)
                    // No recursive package-main resolution: malformed packages cannot recurse forever.
                    for file in [entry, URL(fileURLWithPath: entry.path + ".js"), entry.appendingPathComponent("index.js")] {
                        if FileManager.default.fileExists(atPath: file.path), let source = try? load(file) { return source }
                    }
                }
            }
        }
        for name in ["index.js", "index.cjs", "index.json"] {
            let file = candidate.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { return try load(file) }
        }
        throw ProjectAgentFailure.recovery("CommonJS module not found: \(candidate.lastPathComponent)")
    }
    private static func isSensitiveModulePath(_ relPath: String) -> Bool {
        let normalized = relPath
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !normalized.isEmpty else { return false }

        let components = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { part -> String in
                var clean = part.lowercased()
                while clean.hasSuffix(".") || clean.hasSuffix(" ") {
                    clean.removeLast()
                }
                return clean
            }
        guard let fileName = components.last, !fileName.isEmpty else { return false }

        let blockedSegments: Set<String> = [
            ".ssh", ".aws", ".git", ".git-credentials",
            ".3012vault", ".3012meta", ".3012",
            ".3012baseline.json", ".3012deleted.json", ".3012git.json"
        ]
        if components.contains(where: { blockedSegments.contains($0) }) {
            return true
        }

        let safeEnvSuffixes: Set<String> = [".env.example", ".env.sample", ".env.template", ".env.dist"]
        if safeEnvSuffixes.contains(fileName) {
            return false
        }
        if fileName == ".env" || fileName.hasPrefix(".env.") {
            return true
        }

        let exactSensitiveNames: Set<String> = [
            "credentials.json", "secrets.json", "google-services.json", "auth.json",
            "service-account.json", "serviceaccount.json"
        ]
        if exactSensitiveNames.contains(fileName) {
            return true
        }
        if (fileName.hasPrefix("service-account") || fileName.hasPrefix("serviceaccount")) && fileName.hasSuffix(".json") {
            return true
        }

        let sensitiveExtensions: Set<String> = ["pem", "key", "p12"]
        if let dotIdx = fileName.lastIndex(of: ".") {
            let ext = String(fileName[fileName.index(after: dotIdx)...])
            if sensitiveExtensions.contains(ext) {
                return true
            }
        }
        return false
    }
    private func hasSymlinkInRelativeChain(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in components {
            current = current.appendingPathComponent(String(part))
            if let attrs = try? FileManager.default.attributesOfItem(atPath: current.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                return true
            }
        }
        return false
    }
    private func load(_ url: URL) throws -> Source {
        let url = try checked(url)
        let relative = String(url.path.dropFirst(root.path.count + 1))
        guard !hasSymlinkInRelativeChain(relative) else {
            throw ProjectAgentFailure.invalidPath(relative)
        }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        let canonicalTarget = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard canonicalTarget.hasPrefix(canonicalPrefix) else {
            throw ProjectAgentFailure.invalidPath(relative)
        }
        let canonicalRelative = String(canonicalTarget.dropFirst(canonicalPrefix.count))
        guard !Self.isSensitiveModulePath(relative),
              !Self.isSensitiveModulePath(canonicalRelative) else {
            throw ProjectAgentFailure.invalidPath(relative)
        }
        if let source = loaded[relative] { return source }
        guard ["js", "cjs", "json"].contains(url.pathExtension.lowercased()) else { throw unsupported(url.lastPathComponent) }
        guard loaded.count < 128, let text = try ProjectFileAccess.text(at: url), bytes + text.utf8.count <= 8 * 1024 * 1024 else {
            throw ProjectAgentFailure.limit("CommonJS module budget exceeded (128 modules / 8 MiB)")
        }
        let result = Source(path: relative, source: text, json: url.pathExtension.lowercased() == "json")
        bytes += text.utf8.count
        loaded[relative] = result
        return result
    }
}
