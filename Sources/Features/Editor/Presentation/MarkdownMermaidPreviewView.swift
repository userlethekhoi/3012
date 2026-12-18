import Darwin
import SwiftUI
import UIKit
import WebKit

public struct MarkdownMermaidPreviewView: UIViewRepresentable {
    @Environment(\.appInteractions) var appInteractions
    public let markdown: String
    public let palette: IDEColorPalette
    public let baseDirectoryURL: URL?

    private static let maxInlinedLocalImages = 12
    private static let maxInlinedImageBytes = 4 * 1024 * 1024

    private struct InlinedImageCacheKey: Hashable, Sendable {
        let canonicalPath: String
        let mtime: TimeInterval
        let size: UInt64
    }

    private final class InlinedImageDataURICache: @unchecked Sendable {
        static let shared = InlinedImageDataURICache()

        private struct Entry {
            let dataURI: String
            let byteCost: Int
        }

        private let maxEntries = 24
        private let maxTotalBytes = 16 * 1024 * 1024
        private let lock = NSLock()
        private var entries: [InlinedImageCacheKey: Entry] = [:]
        private var order: [InlinedImageCacheKey] = []
        private var totalBytes: Int = 0

        func value(for key: InlinedImageCacheKey) -> String? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[key] else { return nil }
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
                order.append(key)
            }
            return entry.dataURI
        }

        func insert(_ dataURI: String, for key: InlinedImageCacheKey) {
            let cost = dataURI.utf8.count
            guard cost <= maxTotalBytes else { return }
            lock.lock()
            defer { lock.unlock() }

            if let existing = entries.removeValue(forKey: key) {
                totalBytes = max(0, totalBytes - existing.byteCost)
                if let idx = order.firstIndex(of: key) {
                    order.remove(at: idx)
                }
            }

            let staleKeys = order.filter { $0.canonicalPath == key.canonicalPath }
            for stale in staleKeys {
                if let removed = entries.removeValue(forKey: stale) {
                    totalBytes = max(0, totalBytes - removed.byteCost)
                }
                if let idx = order.firstIndex(of: stale) {
                    order.remove(at: idx)
                }
            }

            while !order.isEmpty && (entries.count >= maxEntries || totalBytes + cost > maxTotalBytes) {
                let oldest = order.removeFirst()
                if let removed = entries.removeValue(forKey: oldest) {
                    totalBytes = max(0, totalBytes - removed.byteCost)
                }
            }

            entries[key] = Entry(dataURI: dataURI, byteCost: cost)
            order.append(key)
            totalBytes += cost
        }
    }

    public init(markdown: String, palette: IDEColorPalette, baseDirectoryURL: URL? = nil) {
        self.markdown = markdown
        self.palette = palette
        self.baseDirectoryURL = baseDirectoryURL
    }

    public func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.interactions = appInteractions
        return coordinator
    }

    public func makeUIView(context: Context) -> WKWebView {
        let built = Self.buildHTML(markdown: markdown, palette: palette, baseDirectoryURL: baseDirectoryURL)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = built.hasMermaid
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(hexString: palette.editorBackground)
        webView.scrollView.backgroundColor = UIColor(hexString: palette.editorBackground)
        context.coordinator.lastMarkdown = markdown
        context.coordinator.lastPalette = palette
        context.coordinator.lastBaseURL = baseDirectoryURL
        context.coordinator.allowsJavaScriptForCurrentDocument = built.hasMermaid
        context.coordinator.isStartingLoad = true
        context.coordinator.pendingInitialLoads += 1
        context.coordinator.activeNavigation = webView.loadHTMLString(built.html, baseURL: nil)
        context.coordinator.isStartingLoad = false
        return webView
    }

    public func updateUIView(_ webView: WKWebView, context: Context) {
        webView.backgroundColor = UIColor(hexString: palette.editorBackground)
        webView.scrollView.backgroundColor = UIColor(hexString: palette.editorBackground)
        context.coordinator.scheduleUpdate(
            markdown: markdown,
            palette: palette,
            baseDirectoryURL: baseDirectoryURL,
            in: webView
        )
    }

    public static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelPendingUpdate()
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        coordinator.pendingInitialLoads = 0
        coordinator.activeNavigation = nil
        coordinator.isStartingLoad = false
    }

    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate {
        var interactions = AppInteractions.live
        var lastMarkdown: String? = nil
        var lastPalette: IDEColorPalette? = nil
        var lastBaseURL: URL? = nil
        var pendingMarkdown: String? = nil
        var pendingPalette: IDEColorPalette? = nil
        var pendingBaseURL: URL? = nil
        var pendingUpdateTask: Task<Void, Never>? = nil
        var pendingInitialLoads: Int = 0
        var allowsJavaScriptForCurrentDocument: Bool = false
        weak var activeNavigation: WKNavigation? = nil
        var isStartingLoad: Bool = false

        public override init() {
            super.init()
        }

        func cancelPendingUpdate() {
            pendingUpdateTask?.cancel()
            pendingUpdateTask = nil
            pendingMarkdown = nil
            pendingPalette = nil
            pendingBaseURL = nil
        }

        func scheduleUpdate(
            markdown: String,
            palette: IDEColorPalette,
            baseDirectoryURL: URL?,
            in webView: WKWebView
        ) {
            if lastMarkdown == markdown,
               lastPalette == palette,
               lastBaseURL == baseDirectoryURL {
                cancelPendingUpdate()
                return
            }
            if pendingUpdateTask != nil,
               pendingMarkdown == markdown,
               pendingPalette == palette,
               pendingBaseURL == baseDirectoryURL {
                return
            }
            cancelPendingUpdate()
            pendingMarkdown = markdown
            pendingPalette = palette
            pendingBaseURL = baseDirectoryURL
            pendingUpdateTask = Task { @MainActor [weak self, weak webView] in
                try? await Task.sleep(nanoseconds: 110_000_000)
                guard !Task.isCancelled, let self, let webView else { return }
                self.pendingUpdateTask = nil
                self.pendingMarkdown = nil
                self.pendingPalette = nil
                self.pendingBaseURL = nil
                self.loadImmediately(
                    markdown: markdown,
                    palette: palette,
                    baseDirectoryURL: baseDirectoryURL,
                    in: webView
                )
            }
        }

        func loadImmediately(
            markdown: String,
            palette: IDEColorPalette,
            baseDirectoryURL: URL?,
            in webView: WKWebView
        ) {
            let built = MarkdownMermaidPreviewView.buildHTML(
                markdown: markdown,
                palette: palette,
                baseDirectoryURL: baseDirectoryURL
            )
            webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = built.hasMermaid
            lastMarkdown = markdown
            lastPalette = palette
            lastBaseURL = baseDirectoryURL
            allowsJavaScriptForCurrentDocument = built.hasMermaid
            isStartingLoad = true
            pendingInitialLoads += 1
            activeNavigation = webView.loadHTMLString(built.html, baseURL: nil)
            isStartingLoad = false
        }

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            preferences.allowsContentJavaScript = allowsJavaScriptForCurrentDocument

            if navigationAction.navigationType == .other,
               navigationAction.targetFrame?.isMainFrame == true,
               pendingInitialLoads > 0 {
                let urlString = navigationAction.request.url?.absoluteString
                if urlString == nil || urlString == "about:blank" {
                    pendingInitialLoads = max(0, pendingInitialLoads - 1)
                    decisionHandler(.allow, preferences)
                    return
                }
            }

            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               AgentToolkitV3Core.isAllowedAgentHTTPURL(url.absoluteString, allowedLiveServerPort: nil) {
                Task { @MainActor in
                    guard !self.interactions.isLocked() else { return }
                    UIApplication.shared.open(url)
                }
                decisionHandler(.cancel, preferences)
                return
            }

            decisionHandler(.cancel, preferences)
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !isStartingLoad else { return }
            if activeNavigation == nil || navigation === activeNavigation {
                pendingInitialLoads = 0
                activeNavigation = nil
            }
        }

        public func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            guard !isStartingLoad else { return }
            if activeNavigation == nil || navigation === activeNavigation {
                pendingInitialLoads = 0
                activeNavigation = nil
            }
        }

        public func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            guard !isStartingLoad else { return }
            if activeNavigation == nil || navigation === activeNavigation {
                pendingInitialLoads = 0
                activeNavigation = nil
            }
        }
    }

    // MARK: - Lightweight Native Markdown + Mermaid HTML Compiler
    private static func safeCSSHexColor(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        guard chars.first == "#", (chars.count == 7 || chars.count == 9) else {
            return fallback
        }
        for ch in chars.dropFirst() {
            let isHex = (ch >= "0" && ch <= "9")
                || (ch >= "a" && ch <= "f")
                || (ch >= "A" && ch <= "F")
            if !isHex {
                return fallback
            }
        }
        return trimmed
    }

    private static func buildHTML(
        markdown: String,
        palette: IDEColorPalette,
        baseDirectoryURL: URL?
    ) -> (html: String, hasMermaid: Bool) {
        let rendered = convertMarkdownToHTML(markdown, baseDirectoryURL: baseDirectoryURL)
        let bodyHTML = rendered.html
        let hasMermaid = rendered.hasMermaid
        let mermaidTheme = palette.isDark ? "dark" : "default"

        let editorBg = safeCSSHexColor(palette.editorBackground, fallback: palette.isDark ? "#1E1E1E" : "#FFFFFF")
        let foreground = safeCSSHexColor(palette.foreground, fallback: palette.isDark ? "#D4D4D4" : "#1E1E1E")
        let currentLineBg = safeCSSHexColor(palette.currentLineBackground, fallback: palette.isDark ? "#2D2D30" : "#E5E7EB")
        let accent = safeCSSHexColor(palette.accent, fallback: "#007AFF")
        let functionColor = safeCSSHexColor(palette.function, fallback: palette.isDark ? "#DCDCAA" : "#795E26")
        let sidebarBg = safeCSSHexColor(palette.sidebarBackground, fallback: palette.isDark ? "#252526" : "#F3F4F6")
        let gutterFg = safeCSSHexColor(palette.gutterForeground, fallback: palette.isDark ? "#858585" : "#6B7280")

        let scriptNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let cspPolicy: String
        let mermaidScripts: String
        if hasMermaid {
            cspPolicy = "default-src 'none'; img-src data: https:; style-src 'unsafe-inline'; font-src 'none'; script-src 'nonce-\(scriptNonce)' https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.min.js; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none'; form-action 'none'; base-uri 'none';"
            mermaidScripts = """
              <script src="https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.min.js"></script>
              <script nonce="\(scriptNonce)">
                if (window.mermaid) {
                  mermaid.initialize({ startOnLoad: true, theme: "\(mermaidTheme)", securityLevel: "strict" });
                }
              </script>
            """
        } else {
            cspPolicy = "default-src 'none'; img-src data: https:; style-src 'unsafe-inline'; font-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none'; form-action 'none'; base-uri 'none';"
            mermaidScripts = ""
        }

        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <meta http-equiv="Content-Security-Policy" content="\(cspPolicy)" />
          <style>
            :root {
              color-scheme: \(palette.isDark ? "dark" : "light");
            }
            * { box-sizing: border-box; }
            body {
              margin: 0;
              padding: 18px 20px 40px 20px;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              font-size: 14.5px;
              line-height: 1.62;
              background: \(editorBg);
              color: \(foreground);
              word-wrap: break-word;
            }
            h1, h2, h3, h4 {
              margin-top: 1.2em;
              margin-bottom: 0.45em;
              line-height: 1.3;
              color: \(foreground);
            }
            h1 {
              font-size: 1.55em;
              padding-bottom: 0.25em;
              border-bottom: 1px solid \(currentLineBg);
            }
            h2 {
              font-size: 1.3em;
              padding-bottom: 0.2em;
              border-bottom: 1px solid \(currentLineBg);
            }
            h3 { font-size: 1.12em; }
            p { margin: 0.65em 0; }
            a { color: \(accent); text-decoration: none; }
            code {
              font-family: Menlo, ui-monospace, SFMono-Regular, monospace;
              font-size: 0.88em;
              background: \(currentLineBg);
              color: \(functionColor);
              padding: 2px 6px;
              border-radius: 5px;
            }
            pre {
              background: \(sidebarBg);
              border: 1px solid \(currentLineBg);
              border-radius: 9px;
              padding: 12px 14px;
              overflow-x: auto;
              margin: 0.85em 0;
            }
            pre code {
              background: transparent;
              color: \(foreground);
              padding: 0;
              font-size: 12.5px;
            }
            blockquote {
              margin: 0.8em 0;
              padding: 6px 14px;
              border-left: 3px solid \(accent);
              background: \(sidebarBg);
              border-radius: 0 6px 6px 0;
              color: \(gutterFg);
            }
            ul, ol { padding-left: 22px; margin: 0.6em 0; }
            li { margin: 0.25em 0; }
            hr {
              border: none;
              border-top: 1px solid \(currentLineBg);
              margin: 1.2em 0;
            }
            table {
              width: 100%;
              border-collapse: collapse;
              margin: 0.9em 0;
              font-size: 13px;
            }
            th, td {
              border: 1px solid \(currentLineBg);
              padding: 7px 10px;
              text-align: left;
            }
            th {
              background: \(sidebarBg);
              font-weight: 600;
            }
            .mermaid {
              background: \(sidebarBg);
              border: 1px solid \(currentLineBg);
              border-radius: 10px;
              padding: 12px;
              margin: 0.9em 0;
              overflow-x: auto;
              text-align: center;
            }
          </style>
        </head>
        <body>
          \(bodyHTML)
          \(mermaidScripts)
        </body>
        </html>
        """
        return (html, hasMermaid)
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func containsPathTraversal(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.contains("\\") || lower.contains("%2e%2e") || lower.contains("%5c") {
            return true
        }
        let decoded = path.removingPercentEncoding ?? path
        if decoded.contains("\\") || decoded.contains("\0") {
            return true
        }
        for candidate in [path, decoded] {
            let trimmedPath = candidate.split(separator: "?", maxSplits: 1).first.map(String.init) ?? candidate
            let noFrag = trimmedPath.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmedPath
            let segments = noFrag.split(separator: "/", omittingEmptySubsequences: false)
            if segments.contains("..") {
                return true
            }
        }
        return false
    }

    private static func inlineLocalRasterImageDataURI(
        relativePath rawRel: String,
        baseDirectoryURL: URL?,
        inlinedImageCount: inout Int
    ) -> String? {
        guard let baseDirectoryURL,
              inlinedImageCount < maxInlinedLocalImages else {
            return nil
        }

        let noQuery = rawRel.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawRel
        let noFrag = noQuery.split(separator: "#", maxSplits: 1).first.map(String.init) ?? noQuery
        let decoded = (noFrag.removingPercentEncoding ?? noFrag).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = decoded.hasPrefix("./") ? String(decoded.dropFirst(2)) : decoded

        guard !cleaned.isEmpty,
              !cleaned.hasPrefix("/"),
              !containsPathTraversal(cleaned),
              AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned),
              !WorkspaceManager.hasSymlinkInRelativeChain(cleaned, under: baseDirectoryURL) else {
            return nil
        }

        let candidate = baseDirectoryURL.appendingPathComponent(cleaned)
        let ext = candidate.pathExtension.lowercased()
        let mimeType: String
        switch ext {
        case "png": mimeType = "image/png"
        case "jpg", "jpeg": mimeType = "image/jpeg"
        case "gif": mimeType = "image/gif"
        case "webp": mimeType = "image/webp"
        default:
            return nil
        }

        var st = Darwin.stat()
        guard Darwin.lstat(candidate.path, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size > 0,
              st.st_size <= Int64(maxInlinedImageBytes) else {
            return nil
        }

        let baseCanon = WorkspaceManager.canonicalPath(baseDirectoryURL)
        let basePrefix = baseCanon == "/" ? "/" : baseCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(candidate)
        guard targetCanon.hasPrefix(basePrefix) else {
            return nil
        }
        let resolvedRel = String(targetCanon.dropFirst(basePrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel),
              !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
            return nil
        }

        let mtime = TimeInterval(st.st_mtimespec.tv_sec)
            + (TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0)
        let fileSize = UInt64(st.st_size)
        let cacheKey = InlinedImageCacheKey(
            canonicalPath: targetCanon,
            mtime: mtime,
            size: fileSize
        )
        if let cached = InlinedImageDataURICache.shared.value(for: cacheKey) {
            inlinedImageCount += 1
            return cached
        }

        let fd = Darwin.open(candidate.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { _ = Darwin.close(fd) }

        var fdStat = Darwin.stat()
        guard Darwin.fstat(fd, &fdStat) == 0,
              (UInt32(fdStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              fdStat.st_size > 0,
              fdStat.st_size <= Int64(maxInlinedImageBytes) else {
            return nil
        }

        let maxReadBytes = maxInlinedImageBytes + 1
        var data = Data()
        data.reserveCapacity(Int(min(fdStat.st_size, Int64(maxInlinedImageBytes))))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < maxReadBytes {
            let toRead = min(buffer.count, maxReadBytes - data.count)
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                data.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard !data.isEmpty,
              data.count <= maxInlinedImageBytes else {
            return nil
        }

        let dataURI = "data:\(mimeType);base64,\(data.base64EncodedString())"
        if UInt64(data.count) == fileSize,
           fdStat.st_ino == st.st_ino,
           fdStat.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec,
           fdStat.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec {
            InlinedImageDataURICache.shared.insert(dataURI, for: cacheKey)
        }
        inlinedImageCount += 1
        return dataURI
    }

    private static func sanitizeMarkdownURL(
        _ rawURL: String,
        isImage: Bool,
        baseDirectoryURL: URL?,
        inlinedImageCount: inout Int
    ) -> String? {
        let trimmedRaw = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else { return nil }

        // Reject raw or entity-escaped attribute/tag breakouts immediately
        let lowerRaw = trimmedRaw.lowercased()
        let forbiddenTokens = ["<", ">", "\"", "'", "`", "\\", "\0", "&lt;", "&gt;", "&quot;", "&#39;", "&#x"]
        for token in forbiddenTokens {
            if lowerRaw.contains(token) {
                return nil
            }
        }

        let unescaped = trimmedRaw
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !unescaped.isEmpty else { return nil }

        for scalar in unescaped.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F {
                return nil
            }
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return nil
            }
            if scalar == "<" || scalar == ">" || scalar == "\"" || scalar == "'" || scalar == "\\" {
                return nil
            }
        }

        if containsPathTraversal(unescaped) {
            return nil
        }

        let lower = unescaped.lowercased()
        if lower.hasPrefix("javascript:")
            || lower.hasPrefix("data:")
            || lower.hasPrefix("vbscript:")
            || lower.hasPrefix("file:")
            || lower.hasPrefix("blob:")
            || lower.hasPrefix("about:") {
            return nil
        }

        if lower.hasPrefix("//") {
            let promoted = "https:" + unescaped
            guard AgentToolkitV3Core.isAllowedAgentHTTPURL(promoted, allowedLiveServerPort: nil) else {
                return nil
            }
            return escapeHTML(promoted)
        }

        if let colonIdx = lower.firstIndex(of: ":"),
           !lower[..<colonIdx].contains("/"),
           !lower[..<colonIdx].contains("?"),
           !lower[..<colonIdx].contains("#") {
            let scheme = String(lower[..<colonIdx])
            if scheme == "https" || scheme == "http" {
                guard AgentToolkitV3Core.isAllowedAgentHTTPURL(unescaped, allowedLiveServerPort: nil) else {
                    return nil
                }
                return escapeHTML(unescaped)
            }
            return nil
        }

        if isImage {
            return inlineLocalRasterImageDataURI(
                relativePath: unescaped,
                baseDirectoryURL: baseDirectoryURL,
                inlinedImageCount: &inlinedImageCount
            )
        } else {
            // Only allow safe in-page fragment anchors for non-HTTP links
            if unescaped.hasPrefix("#"), unescaped.count > 1 {
                let fragment = unescaped.dropFirst()
                let isSafeFragment = fragment.unicodeScalars.allSatisfy { scalar in
                    (scalar.value >= 48 && scalar.value <= 57)
                    || (scalar.value >= 65 && scalar.value <= 90)
                    || (scalar.value >= 97 && scalar.value <= 122)
                    || scalar == "-" || scalar == "_" || scalar == "."
                }
                return isSafeFragment ? unescaped : nil
            }
            return nil
        }
    }

    private static func formatInline(
        _ raw: String,
        baseDirectoryURL: URL?,
        inlinedImageCount: inout Int
    ) -> String {
        let tokenSalt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let sanitizedInput = raw
            .replacingOccurrences(of: "\u{0001}", with: "")
            .replacingOccurrences(of: "\u{0002}", with: "")

        // Extract inline `code` spans before HTML escaping / emphasis / links so markdown syntax inside code is untouched.
        var codePlaceholders: [String] = []
        var working = sanitizedInput
        if let codeRx = try? NSRegularExpression(pattern: #"`([^`]+)`"#) {
            let matches = codeRx.matches(in: working, range: NSRange(location: 0, length: (working as NSString).length))
            let mutable = NSMutableString(string: working)
            for match in matches.reversed() {
                let codeContent = (working as NSString).substring(with: match.range(at: 1))
                let tokenIdx = codePlaceholders.count
                codePlaceholders.append(codeContent)
                mutable.replaceCharacters(in: match.range, with: "\u{0001}CODE_\(tokenSalt)_\(tokenIdx)\u{0002}")
            }
            working = mutable as String
        }

        var out = escapeHTML(working)
        // Bold **...**
        if let boldRx = try? NSRegularExpression(pattern: #"\*\*([^*]+)\*\*"#) {
            out = boldRx.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "<strong>$1</strong>")
        }
        // Italic *...*
        if let italicRx = try? NSRegularExpression(pattern: #"(?<!\*)\*([^*]+)\*(?!\*)"#) {
            out = italicRx.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "<em>$1</em>")
        }

        // Images ![alt](src): replace with opaque sentinel placeholders BEFORE running linkRx
        // so nested `[![alt](img)](link)` or crafted brackets cannot break out of HTML attributes.
        var imagePlaceholders: [String] = []
        if let imgRx = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)]+)\)"#) {
            let matches = imgRx.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length))
            let mutable = NSMutableString(string: out)
            let nsOut = out as NSString
            for match in matches.reversed() {
                let alt = nsOut.substring(with: match.range(at: 1))
                let src = nsOut.substring(with: match.range(at: 2))
                let renderedTag: String
                if let safeSrc = sanitizeMarkdownURL(
                    src,
                    isImage: true,
                    baseDirectoryURL: baseDirectoryURL,
                    inlinedImageCount: &inlinedImageCount
                ) {
                    renderedTag = "<img src=\"\(safeSrc)\" alt=\"\(alt)\" style=\"max-width:100%;border-radius:8px;margin:6px 0;\" />"
                } else {
                    renderedTag = alt
                }
                let tokenIdx = imagePlaceholders.count
                imagePlaceholders.append(renderedTag)
                mutable.replaceCharacters(in: match.range, with: "\u{0001}IMG_\(tokenSalt)_\(tokenIdx)\u{0002}")
            }
            out = mutable as String
        }

        // Links [label](url), validating URL scheme & attributes
        if let linkRx = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#) {
            let matches = linkRx.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length))
            let mutable = NSMutableString(string: out)
            let nsOut = out as NSString
            for match in matches.reversed() {
                let label = nsOut.substring(with: match.range(at: 1))
                let url = nsOut.substring(with: match.range(at: 2))
                let replacement: String
                if let safeURL = sanitizeMarkdownURL(
                    url,
                    isImage: false,
                    baseDirectoryURL: baseDirectoryURL,
                    inlinedImageCount: &inlinedImageCount
                ) {
                    replacement = "<a href=\"\(safeURL)\">\(label)</a>"
                } else {
                    replacement = label
                }
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
            out = mutable as String
        }

        for (idx, imageTag) in imagePlaceholders.enumerated() {
            out = out.replacingOccurrences(of: "\u{0001}IMG_\(tokenSalt)_\(idx)\u{0002}", with: imageTag)
        }
        for (idx, codeText) in codePlaceholders.enumerated() {
            out = out.replacingOccurrences(of: "\u{0001}CODE_\(tokenSalt)_\(idx)\u{0002}", with: "<code>\(escapeHTML(codeText))</code>")
        }
        return out
    }

    private static func convertMarkdownToHTML(
        _ md: String,
        baseDirectoryURL: URL?
    ) -> (html: String, hasMermaid: Bool) {
        let lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var html: [String] = []
        var inCodeFence = false
        var fenceLang = ""
        var fenceLines: [String] = []
        var inList = false
        var inTable = false
        var hasMermaid = false
        var inlinedImageCount = 0

        func closeOpenContainers() {
            if inList {
                html.append("</ul>")
                inList = false
            }
            if inTable {
                html.append("</tbody></table>")
                inTable = false
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                closeOpenContainers()
                if !inCodeFence {
                    inCodeFence = true
                    fenceLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                    fenceLines = []
                } else {
                    inCodeFence = false
                    let joined = fenceLines.joined(separator: "\n")
                    if fenceLang == "mermaid" {
                        hasMermaid = true
                        html.append("<div class=\"mermaid\">\(escapeHTML(joined))</div>")
                    } else {
                        html.append("<pre><code>\(escapeHTML(joined))</code></pre>")
                    }
                    fenceLang = ""
                    fenceLines = []
                }
                continue
            }

            if inCodeFence {
                fenceLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                closeOpenContainers()
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" {
                closeOpenContainers()
                html.append("<hr />")
                continue
            }

            // Headings
            if trimmed.hasPrefix("#### ") {
                closeOpenContainers()
                html.append("<h4>\(formatInline(String(trimmed.dropFirst(5)), baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</h4>")
                continue
            } else if trimmed.hasPrefix("### ") {
                closeOpenContainers()
                html.append("<h3>\(formatInline(String(trimmed.dropFirst(4)), baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</h3>")
                continue
            } else if trimmed.hasPrefix("## ") {
                closeOpenContainers()
                html.append("<h2>\(formatInline(String(trimmed.dropFirst(3)), baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</h2>")
                continue
            } else if trimmed.hasPrefix("# ") {
                closeOpenContainers()
                html.append("<h1>\(formatInline(String(trimmed.dropFirst(2)), baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</h1>")
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                closeOpenContainers()
                let quote = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                html.append("<blockquote>\(formatInline(quote, baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</blockquote>")
                continue
            }

            // Pipe Tables
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") {
                if inList {
                    html.append("</ul>")
                    inList = false
                }
                let cells = trimmed.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                let isSeparator = cells.allSatisfy { $0.allSatisfy { $0 == "-" || $0 == ":" } && !$0.isEmpty }
                if isSeparator {
                    continue
                }
                if !inTable {
                    inTable = true
                    let ths = cells.map { "<th>\(formatInline($0, baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</th>" }.joined()
                    html.append("<table><thead><tr>\(ths)</tr></thead><tbody>")
                } else {
                    let tds = cells.map { "<td>\(formatInline($0, baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</td>" }.joined()
                    html.append("<tr>\(tds)</tr>")
                }
                continue
            } else if inTable {
                html.append("</tbody></table>")
                inTable = false
            }

            // Bullet list
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if !inList {
                    inList = true
                    html.append("<ul>")
                }
                html.append("<li>\(formatInline(String(trimmed.dropFirst(2)), baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</li>")
                continue
            }

            closeOpenContainers()
            html.append("<p>\(formatInline(trimmed, baseDirectoryURL: baseDirectoryURL, inlinedImageCount: &inlinedImageCount))</p>")
        }

        if inCodeFence {
            html.append("<pre><code>\(escapeHTML(fenceLines.joined(separator: "\n")))</code></pre>")
        }
        closeOpenContainers()
        return (html.joined(separator: "\n"), hasMermaid)
    }
}
