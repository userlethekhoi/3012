import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

enum EcosystemWorkspaceHelper {
    static let maxShowcaseFiles: Int = 600
    static let maxShowcaseVisitedEntries: Int = 5_000
    static let maxShowcaseFileBytes: Int = 512 * 1024

    static let extraIgnoredDirs: Set<String> = [
        ".ds_store", "__macosx", ".next", ".nuxt", ".cache", ".gradle", ".theos", "__pycache__"
    ]

    static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc",
        "dmg", "pkg", "p12", "pfx", "cer", "crt", "der", "p8", "key", "mobileprovision",
        "provisionprofile", "keystore", "jks"
    ]

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func isNonSymlinkDirectory(atPath path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in components {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkViaLstat(current.path) {
                return true
            }
        }
        return false
    }

    /// Atomic symlink-proof regular-file reader using `Darwin.open(O_RDONLY | O_NOFOLLOW | O_NONBLOCK)` + `fstat`.
    static func countLinesAtomically(at url: URL, maxBytes: Int) -> Int? {
        guard maxBytes > 0 && maxBytes < Int.max else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            return nil
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes,
              !data.contains(0) else {
            return nil
        }

        if data.isEmpty {
            return 0
        }
        var newlineCount = 0
        for byte in data where byte == 0x0A {
            newlineCount += 1
        }
        if data.last == 0x0A {
            return newlineCount
        }
        return newlineCount + 1
    }

    /// Atomic symlink-proof existing UTF-8 file reader for Checkpoint preparation (`O_NOFOLLOW | O_NONBLOCK`).
    /// Returns `nil` ONLY when the file does not exist (`ENOENT`); throws on symlinks (`ELOOP`), non-regular files,
    /// oversized files, binary payloads, or invalid UTF-8.
    static func readExistingUTF8TextAtomically(at url: URL, maxBytes: Int = 2 * 1024 * 1024) throws -> String? {
        guard maxBytes > 0 && maxBytes < Int.max else {
            throw ProjectAgentFailure.limit("Invalid file size bound")
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        guard st.st_size >= 0 && st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB: \(url.lastPathComponent)")
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes,
              !data.contains(0),
              let text = String(data: data, encoding: .utf8) else {
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB or is binary: \(url.lastPathComponent)")
        }
        return text
    }

    static func validateParentDirectoriesExistAsNonSymlinkDirs(
        forRelativePath relativePath: String,
        under root: URL
    ) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return true }
        var current = root
        for idx in 0..<(components.count - 1) {
            current = current.appendingPathComponent(String(components[idx]))
            if isSymbolicLinkViaLstat(current.path) {
                return false
            }
            if FileManager.default.fileExists(atPath: current.path)
                && !isNonSymlinkDirectory(atPath: current.path) {
                return false
            }
        }
        return true
    }

    static func scanWorkspaceForShowcase(root: URL, rootCanon: String) -> ShowcaseScanResult {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return ShowcaseScanResult(files: [], truncated: false)
        }

        var collected: [(relativePath: String, lineCount: Int)] = []
        var visited = 0
        var truncated = false

        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            if collected.count >= maxShowcaseFiles || visited >= maxShowcaseVisitedEntries {
                truncated = true
                break
            }
            visited += 1

            // Never call skipDescendants() on a symbolic link (Darwin enumerator skips the parent directory).
            if isSymbolicLinkViaLstat(url.path) {
                continue
            }

            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            let isRealDir = isNonSymlinkDirectory(atPath: url.path)
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDir = isRealDir || (vals?.isDirectory ?? false)

            if ShowcaseCardCore.ignoredShowcaseComponents.contains(lowerName)
                || extraIgnoredDirs.contains(lowerName)
                || lowerName.hasPrefix(".env") {
                if isRealDir {
                    enumerator.skipDescendants()
                }
                continue
            }
            if vals?.isSymbolicLink == true {
                continue
            }
            if isDir { continue }

            let ext = url.pathExtension.lowercased()
            if binaryExtensions.contains(ext) {
                continue
            }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard ShowcaseCardCore.isAllowedShowcaseRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }

            if let lines = countLinesAtomically(at: url, maxBytes: maxShowcaseFileBytes) {
                collected.append((relativePath: rel, lineCount: lines))
            }
        }

        return ShowcaseScanResult(files: collected, truncated: truncated)
    }
}

