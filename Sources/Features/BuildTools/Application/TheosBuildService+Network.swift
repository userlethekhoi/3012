import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - Resilient Networking Helpers
    nonisolated static func isMisconfiguredRootHost(_ rawURL: String) -> Bool {
        var candidate = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return false }
        if !candidate.contains("://") {
            candidate = "https://" + candidate
        }
        return URL(string: candidate)?.host?.lowercased() == "kaydus.xyz"
    }

    nonisolated private static func looksLikeUnexpectedHTML(data: Data, contentType: String?) -> Bool {
        if let contentType = contentType?.lowercased(),
           contentType.contains("text/html") || contentType.contains("application/xhtml") {
            return true
        }
        let head = String(decoding: data.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return head.hasPrefix("<!doctype html") || head.hasPrefix("<html")
    }

    nonisolated private static func looksLikeUnexpectedHTML(data: Data, response: HTTPURLResponse) -> Bool {
        looksLikeUnexpectedHTML(data: data, contentType: response.value(forHTTPHeaderField: "Content-Type"))
    }

    nonisolated static func makeEphemeralTheosSession(
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval,
        delegate: URLSessionDelegate? = nil
    ) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout
        let appVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "5.4.0"
        cfg.httpAdditionalHeaders = [
            "User-Agent": "3012/\(appVer) (iOS)",
            "Accept": "application/json, application/octet-stream;q=0.9, */*;q=0.8"
        ]
        return URLSession(
            configuration: cfg,
            delegate: delegate ?? TheosRedirectValidatingDelegate(),
            delegateQueue: nil
        )
    }

    nonisolated static func isTransientNetworkError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: nsErr.code) {
            case .networkConnectionLost,
                 .timedOut,
                 .cannotConnectToHost,
                 .cannotFindHost,
                 .dnsLookupFailed,
                 .notConnectedToInternet,
                 .secureConnectionFailed,
                 .cannotLoadFromNetwork:
                return true
            default:
                break
            }
        }
        return false
    }

    nonisolated static func isTransientGatewayStatus(_ statusCode: Int) -> Bool {
        statusCode == 502 || statusCode == 504 || (520...524).contains(statusCode)
    }

    private func candidateBaseURLs(for primary: URL) -> [URL] {
        if primary.host?.lowercased() == "kaydus.xyz", let def = URL(string: Self.defaultServerURL) {
            return [def]
        }
        return [primary]
    }

    func performTheosRequest(
        primaryBaseURL: URL,
        escapedPath: String,
        queryItems: [URLQueryItem] = [],
        method: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        bodyFileURL: URL? = nil,
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval,
        maxAttempts: Int,
        expectJSON: Bool = true,
        onRetry: ((Int, String) -> Void)? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse, usedBaseURL: URL) {
        let candidates = candidateBaseURLs(for: primaryBaseURL)
        let totalAttempts = max(1, maxAttempts)
        var lastError: Error = URLError(.cannotConnectToHost)

        for attempt in 1...totalAttempts {
            try Task.checkCancellation()
            let base = candidates[(attempt - 1) % candidates.count]
            guard let baseHost = base.host, !baseHost.isEmpty else {
                throw URLError(.badURL)
            }
            let hostAllowed = await Task.detached(priority: .userInitiated) {
                TheosRedirectValidatingDelegate.isAllowedRedirectHost(baseHost)
            }.value
            try Task.checkCancellation()
            guard hostAllowed else {
                throw NSError(
                    domain: "TheosBuildService",
                    code: -1003,
                    userInfo: [NSLocalizedDescriptionKey: "Blocked connection to link-local or cloud metadata address."]
                )
            }
            var rawBase = base.absoluteString
            while rawBase.hasSuffix("/") { rawBase.removeLast() }
            let cleanPath = escapedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let joined = cleanPath.isEmpty ? rawBase : "\(rawBase)/\(cleanPath)"

            let finalURL: URL
            if queryItems.isEmpty {
                guard let url = URL(string: joined) else {
                    throw URLError(.badURL)
                }
                finalURL = url
            } else {
                var comps = URLComponents(string: joined)
                comps?.queryItems = queryItems
                guard let url = comps?.url else {
                    throw URLError(.badURL)
                }
                finalURL = url
            }

            var req = URLRequest(url: finalURL)
            req.httpMethod = method
            req.timeoutInterval = requestTimeout
            req.assumesHTTP3Capable = false
            req.setValue("close", forHTTPHeaderField: "Connection")
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }

            var tempUploadURL: URL?
            let resolvedUploadURL: URL?
            if let bodyFileURL {
                resolvedUploadURL = bodyFileURL
            } else if let body {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("3012_up_\(UUID().uuidString).bin")
                try body.write(to: tmpURL, options: .atomic)
                tempUploadURL = tmpURL
                resolvedUploadURL = tmpURL
            } else {
                resolvedUploadURL = nil
            }
            defer {
                if let tempUploadURL {
                    try? FileManager.default.removeItem(at: tempUploadURL)
                }
            }

            let maxResponseBytes = 8 * 1024 * 1024
            let redirectDelegate = TheosRedirectValidatingDelegate()
            let uploadDelegate: TheosBoundedUploadDelegate? = resolvedUploadURL != nil
                ? TheosBoundedUploadDelegate(maxResponseBytes: maxResponseBytes, redirectDelegate: redirectDelegate)
                : nil
            let session = Self.makeEphemeralTheosSession(
                requestTimeout: requestTimeout,
                resourceTimeout: resourceTimeout,
                delegate: uploadDelegate ?? redirectDelegate
            )
            var sessionCompletedCleanly = false
            defer {
                if sessionCompletedCleanly {
                    session.finishTasksAndInvalidate()
                } else {
                    session.invalidateAndCancel()
                }
            }

            do {
                let (data, resp): (Data, URLResponse)
                if let resolvedUploadURL, let uploadDelegate {
                    try Task.checkCancellation()
                    (data, resp) = try await withTaskCancellationHandler {
                        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                            let uploadTask = session.uploadTask(with: req, fromFile: resolvedUploadURL)
                            uploadDelegate.attach(task: uploadTask, continuation: continuation)
                        }
                    } onCancel: {
                        uploadDelegate.cancel()
                    }
                } else {
                    let (asyncBytes, response) = try await session.bytes(for: req)
                    if response.expectedContentLength > Int64(maxResponseBytes) {
                        asyncBytes.task.cancel()
                        throw NSError(
                            domain: "TheosBuildService",
                            code: 413,
                            userInfo: [NSLocalizedDescriptionKey: "Build server response exceeds 8 MiB limit."]
                        )
                    }
                    var collected = Data()
                    if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxResponseBytes) {
                        collected.reserveCapacity(Int(response.expectedContentLength))
                    }
                    for try await byte in asyncBytes {
                        try Task.checkCancellation()
                        if collected.count >= maxResponseBytes {
                            asyncBytes.task.cancel()
                            throw NSError(
                                domain: "TheosBuildService",
                                code: 413,
                                userInfo: [NSLocalizedDescriptionKey: "Build server response exceeds 8 MiB limit."]
                            )
                        }
                        collected.append(byte)
                    }
                    (data, resp) = (collected, response)
                }
                let metricsVerified = await redirectDelegate.waitForMetricsIfNeeded()
                if !metricsVerified || redirectDelegate.didConnectToBlockedPeerIP {
                    throw NSError(
                        domain: "TheosBuildService",
                        code: -1003,
                        userInfo: [NSLocalizedDescriptionKey: "Blocked connection to link-local or cloud metadata address."]
                    )
                }
                guard let http = resp as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if expectJSON && Self.looksLikeUnexpectedHTML(data: data, response: http) {
                    let htmlErr = NSError(
                        domain: "TheosBuildService",
                        code: 502,
                        userInfo: [NSLocalizedDescriptionKey: "Máy chủ trả về HTML thay vì JSON API (hãy dùng https://build.kaydus.xyz)."]
                    )
                    lastError = htmlErr
                    if attempt < totalAttempts {
                        let nextBase = candidates[attempt % candidates.count]
                        onRetry?(attempt, nextBase.host ?? nextBase.absoluteString)
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 650_000_000)
                        continue
                    }
                    throw htmlErr
                }
                if Self.isTransientGatewayStatus(http.statusCode) && attempt < totalAttempts {
                    let nextBase = candidates[attempt % candidates.count]
                    onRetry?(attempt, nextBase.host ?? nextBase.absoluteString)
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 650_000_000)
                    continue
                }
                sessionCompletedCleanly = true
                return (data, http, base)
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                lastError = error
                if Self.isTransientNetworkError(error) && attempt < totalAttempts {
                    let nextBase = candidates[attempt % candidates.count]
                    onRetry?(attempt, nextBase.host ?? nextBase.absoluteString)
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 650_000_000)
                    continue
                }
                throw error
            }
        }
        throw lastError
    }

    func downloadTheosArtifactToFile(
        baseURL: URL,
        jobID: String,
        fileName: String,
        destinationURL: URL,
        workspaceRoot: URL,
        runner: CodeRunnerService
    ) async throws -> Bool {
        guard Self.isValidJobID(jobID),
              Self.isSafeSingleArtifactFileName(fileName) else {
            return false
        }
        let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let encodedFile = fileName.addingPercentEncoding(withAllowedCharacters: segmentAllowed),
              !encodedFile.isEmpty else {
            return false
        }
        var rawBase = baseURL.absoluteString
        while rawBase.hasSuffix("/") { rawBase.removeLast() }
        guard let url = URL(string: "\(rawBase)/v1/builds/\(jobID)/files/\(encodedFile)"),
              let baseHost = url.host,
              !baseHost.isEmpty else {
            return false
        }
        let hostAllowed = await Task.detached(priority: .userInitiated) {
            TheosRedirectValidatingDelegate.isAllowedRedirectHost(baseHost)
        }.value
        try Task.checkCancellation()
        guard hostAllowed else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1003,
                userInfo: [NSLocalizedDescriptionKey: "Blocked connection to link-local or cloud metadata address."]
            )
        }

        let maxAttempts = 4
        var lastError: Error = URLError(.cannotConnectToHost)

        for attempt in 1...maxAttempts {
            try Task.checkCancellation()
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 75
            req.assumesHTTP3Capable = false
            req.setValue(deviceID, forHTTPHeaderField: "X-Device-ID")
            req.setValue("close", forHTTPHeaderField: "Connection")

            let stagingURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("3012_theos_dl_\(UUID().uuidString).tmp")
            var movedToDestination = false
            defer {
                if !movedToDestination {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
            }

            let dlDelegate = TheosBoundedDownloadDelegate(
                maxBytes: Self.maxArtifactDownloadBytes,
                stagingURL: stagingURL
            )
            let session = Self.makeEphemeralTheosSession(
                requestTimeout: 75,
                resourceTimeout: 180,
                delegate: dlDelegate
            )
            var sessionCompletedCleanly = false
            defer {
                if sessionCompletedCleanly {
                    session.finishTasksAndInvalidate()
                } else {
                    session.invalidateAndCancel()
                }
            }

            do {
                try Task.checkCancellation()
                let outcome = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TheosBoundedDownloadDelegate.Outcome, Error>) in
                        let downloadTask = session.downloadTask(with: req)
                        dlDelegate.attach(task: downloadTask, continuation: continuation)
                    }
                } onCancel: {
                    dlDelegate.cancel()
                }

                switch outcome {
                case .exceededSizeLimit:
                    appendLog("\n[3012] File \(fileName) vượt quá giới hạn tải về 100 MiB.\n", runner: runner)
                    return false

                case .downloaded(let statusCode, let contentType, let downloadedTmp):
                    if Self.isTransientGatewayStatus(statusCode) && attempt < maxAttempts {
                        buildStatusText = "Đang thử tải lại \(fileName) (\(attempt + 1)/\(maxAttempts))..."
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 650_000_000)
                        continue
                    }

                    guard statusCode == 200 else {
                        appendLog("\n[3012] Không tải được \(fileName) (HTTP \(statusCode)).\n", runner: runner)
                        return false
                    }

                    let actualSize = (try? FileManager.default.attributesOfItem(atPath: downloadedTmp.path)[.size] as? NSNumber)?.int64Value ?? 0
                    guard actualSize <= Self.maxArtifactDownloadBytes else {
                        appendLog("\n[3012] File \(fileName) vượt quá giới hạn tải về 100 MiB.\n", runner: runner)
                        return false
                    }

                    var headData = Data()
                    if let fh = try? FileHandle(forReadingFrom: downloadedTmp) {
                        headData = (try? fh.read(upToCount: 256)) ?? Data()
                        try? fh.close()
                    }
                    if Self.looksLikeUnexpectedHTML(data: headData, contentType: contentType) {
                        appendLog("\n[3012] Máy chủ trả về trang HTML thay vì file \(fileName).\n", runner: runner)
                        return false
                    }

                    let fm = FileManager.default
                    let targetParent = destinationURL.deletingLastPathComponent()
                    let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
                    var parentStat = Darwin.stat()
                    guard Darwin.lstat(targetParent.path, &parentStat) == 0,
                          (UInt32(parentStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR),
                          Self.isCanonicalPathInside(targetParent, canonicalRoot: canonRoot),
                          Self.isSafeExistingFileOrAbsent(destinationURL),
                          Self.isCanonicalPathInside(destinationURL, canonicalRoot: canonRoot) else {
                        appendLog("\n[3012] Từ chối ghi \(fileName): đường dẫn đích chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
                        return false
                    }
                    if fm.fileExists(atPath: destinationURL.path) {
                        try? fm.removeItem(at: destinationURL)
                    }
                    try fm.moveItem(at: downloadedTmp, to: destinationURL)
                    movedToDestination = true
                    sessionCompletedCleanly = true
                    return true
                }
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                lastError = error
                if Self.isTransientNetworkError(error) && attempt < maxAttempts {
                    buildStatusText = "Đang thử tải lại \(fileName) (\(attempt + 1)/\(maxAttempts))..."
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 650_000_000)
                    continue
                }
                throw error
            }
        }
        throw lastError
    }
}
