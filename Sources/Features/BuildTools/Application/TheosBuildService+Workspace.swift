import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - Workspace Detection
    public func isTheosWorkspace(_ rootURL: URL) -> Bool {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(atPath: rootURL.path)) ?? []
        let makefileName = entries.first {
            let lower = $0.lowercased()
            return lower == "makefile" || lower == "gnumakefile"
        }
        let hasControl = entries.contains { $0.lowercased() == "control" }
        if makefileName != nil && hasControl {
            return true
        }
        if let makefileName {
            let mfURL = rootURL.appendingPathComponent(makefileName)
            if let makefileText = Self.readBoundedRegularUTF8String(at: mfURL, maxBytes: 2 * 1024 * 1024) {
                let markers = ["THEOS", "tweak.mk", "application.mk", "tool.mk", "TWEAK_NAME"]
                if markers.contains(where: { makefileText.contains($0) }) {
                    return true
                }
            }
        }
        return entries.contains { name in
            let lower = name.lowercased()
            return lower.hasSuffix(".x") || lower.hasSuffix(".xm") || lower.hasSuffix(".xi") || lower.hasSuffix(".xmi")
        }
    }

    public func resolveTheosProjectRoot(activeFileURL: URL?, workspaceRoot: URL) -> URL? {
        let fm = FileManager.default
        let rootStd = workspaceRoot.standardizedFileURL
        let rootCanon = WorkspaceManager.canonicalPath(rootStd)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        var ancestorDirs: [URL] = []
        if let activeFileURL {
            var currentDir = activeFileURL.deletingLastPathComponent().standardizedFileURL
            for _ in 0..<12 {
                let currentCanon = WorkspaceManager.canonicalPath(currentDir)
                guard currentCanon == rootCanon || currentCanon.hasPrefix(rootPrefix) else { break }
                ancestorDirs.append(currentDir)
                if currentCanon == rootCanon { break }
                let parent = currentDir.deletingLastPathComponent().standardizedFileURL
                if WorkspaceManager.canonicalPath(parent) == currentCanon { break }
                currentDir = parent
            }
        }

        // First prefer an ancestor that explicitly holds a Makefile/GNUmakefile + Theos structure
        for dir in ancestorDirs {
            let entries = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            let hasMakefile = entries.contains {
                let lower = $0.lowercased()
                return lower == "makefile" || lower == "gnumakefile"
            }
            if hasMakefile && isTheosWorkspace(dir) {
                return dir
            }
        }

        if isTheosWorkspace(rootStd) {
            return rootStd
        }
        for dir in ancestorDirs where isTheosWorkspace(dir) {
            return dir
        }
        return nil
    }

    public func refreshLocalPackages(in workspaceRoot: URL) {
        let packagesDir = workspaceRoot.appendingPathComponent("packages", isDirectory: true)
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: packagesDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            downloadedArtifacts = []
            return
        }

        let valid = urls.compactMap { url -> TheosArtifactItem? in
            let lower = url.lastPathComponent.lowercased()
            guard lower.hasSuffix(".deb") || lower.hasSuffix(".dylib") || lower.hasSuffix(".zip") else {
                return nil
            }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return TheosArtifactItem(name: url.lastPathComponent, size: size, localURL: url)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        downloadedArtifacts = valid
    }
}