// MARK: - iOS 15 CoreGraphics 1200x630 Showcase Card Renderer (#42)

enum ShowcaseCardImageRenderer {
    private static let barPaletteHexes: [String] = [
        "#38BDF8", "#A78BFA", "#34D399", "#FBBF24", "#FB7185", "#94A3B8"
    ]

    /// Renders a crisp 1200x630 OpenGraph PNG card using iOS 15.0+ `UIGraphicsImageRenderer`.
    /// Must be invoked off-body and cached in `@State`.
    static func renderCardImage(
        stats: ProjectShowcaseStats,
        versionTag: String,
        tagline: String,
        accentHex: String
    ) -> UIImage {
        let canvasSize = CGSize(width: 600, height: 315)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0 // 600x315 @2x = exact 1200x630 PNG
        format.opaque = true

        let accentColor = UIColor(hexString: CommunityMarketplaceCore.isValidHexColor(accentHex) ? accentHex : "#38BDF8")
        let cleanVersion = versionTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let versionLabel = cleanVersion.isEmpty ? "v1.0.0" : String(cleanVersion.prefix(24))
        let cleanTagline = tagline.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTagline = cleanTagline.isEmpty
            ? "Built & shipped natively from 3012 Mobile IDE."
            : cleanTagline

        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let bounds = CGRect(origin: .zero, size: canvasSize)

            // 1. Deep gradient backdrop
            let bgColors = [
                UIColor(hexString: "#090D1A").cgColor,
                UIColor(hexString: "#111B33").cgColor,
                UIColor(hexString: "#0B1325").cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 0.55, 1.0]) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: canvasSize.width, y: canvasSize.height),
                    options: []
                )
            }

            // Accent ambient glow in upper right
            cg.saveGState()
            let glowColors = [
                accentColor.withAlphaComponent(0.28).cgColor,
                accentColor.withAlphaComponent(0.0).cgColor
            ] as CFArray
            if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1]) {
                cg.drawRadialGradient(
                    glow,
                    startCenter: CGPoint(x: 520, y: 45),
                    startRadius: 8,
                    endCenter: CGPoint(x: 520, y: 45),
                    endRadius: 210,
                    options: []
                )
            }
            cg.restoreGState()

            // 2. Inner glass card container
            let cardRect = bounds.insetBy(dx: 18, dy: 16)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 16)
            UIColor(hexString: "#0F172A").withAlphaComponent(0.84).setFill()
            cardPath.fill()
            UIColor.white.withAlphaComponent(0.14).setStroke()
            cardPath.lineWidth = 1.0
            cardPath.stroke()

            let padX: CGFloat = cardRect.minX + 24
            let contentWidth: CGFloat = cardRect.width - 48

            // 3. Top badge row
            let brandAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: accentColor
            ]
            let brandText = "3012 MOBILE IDE • SHOWCASE" as NSString
            let brandSize = brandText.size(withAttributes: brandAttrs)
            let brandPill = CGRect(x: padX, y: cardRect.minY + 18, width: brandSize.width + 18, height: 22)
            accentColor.withAlphaComponent(0.16).setFill()
            UIBezierPath(roundedRect: brandPill, cornerRadius: 11).fill()
            brandText.draw(at: CGPoint(x: brandPill.minX + 9, y: brandPill.minY + (22 - brandSize.height) / 2), withAttributes: brandAttrs)

            let verAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: UIColor(hexString: "#E2E8F0")
            ]
            let verText = versionLabel as NSString
            let verSize = verText.size(withAttributes: verAttrs)
            let verPill = CGRect(x: cardRect.maxX - 24 - (verSize.width + 18), y: cardRect.minY + 18, width: verSize.width + 18, height: 22)
            UIColor.white.withAlphaComponent(0.10).setFill()
            UIBezierPath(roundedRect: verPill, cornerRadius: 11).fill()
            verText.draw(at: CGPoint(x: verPill.minX + 9, y: verPill.minY + (22 - verSize.height) / 2), withAttributes: verAttrs)

            // 4. Project title & tagline
            let titlePara = NSMutableParagraphStyle()
            titlePara.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: titlePara
            ]
            (stats.projectName as NSString).draw(
                in: CGRect(x: padX, y: cardRect.minY + 50, width: contentWidth, height: 34),
                withAttributes: titleAttrs
            )

            let tagPara = NSMutableParagraphStyle()
            tagPara.lineBreakMode = .byTruncatingTail
            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: UIColor(hexString: "#CBD5E1"),
                .paragraphStyle: tagPara
            ]
            (resolvedTagline as NSString).draw(
                in: CGRect(x: padX, y: cardRect.minY + 86, width: contentWidth, height: 34),
                withAttributes: tagAttrs
            )

            // 5. Key metric pills
            let metrics: [(label: String, value: String)] = [
                ("FILES", "\(stats.totalFiles)"),
                ("LINES", formatLinesCompact(stats.totalLines)),
                ("STACK", "\(stats.languages.count)")
            ]
            let pillGap: CGFloat = 10
            let pillWidth: CGFloat = (contentWidth - pillGap * 2) / 3.0
            let pillY: CGFloat = cardRect.minY + 128

            for (idx, metric) in metrics.enumerated() {
                let rect = CGRect(x: padX + CGFloat(idx) * (pillWidth + pillGap), y: pillY, width: pillWidth, height: 48)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
                UIColor.white.withAlphaComponent(0.06).setFill()
                path.fill()
                UIColor.white.withAlphaComponent(0.10).setStroke()
                path.lineWidth = 0.75
                path.stroke()

                let lblAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                    .foregroundColor: UIColor(hexString: "#94A3B8")
                ]
                let valAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 17, weight: .bold),
                    .foregroundColor: UIColor.white
                ]
                (metric.label as NSString).draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 7), withAttributes: lblAttrs)
                (metric.value as NSString).draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 21), withAttributes: valAttrs)
            }

            // 6. Language proportion bar + legend
            let barY: CGFloat = cardRect.minY + 190
            let barRect = CGRect(x: padX, y: barY, width: contentWidth, height: 10)
            let barClip = UIBezierPath(roundedRect: barRect, cornerRadius: 5)
            cg.saveGState()
            barClip.addClip()
            UIColor.white.withAlphaComponent(0.08).setFill()
            cg.fill(barRect)

            let topLangs = Array(stats.languages.prefix(5))
            let stretchesFinalSegment = stats.languages.count <= 5
            var xCursor = barRect.minX
            for (idx, lang) in topLangs.enumerated() {
                let frac = CGFloat(min(100.0, max(0.0, lang.percentage)) / 100.0)
                let remainingW = max(0, barRect.maxX - xCursor)
                let segW: CGFloat
                if stretchesFinalSegment && idx == topLangs.count - 1 {
                    segW = remainingW
                } else {
                    segW = min(remainingW, max(2, barRect.width * frac))
                }
                if segW <= 0 { break }
                let segRect = CGRect(x: xCursor, y: barRect.minY, width: segW, height: barRect.height)
                let hex = barPaletteHexes[idx % barPaletteHexes.count]
                UIColor(hexString: hex).setFill()
                cg.fill(segRect)
                xCursor += segW
            }
            cg.restoreGState()

            var legendX = padX
            let legendY = barY + 18
            let legendAttrsBase: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: UIColor(hexString: "#E2E8F0")
            ]
            for (idx, lang) in topLangs.enumerated() {
                let text = "\(lang.language) \(String(format: "%.0f", lang.percentage))%" as NSString
                let size = text.size(withAttributes: legendAttrsBase)
                if legendX + 12 + size.width > cardRect.maxX - 24 { break }
                let dotRect = CGRect(x: legendX, y: legendY + 3, width: 7, height: 7)
                UIColor(hexString: barPaletteHexes[idx % barPaletteHexes.count]).setFill()
                UIBezierPath(ovalIn: dotRect).fill()
                text.draw(at: CGPoint(x: legendX + 11, y: legendY), withAttributes: legendAttrsBase)
                legendX += 24 + size.width
            }

            // 7. Footer bar
            let footerY = cardRect.maxY - 28
            UIColor.white.withAlphaComponent(0.10).setFill()
            cg.fill(CGRect(x: padX, y: footerY - 8, width: contentWidth, height: 0.75))

            let modulesPreview = stats.topLevelEntries.prefix(4).joined(separator: " • ")
            let leftFooter = (modulesPreview.isEmpty ? "Open-Core Mobile Workspace" : modulesPreview) as NSString
            let footerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: UIColor(hexString: "#94A3B8"),
                .paragraphStyle: titlePara
            ]
            leftFooter.draw(
                in: CGRect(x: padX, y: footerY, width: contentWidth * 0.68, height: 16),
                withAttributes: footerAttrs
            )

            let rightFooter = "3012 IDE • iOS" as NSString
            let rightAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: accentColor
            ]
            let rSize = rightFooter.size(withAttributes: rightAttrs)
            rightFooter.draw(at: CGPoint(x: cardRect.maxX - 24 - rSize.width, y: footerY), withAttributes: rightAttrs)
        }
    }

    private static func formatLinesCompact(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return "\(value)"
    }
}

