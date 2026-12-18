import Foundation

/// Capture open buffers on the main actor. Resolve paths and read disk on a worker.
struct WorkspaceSearchSource: Sendable {
    let root: String
    private let urls: [URL]
    private let buffers: [(url: URL, text: String)]

    @MainActor
    init(workspace: WorkspaceManager) {
        root = WorkspaceManager.canonicalPath(workspace.rootURL)
        urls = workspace.flattenFiles(in: workspace.fileTree)
        buffers = workspace.openTabs.compactMap { $0.isReadOnlyLargeFile ? nil : ($0.fileURL, $0.content) }
    }

    private func relativePath(_ url: URL) -> String? {
        let target = WorkspaceManager.canonicalPath(url)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard target.hasPrefix(prefix) else { return nil }
        let path = String(target.dropFirst(prefix.count))
        return path.isEmpty ? nil : path
    }

    static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "p12", "pfx", "cer", "crt", "der", "p8",
        "key", "mobileprovision", "provisionprofile", "keystore", "jks", "exe", "dll",
        "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    func collectSafeWorkspaceTextFiles(
        maxFiles: Int = 300,
        maxBytesPerFile: Int = 512 * 1024
    ) -> [(path: String, content: String)] {
        var openTabMap: [String: String] = [:]
        for tab in buffers {
            guard let rel = relativePath(tab.url),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            openTabMap[rel] = tab.text
        }

        var results: [(path: String, content: String)] = []
        var seen: Set<String> = []

        for url in urls {
            guard !Task.isCancelled, results.count < maxFiles else { break }
            let ext = url.pathExtension.lowercased()
            if Self.binaryExtensions.contains(ext) { continue }
            guard let rel = relativePath(url),
                  !seen.contains(rel),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            seen.insert(rel)
            if let live = openTabMap[rel], live.utf8.count <= maxBytesPerFile {
                results.append((rel, live))
            } else if let disk = TextFileTransaction.readSnapshot(at: url, maxBytes: maxBytesPerFile) {
                results.append((rel, disk))
            }
        }
        return results
    }

    func collectAllSafeRelativePaths() -> [String] {
        var paths: [String] = []
        var seen: Set<String> = []
        for url in urls {
            if Task.isCancelled { return [] }
            guard let rel = relativePath(url),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            if seen.insert(rel).inserted {
                paths.append(rel)
            }
        }
        return paths.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
