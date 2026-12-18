import Darwin
import Foundation

// MARK: - Background Scan Result Envelopes

struct WorkspaceSecretScanOutcome: Sendable {
    let scannedFileCount: Int
    let findings: [SecretFinding]
}

struct WorkspaceManifestDiscoveryOutcome: Sendable {
    let manifestPaths: [String]
    let dependencies: [DependencySpec]
}

// MARK: - Non-Actor Background Filesystem & Network Helpers

enum SecurityVaultScannerHelper {
    static let ignoredDirectoryNames: Set<String> = [
        ".git", "node_modules", ".build", "deriveddata", "pods",
        ".3012", ".3012meta", ".externalmirror", ".ds_store", "__macosx",
        ".venv", "venv", "target", ".next", ".nuxt", ".cache", ".gradle", ".theos"
    ]

    static let binaryFileExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static func lstatFileType(_ path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        lstatFileType(path) == UInt32(S_IFLNK)
    }

    static func isRegularNonSymlinkFile(atPath path: String, maxBytes: Int64? = nil) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { return false }
        if let maxBytes, st.st_size > maxBytes {
            return false
        }
        return true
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

    static func readBoundedUTF8File(at url: URL, maxBytes: Int) -> String? {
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
              data.count <= maxBytes else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func scanWorkspace(root: URL, rootCanon: String) -> WorkspaceSecretScanOutcome {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return WorkspaceSecretScanOutcome(scannedFileCount: 0, findings: [])
        }

        let maxVisitedEntries = 5_000
        let maxFiles = 500
        let maxFileBytes = 512 * 1024
        var visited = 0
        var collected: [(relativePath: String, content: String)] = []

        for case let url as URL in enumerator {
            if Task.isCancelled || collected.count >= maxFiles { break }
            visited += 1
            if visited > maxVisitedEntries { break }
            guard let fileType = lstatFileType(url.path) else { continue }
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name.lowercased()) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }

            let isSensitive = AgentContextSecretGuard.isSensitivePath(rel)
            let ext = url.pathExtension.lowercased()
            if !isSensitive && binaryFileExtensions.contains(ext) {
                continue
            }