// MARK: - Domain 8 Studio Sheet (#39-#42)

struct PendingSandboxProvision: Equatable {
    let brokerURL: String
    let template: SandboxTemplateKind
    let region: String
    let ttlMinutes: Int
}

struct PendingSandboxDestroy: Equatable {
    let brokerURL: String
    let session: CloudSandboxSession
}

struct PendingMarketplaceFile: Equatable, Sendable {
    let relativePath: String
    let content: String
}

enum PendingMarketplaceSuccessAction: Equatable {
    case skill(slashCommand: String, title: String, instruction: String, relativePath: String)
    case template(fileCount: Int, folderName: String)
}

struct PendingMarketplaceOverwrite: Equatable {
    let itemName: String
    let files: [PendingMarketplaceFile]
    let checkpointLabel: String
    let folderToVerify: String
    let expectedRootCanon: String
    let collidingPaths: [String]
    let successAction: PendingMarketplaceSuccessAction
}

enum EcosystemConfirmAlert: Equatable {
    case provisionSandbox(PendingSandboxProvision)
    case destroySandbox(PendingSandboxDestroy)
    case overwriteMarketplaceFiles(PendingMarketplaceOverwrite)

    var title: String {
        switch self {
        case .provisionSandbox:
            return L10n.tr("Khởi tạo Cloud Linux Sandbox?", "Provision Cloud Linux Sandbox?")
        case .destroySandbox:
            return L10n.tr("Hủy phiên Cloud Sandbox?", "Destroy Cloud Sandbox?")
        case .overwriteMarketplaceFiles:
            return L10n.tr("Ghi đè tệp đã tồn tại?", "Overwrite Existing Files?")
        }
    }

