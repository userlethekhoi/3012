import Foundation

@MainActor
struct WorkspaceSearchSource {
    let workspace: WorkspaceManager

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
        for tab in workspace.openTabs where !tab.isReadOnlyLargeFile {
            guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            openTabMap[rel] = tab.content
        }

        let urls = workspace.flattenFiles(in: workspace.fileTree)
        var results: [(path: String, content: String)] = []
        var seen: Set<String> = []

        for url in urls {
            guard results.count < maxFiles else { break }
            let ext = url.pathExtension.lowercased()
            if Self.binaryExtensions.contains(ext) { continue }
            guard let rel = workspace.relativePathIfInsideRoot(url),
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
        for url in workspace.flattenFiles(in: workspace.fileTree) {
            guard let rel = workspace.relativePathIfInsideRoot(url),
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