            if let text = readBoundedUTF8File(at: url, maxBytes: maxFileBytes) {
                collected.append((relativePath: rel, content: text))
            } else if isSensitive && isRegularNonSymlinkFile(atPath: url.path) {
                collected.append((relativePath: rel, content: ""))
            }
        }

        let findings = PreCommitSecretScanner.scanFiles(collected, maxFindings: 200)
        return WorkspaceSecretScanOutcome(scannedFileCount: collected.count, findings: findings)
    }

    static func discoverManifests(root: URL, rootCanon: String) -> WorkspaceManifestDiscoveryOutcome {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return WorkspaceManifestDiscoveryOutcome(manifestPaths: [], dependencies: [])
        }

        let maxVisitedEntries = 2_000
        let maxManifests = 40
        let maxFileBytes = 512 * 1024
        var visited = 0
        var manifestPaths: [String] = []
        var allDeps: [DependencySpec] = []
        var seenDepIDs: Set<String> = []

        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            visited += 1
            if visited > maxVisitedEntries || manifestPaths.count >= maxManifests { break }
            guard let fileType = lstatFileType(url.path) else { continue }
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name.lowercased()) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }
            guard DependencyAuditCore.supportedManifestFilenames.contains(name) else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root),
                  let content = readBoundedUTF8File(at: url, maxBytes: maxFileBytes) else {
                continue
            }

            manifestPaths.append(rel)
            let specs = DependencyAuditCore.parseManifest(filename: name, content: content, sourceFile: rel)
            for spec in specs {
                if seenDepIDs.insert(spec.id).inserted {
                    allDeps.append(spec)
                }
            }
        }

        manifestPaths.sort()
        return WorkspaceManifestDiscoveryOutcome(manifestPaths: manifestPaths, dependencies: allDeps)
    }

    private static func readBoundedBytes(
        from asyncBytes: URLSession.AsyncBytes,
        expectedLength: Int64,
        maxBytes: Int
    ) async throws -> Data {
        try Task.checkCancellation()
        if expectedLength > Int64(maxBytes) {
            asyncBytes.task.cancel()
            throw OSVBoundedFetchError.responseTooLarge(maxBytes)
        }
        var buffer = Data()
        buffer.reserveCapacity(min(maxBytes, 65_536))
        for try await byte in asyncBytes {
            if Task.isCancelled {
                asyncBytes.task.cancel()
                throw CancellationError()
            }
            if buffer.count >= maxBytes {
                asyncBytes.task.cancel()
                throw OSVBoundedFetchError.responseTooLarge(maxBytes)
            }
            buffer.append(byte)
        }
        return buffer
    }

    static func auditOSVBatchWithHydration(
        url: URL,
        body: Data,
        dependencies: [DependencySpec]
    ) async throws -> OSVAuditOutcome {
        guard OSVRedirectSanitizerDelegate.isAllowedOSVURL(url),
              let initialHost = url.host else {
            throw OSVBoundedFetchError.unsafeRemoteHost(url.host ?? "invalid-url")
        }
        let initialPort = url.port ?? 443
        let resolvedPublic = await Task.detached(priority: .userInitiated) {
            OSVRedirectSanitizerDelegate.resolveAndValidatePublicHost(initialHost, port: initialPort)
        }.value
        try Task.checkCancellation()
        guard resolvedPublic else {
            throw OSVBoundedFetchError.unsafeRemoteHost(initialHost)
        }

        let batchMaxBytes = 4 * 1024 * 1024
        let detailMaxBytes = 256 * 1024

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        let delegate = OSVRedirectSanitizerDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var completedNormally = false
        defer {
            if completedNormally {
                session.finishTasksAndInvalidate()
            } else {
                session.invalidateAndCancel()
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("3012-Mobile-IDE/6.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = body

        let (batchBytes, batchResponse) = try await session.bytes(for: req)
        let batchTaskID = batchBytes.task.taskIdentifier
        guard OSVRedirectSanitizerDelegate.isAllowedOSVURL(batchResponse.url) else {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            throw OSVBoundedFetchError.unsafeRemoteHost(batchResponse.url?.host ?? initialHost)
        }
        let statusCode = (batchResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            return .httpError(statusCode)
        }

        let batchData: Data
        do {
            batchData = try await readBoundedBytes(
                from: batchBytes,
                expectedLength: batchResponse.expectedContentLength,
                maxBytes: batchMaxBytes
            )
        } catch OSVBoundedFetchError.responseTooLarge(let limit) {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            return .responseTooLarge(limit)
        } catch {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            throw error
        }

        try Task.checkCancellation()
        let batchMetricsVerified = await delegate.waitForMetricsIfNeeded(for: batchTaskID)
        let batchBlocked = !batchMetricsVerified || delegate.didConnectToNonPublicIP(for: batchTaskID)
        let batchBlockedIP = delegate.blockedPeerIP(for: batchTaskID)
        delegate.clearTaskState(for: batchTaskID)
        if batchBlocked {
            batchBytes.task.cancel()
            throw OSVBoundedFetchError.unsafeRemoteHost(batchBlockedIP ?? initialHost)
        }

        guard let initialVulns = DependencyAuditCore.parseOSVQueryBatchResponseStrict(
            batchData,
            dependencies: dependencies
        ) else {
            return .invalidPayload
        }

        // Hydrate up to 20 unique advisories whose `/v1/querybatch` entries omitted summaries
        var idsToHydrate: [String] = []
        var seenHydrateIDs: Set<String> = []
        for vuln in initialVulns where vuln.summary.isEmpty {
            if seenHydrateIDs.insert(vuln.advisoryID).inserted {
                idsToHydrate.append(vuln.advisoryID)
                if idsToHydrate.count >= 20 { break }
            }
        }

        var detailCache: [String: Data] = [:]
        for advisoryID in idsToHydrate {
            if Task.isCancelled { break }
            guard let detailURLStr = DependencyAuditCore.buildOSVVulnDetailURLString(advisoryID: advisoryID),
                  let detailURL = URL(string: detailURLStr),
                  OSVRedirectSanitizerDelegate.isAllowedOSVURL(detailURL) else {
                continue
            }
            var detailReq = URLRequest(url: detailURL)
            detailReq.httpMethod = "GET"
            detailReq.setValue("application/json", forHTTPHeaderField: "Accept")
            detailReq.setValue("3012-Mobile-IDE/6.0", forHTTPHeaderField: "User-Agent")

            do {
                let (dBytes, dResp) = try await session.bytes(for: detailReq)
                let detailTaskID = dBytes.task.taskIdentifier
                guard OSVRedirectSanitizerDelegate.isAllowedOSVURL(dResp.url),
                      let dHTTP = dResp as? HTTPURLResponse,
                      (200...299).contains(dHTTP.statusCode) else {
                    dBytes.task.cancel()
                    delegate.clearTaskState(for: detailTaskID)
                    continue
                }
                let dData: Data
                do {
                    dData = try await readBoundedBytes(
                        from: dBytes,
                        expectedLength: dResp.expectedContentLength,
                        maxBytes: detailMaxBytes
                    )
                } catch {
                    dBytes.task.cancel()
                    delegate.clearTaskState(for: detailTaskID)
                    continue
                }
                let detailMetricsVerified = await delegate.waitForMetricsIfNeeded(for: detailTaskID)
                let detailBlocked = !detailMetricsVerified || delegate.didConnectToNonPublicIP(for: detailTaskID)
                delegate.clearTaskState(for: detailTaskID)
                if detailBlocked {
                    dBytes.task.cancel()
                    continue
                }
                detailCache[advisoryID] = dData
            } catch {
                continue
            }
        }

        let enriched = initialVulns.map { vuln -> DependencyVulnerability in
            if let detailData = detailCache[vuln.advisoryID] {
                return DependencyAuditCore.enrichVulnerability(vuln, withDetailData: detailData)
            }
            return vuln
        }.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            if lhs.packageName.lowercased() != rhs.packageName.lowercased() {
                return lhs.packageName.lowercased() < rhs.packageName.lowercased()
            }
            return lhs.advisoryID < rhs.advisoryID
        }

        if !Task.isCancelled {
            completedNormally = true
        }
        return .success(enriched)
    }

    static func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
        guard targetLine > 1 else { return 0 }
        let ns = text as NSString
        var currentLine = 1
        var offset = 0
        while offset < ns.length && currentLine < targetLine {
            let range = ns.range(of: "\n", options: [], range: NSRange(location: offset, length: ns.length - offset))
            if range.location == NSNotFound {
                return ns.length
            }
            offset = range.location + range.length
            currentLine += 1
        }
        return min(offset, ns.length)
    }
}