    var message: String {
        switch self {
        case .provisionSandbox(let bound):
            let host = URL(string: bound.brokerURL)?.host ?? bound.brokerURL
            return L10n.tr(
                "Gửi yêu cầu tạo phiên \(bound.template.displayName) tại vùng \(bound.region) (TTL \(bound.ttlMinutes) phút) tới broker \(host).",
                "Send a request to provision a {0} sandbox in region {1} (TTL {2}m) on broker {3}.", values: ["\(bound.template.displayName)", "\(bound.region)", "\(bound.ttlMinutes)", "\(host)"])
        case .destroySandbox(let bound):
            let host = URL(string: bound.brokerURL)?.host ?? bound.brokerURL
            return L10n.tr(
                "Phiên \(bound.session.id) sẽ bị chấm dứt và giải phóng trên máy chủ broker \(host).",
                "Sandbox {0} will be terminated on broker {1}.", values: ["\(bound.session.id)", "\(host)"])
        case .overwriteMarketplaceFiles(let pending):
            let previewLimit = 5
            let listed = pending.collidingPaths.prefix(previewLimit).joined(separator: "\n")
            let extraCount = pending.collidingPaths.count - previewLimit
            let suffix = extraCount > 0
                ? "\n" + L10n.tr("... và \(extraCount) tệp khác.", "... and {0} more file(s).", values: ["\(extraCount)"])
                : ""
            return L10n.tr(
                "Cài đặt '\(pending.itemName)' sẽ ghi đè \(pending.collidingPaths.count) tệp hiện có trong workspace (có tạo Checkpoint để hoàn tác):\n\(listed)\(suffix)",
                "Installing '{0}' will overwrite {1} existing workspace file(s) (an atomic Checkpoint will be created for undo):\n{2}{3}", values: ["\(pending.itemName)", "\(pending.collidingPaths.count)", "\(listed)", "\(suffix)"])
        }
    }
}
