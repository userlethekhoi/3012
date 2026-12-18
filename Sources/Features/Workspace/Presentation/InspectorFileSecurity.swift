import Darwin
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Shared Safe File Access Helpers for File Inspectors

enum InspectorFileSecurity {
    static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "p12", "pfx", "cer", "crt", "der", "p8",
        "key", "mobileprovision", "provisionprofile", "keystore", "jks", "exe", "dll",
        "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static let rasterImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp"
    ]

    @MainActor
    static func resolveExistingSafeFile(
        relativePath: String,
        workspace: WorkspaceManager
    ) -> (url: URL, relativePath: String)? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned) else {
            return nil
        }

        let candidate = workspace.rootURL.appendingPathComponent(cleaned)
        guard FileManager.default.fileExists(atPath: candidate.path),
              let vals = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              vals.isRegularFile == true,
              vals.isSymbolicLink != true else {
            return nil
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(candidate)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return nil
        }

        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return nil
        }
        return (candidate, resolvedRel)
    }

    @MainActor
    static func resolveSafeOutputFile(
        relativePath: String,
        workspace: WorkspaceManager
    ) -> (url: URL, relativePath: String)? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned) else {
            return nil
        }
        guard let target = try? ProjectFileAccess.target(cleaned, root: workspace.rootURL) else {
            return nil
        }

        let fm = FileManager.default
        if let targetAttrs = try? fm.attributesOfItem(atPath: target.path),
           (targetAttrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            return nil
        }

        var ancestor = target
        var suffix: [String] = []
        while !fm.fileExists(atPath: ancestor.path) {
            if let attrs = try? fm.attributesOfItem(atPath: ancestor.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                return nil
            }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return nil }
            ancestor = parent
        }

        var resolvedURL = URL(fileURLWithPath: WorkspaceManager.canonicalPath(ancestor))
        for component in suffix {
            resolvedURL.appendPathComponent(component)
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let resolvedCanon = resolvedURL.standardizedFileURL.path
        guard resolvedCanon.hasPrefix(rootPrefix) else {
            return nil
        }

        let resolvedRel = String(resolvedCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return nil
        }
        return (target, resolvedRel)
    }

    @MainActor
    static func listSafeWorkspaceFiles(
        workspace: WorkspaceManager,
        includeBinaries: Bool
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        for tab in workspace.openTabs where !tab.isReadOnlyLargeFile {
            guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            if !includeBinaries && binaryExtensions.contains(tab.fileURL.pathExtension.lowercased()) {
                continue
            }
            if seen.insert(rel).inserted {
                result.append(rel)
            }
        }

        for url in workspace.flattenFiles(in: workspace.fileTree) {
            guard let rel = workspace.relativePathIfInsideRoot(url),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            if !includeBinaries && binaryExtensions.contains(url.pathExtension.lowercased()) {
                continue
            }
            if seen.insert(rel).inserted {
                result.append(rel)
            }
        }

        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func readBoundedData(at url: URL, maxBytes: Int) -> (data: Data, totalBytes: Int)? {
        guard maxBytes > 0 else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            return nil
        }

        var chunk = Data()
        if st.st_size > 0 {
            chunk.reserveCapacity(Int(min(st.st_size, Int64(maxBytes))))
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while chunk.count < maxBytes {
            let toRead = min(buffer.count, maxBytes - chunk.count)
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                chunk.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        let totalBytes = max(Int(clamping: st.st_size), chunk.count)
        return (chunk, totalBytes)
    }

    static func uniqueExportRelativePath(
        stem: String,
        suffix: String,
        ext: String,
        directory: String,
        workspaceRoot: URL
    ) -> String {
        let cleanStem = stem.isEmpty ? "asset" : stem
        let prefix = directory.isEmpty ? "" : "\(directory)/"
        let firstCandidate = "\(prefix)\(cleanStem)\(suffix).\(ext)"
        if !FileManager.default.fileExists(atPath: workspaceRoot.appendingPathComponent(firstCandidate).path) {
            return firstCandidate
        }
        for index in 2...99 {
            let candidate = "\(prefix)\(cleanStem)\(suffix)_\(index).\(ext)"
            if !FileManager.default.fileExists(atPath: workspaceRoot.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        let fallbackToken = String(UUID().uuidString.prefix(8)).lowercased()
        return "\(prefix)\(cleanStem)\(suffix)_\(fallbackToken).\(ext)"
    }

    static func humanReadableByteCount(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KiB", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.2f MiB", mb)
    }

    static func detectMagicSignature(in data: Data) -> String {
        let bytes = [UInt8](data.prefix(16))
        guard !bytes.isEmpty else { return "Empty" }
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "PNG Image"
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "JPEG Image"
        }
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
            return "GIF Image"
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return "WebP Image"
        }
        if bytes.count >= 4 && bytes[0] == 0x00 && bytes[1] == 0x61 && bytes[2] == 0x73 && bytes[3] == 0x6D {
            return "WebAssembly (.wasm)"
        }
        if bytes.count >= 4 && bytes[0] == 0x7F && bytes[1] == 0x45 && bytes[2] == 0x4C && bytes[3] == 0x46 {
            return "ELF Binary"
        }
        if bytes.count >= 4 {
            let magic = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            if magic == 0xFEEDFACF || magic == 0xCFFAEDFE || magic == 0xFEEDFACE || magic == 0xCEFAEDFE || magic == 0xCAFEBABE {
                return "Mach-O / Universal Binary"
            }
        }
        if bytes.count >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04 {
            return "ZIP / IPA Archive"
        }
        if bytes.count >= 4 && bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46 {
            return "PDF Document"
        }
        if bytes.count >= 15, let prefixStr = String(bytes: bytes.prefix(15), encoding: .ascii), prefixStr == "SQLite format 3" {
            return "SQLite 3 Database"
        }
        if !bytes.contains(0), String(data: data.prefix(256), encoding: .utf8) != nil {
            return "UTF-8 Text"
        }
        return "Raw Binary"
    }
}
