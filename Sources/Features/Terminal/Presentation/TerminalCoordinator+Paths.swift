import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

import WorkspaceKit

extension SwiftTermTerminalContainer.Coordinator {
    static func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func isDirectoryPathNoFollow(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    static func isSameFilesystemItem(_ lhsPath: String, _ rhsPath: String) -> Bool {
        var lhsStat = Darwin.stat()
        var rhsStat = Darwin.stat()
        guard Darwin.lstat(lhsPath, &lhsStat) == 0,
              Darwin.lstat(rhsPath, &rhsStat) == 0 else {
            return false
        }
        return lhsStat.st_dev == rhsStat.st_dev && lhsStat.st_ino == rhsStat.st_ino
    }

    private static func normalizeLexicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            path = String(path.dropFirst("/private".count))
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func hasSymlinkInChain(relativePath: String, under root: URL) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in parts {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkPath(current.path) {
                return true
            }
        }
        return false
    }

    @MainActor
    func isWithinWorkspace(_ url: URL, allowRoot: Bool) -> Bool {
        let rootURL = parent.workspace.rootURL
        let rawRoot = Self.normalizeLexicalPath(rootURL)
        let rawTarget = Self.normalizeLexicalPath(url)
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

        if !relativePart.isEmpty && Self.hasSymlinkInChain(relativePath: relativePart, under: chainBase) {
            return false
        }

        let canonTarget = WorkspaceManager.canonicalPath(url)
        if canonTarget == canonRoot {
            return allowRoot
        }
        return canonTarget.hasPrefix(canonPrefix)
    }

    @MainActor
    func resolvePath(_ raw: String, cwd: URL) -> URL {
        let clean = TerminalCommandParser.stripQuotes(raw).replacingOccurrences(of: "\\", with: "/")
        if clean == "~" { return parent.workspace.rootURL }
        if clean.hasPrefix("~/") {
            return parent.workspace.rootURL.appendingPathComponent(String(clean.dropFirst(2))).standardizedFileURL
        }
        if clean.hasPrefix("/") {
            return URL(fileURLWithPath: clean).standardizedFileURL
        }
        return cwd.appendingPathComponent(clean).standardizedFileURL
    }

    @MainActor
    func workspaceRelativeLabel(_ url: URL) -> String {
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
            .filter { !Self.isSymbolicLinkPath($0.path) }
            .sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() })

        var out = ""
        for (idx, item) in items.enumerated() {
            let isLast = (idx == items.count - 1)
            let connector = isLast ? "└── " : "├── "
            let isDir = Self.isDirectoryPathNoFollow(item.path)
            out += "\(prefix)\(connector)\(item.lastPathComponent)\(isDir ? "/" : "")\n"
            if isDir {
                let nextPrefix = prefix + (isLast ? "    " : "│   ")
                out += renderDirectoryTree(at: item, prefix: nextPrefix, depth: depth + 1)
            }
        }
        return out
    }
}
