import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

import WorkspaceKit

extension SwiftTermTerminalContainer.Coordinator {
    @MainActor
    func isWithinWorkspace(_ url: URL, allowRoot: Bool) -> Bool {
        let rootURL = parent.workspace.rootURL
        let rawRoot = TerminalFileStore.normalizeLexicalPath(rootURL)
        let rawTarget = TerminalFileStore.normalizeLexicalPath(url)
        let rawRootPrefix = rawRoot.hasSuffix("/") ? rawRoot : (rawRoot + "/")

        let canonRoot = WorkspaceManager.canonicalPath(rootURL)
        let canonPrefix = canonRoot.hasSuffix("/") ? canonRoot : (canonRoot + "/")

        let relativePart: String
        let chainBase: URL
        if rawTarget == rawRoot {
            guard allowRoot else { return false }
            relativePart = ""
            chainBase = rootURL
        } else if rawTarget.hasPrefix(rawRootPrefix) {
            relativePart = String(rawTarget.dropFirst(rawRootPrefix.count))
            chainBase = rootURL
        } else if rawTarget == canonRoot {
            guard allowRoot else { return false }
            relativePart = ""
            chainBase = URL(fileURLWithPath: canonRoot)
        } else if rawTarget.hasPrefix(canonPrefix) {
            relativePart = String(rawTarget.dropFirst(canonPrefix.count))
            chainBase = URL(fileURLWithPath: canonRoot)
        } else {
            return false
        }

        if !relativePart.isEmpty && TerminalFileStore.hasSymlinkInChain(relativePath: relativePart, under: chainBase) {
            return false
        }

        let canonTarget = WorkspaceManager.canonicalPath(url)
        if canonTarget == canonRoot {
            return allowRoot
        }
        return canonTarget.hasPrefix(canonPrefix)
    }

    @MainActor
    func isAllowedLocalPath(_ url: URL, allowRoot: Bool) -> Bool {
        if isWithinWorkspace(url, allowRoot: allowRoot) {
            return true
        }
        return mountedFolderStore.containingMount(for: url, allowRoot: allowRoot) != nil
    }

    @MainActor
    func resolvePath(_ raw: String, cwd: URL) -> URL {
        let clean = TerminalCommandParser.stripQuotes(raw).replacingOccurrences(of: "\\", with: "/")
        if clean == "~" { return parent.workspace.rootURL }
        if clean.hasPrefix("~/") {
            return parent.workspace.rootURL.appendingPathComponent(String(clean.dropFirst(2))).standardizedFileURL
        }
        if clean.hasPrefix("@"), let mounted = mountedFolderStore.resolveAlias(clean) {
            return mounted
        }
        if clean.hasPrefix("/") {
            return URL(fileURLWithPath: clean).standardizedFileURL
        }
        return cwd.appendingPathComponent(clean).standardizedFileURL
    }

    @MainActor
    func workspaceRelativeLabel(_ url: URL) -> String {
        if let mount = mountedFolderStore.containingMount(for: url, allowRoot: true),
           let mountRoot = mountedFolderStore.resolvedURL(for: mount.id) {
            let canonURL = WorkspaceManager.canonicalPath(url)
            let canonMount = WorkspaceManager.canonicalPath(mountRoot)
            if canonURL == canonMount {
                return "@\(mount.alias)"
            }
            let prefix = canonMount.hasSuffix("/") ? canonMount : (canonMount + "/")
            if canonURL.hasPrefix(prefix) {
                let rel = String(canonURL.dropFirst(prefix.count))
                return "@\(mount.alias)/\(rel)"
            }
            return "@\(mount.alias)"
        }
        if WorkspaceManager.canonicalPath(url) == WorkspaceManager.canonicalPath(parent.workspace.rootURL) {
            return "Workspace"
        }
        return "Workspace\\" + parent.workspace.relativePath(for: url).replacingOccurrences(of: "/", with: "\\")
    }

    func renderDirectoryTree(at dir: URL, prefix: String, depth: Int = 0) -> String {
        guard depth < 4 else { return "" }
        let items = ((try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? [])
            .filter { !TerminalFileStore.isSymbolicLinkPath($0.path) }
            .sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() })

        var out = ""
        for (idx, item) in items.enumerated() {
            let isLast = (idx == items.count - 1)
            let connector = isLast ? "└── " : "├── "
            let isDir = TerminalFileStore.isDirectoryPathNoFollow(item.path)
            out += "\(prefix)\(connector)\(item.lastPathComponent)\(isDir ? "/" : "")\n"
            if isDir {
                let nextPrefix = prefix + (isLast ? "    " : "│   ")
                out += renderDirectoryTree(at: item, prefix: nextPrefix, depth: depth + 1)
            }
        }
        return out
    }
}
