import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension CodeIntelligenceService {
    // MARK: - Cross-File Workspace Symbol & Signature Indexer
    public func reindexWorkspaceFiles(_ fileURLs: [URL]) {
        workspaceIndexTask?.cancel()
        workspaceIndexGeneration &+= 1
        let generation = workspaceIndexGeneration
        let urls = Array(fileURLs.prefix(80))
        workspaceSymbols = []
        workspaceIndexTask = Task.detached(priority: .utility) { [weak self] () -> Void in
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            var collected: [WorkspaceIndexedSymbol] = []
            var seen = Set<String>()
            var bytesRead = 0
            for url in urls {
                guard !Task.isCancelled else { return }
                guard bytesRead < 8 * 1024 * 1024, collected.count < 10_000 else { break }
                if AgentContextSecretGuard.isSensitivePath(url.path)
                    || AgentContextSecretGuard.isSensitivePath(url.resolvingSymlinksInPath().path) {
                    continue
                }
                // Bound actual reads as well as metadata: files can grow during indexing.
                let content: String? = autoreleasepool {
                    guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                          info.isRegularFile == true, info.isSymbolicLink != true,
                          let size = info.fileSize, size <= 512_000,
                          let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? handle.close() }
                    guard let data = try? handle.read(upToCount: 512_001), data.count <= 512_000,
                          !data.contains(0) else { return nil }
                    bytesRead += data.count
                    return String(data: data, encoding: .utf8)
                }
                guard let content else { continue }
                let lang = CodeLanguage.detect(from: url, contentSample: String(content.prefix(600)))
                let docSyms = CodeIntelligenceService.extractSymbols(from: content, language: lang)
                guard !Task.isCancelled else { return }
                let fName = url.lastPathComponent
                for symbol in docSyms {
                    let key = "\(symbol.name)|\(url.path)"
                    if seen.insert(key).inserted {
                        let kind: CompletionKind = symbol.systemIcon == "function" ? .function : .type
                        collected.append(WorkspaceIndexedSymbol(name: symbol.name, signature: symbol.signature,
                                                               kind: kind, fileName: fName))
                    }
                    if collected.count >= 10_000 { break }
                }
            }
            let result = collected
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.workspaceIndexGeneration == generation else { return }
                self.workspaceSymbols = result
                self.workspaceIndexTask = nil
            }
        }
    }

    // MARK: - VS Code Dimmed Inline Ghost Preview Text Helper
    public static func ghostPreviewText(for candidate: CompletionCandidate, in text: String, cursor: Int) -> String? {
        let ns = text as NSString
        guard candidate.replaceRange.location >= 0,
              candidate.replaceRange.location <= ns.length,
              candidate.replaceRange.length >= 0,
              candidate.replaceRange.length <= ns.length - candidate.replaceRange.location,
              cursor == candidate.replaceRange.location + candidate.replaceRange.length else {
            return nil
        }

        func compactSingleLine(_ raw: String) -> String {
            let trimmed = raw.replacingOccurrences(of: #"\s*\n\s*"#, with: " ↵ ", options: .regularExpression)
            if trimmed.count > 68 {
                return String(trimmed.prefix(65)) + "..."
            }
            return trimmed
        }

        if candidate.replaceRange.length == 0 {
            let preview = compactSingleLine(candidate.insertText)
            return preview.isEmpty ? nil : preview
        }

        let typedPrefix = ns.substring(with: candidate.replaceRange)
        if let prefixRange = candidate.insertText.range(of: typedPrefix, options: [.caseInsensitive, .anchored]) {
            let remaining = String(candidate.insertText[prefixRange.upperBound...])
            let preview = compactSingleLine(remaining)
            return preview.isEmpty ? nil : preview
        }

        let fallback = compactSingleLine(candidate.insertText)
        return fallback.isEmpty ? nil : " → \(fallback)"
    }

    // MARK: - Embedded Web Block Detector (<style> -> CSS, <script> -> JS inside HTML/Vue/Svelte)
    static func safeUTF16Substring(in nsText: NSString, from start: Int, to end: Int) -> String {
        let len = nsText.length
        guard len > 0 else { return "" }
        let clampedStart = min(max(0, start), len)
        let clampedEnd = min(max(clampedStart, end), len)
        guard clampedEnd > clampedStart else { return "" }
        let rawRange = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        let safeRange = nsText.rangeOfComposedCharacterSequences(for: rawRange)
        guard safeRange.location != NSNotFound,
              safeRange.location >= 0,
              safeRange.location + safeRange.length <= len else {
            return ""
        }
        return nsText.substring(with: safeRange)
    }

    static func detectEmbeddedWebLanguage(nsText: NSString, cursor: Int, baseLanguage: CodeLanguage) -> CodeLanguage {
        let clampedCursor = min(max(0, cursor), nsText.length)
        guard [.html, .vue, .svelte, .astro].contains(baseLanguage), clampedCursor > 0 else {
            return baseLanguage
        }
        let lookbackStart = max(0, clampedCursor - 8000)
        let slice = safeUTF16Substring(in: nsText, from: lookbackStart, to: clampedCursor).lowercased()

        func isInside(tag: String) -> Bool {
            guard let openMatch = slice.range(of: "<\(tag)(?=\\s|>)", options: [.regularExpression, .backwards]) else {
                return false
            }
            let closeMatch = slice.range(of: "</\(tag)", options: [.backwards])
            if let closeMatch, closeMatch.upperBound > openMatch.upperBound {
                return false
            }
            return slice[openMatch.upperBound...].contains(">")
        }

        if isInside(tag: "style") {
            return .css
        }
        if isInside(tag: "script") {
            return .javascript
        }
        return baseLanguage
    }
}
