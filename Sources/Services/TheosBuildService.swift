import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

public enum TheosBuildMode: String, CaseIterable, Identifiable, Codable {
    case communityServer = "communityServer"
    case directVPSTerminal = "directVPSTerminal"
    case privateSSHVPS = "privateSSHVPS"
    case offlineExport = "offlineExport"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .communityServer: return L10n.tr("Máy chủ 3012 Nhanh (Không cần VPS • Tới 300MB)", "3012 Fast Build Server (No VPS • Up to 300MB)")
        case .directVPSTerminal: return L10n.tr("Terminal Linux VPS Trực Tiếp (Không Gửi Lại Zip)", "Direct Linux VPS Terminal (Live Make / Zero Zip)")
        case .privateSSHVPS: return L10n.tr("VPS SSH Nền (Đồng Bộ Delta & Kéo .deb)", "Private SSH VPS (Delta Sync & Auto Pull)")
        case .offlineExport: return L10n.tr("Ngoại tuyến (.zip + GitHub Actions)", "Offline Export (.zip + GitHub Actions)")
        }
    }

    public var subtitle: String {
        switch self {
        case .communityServer: return L10n.tr("Đồng bộ delta SHA-256 (chỉ gửi file vừa sửa, giữ cache .theos, build trong vài giây)", "SHA-256 delta sync (uploads changed chunks only, keeps .theos cache for fast builds)")
        case .directVPSTerminal: return L10n.tr("Chạy make trực tiếp trong Terminal SSH VPS; giữ cache .theos hoặc sửa trực tiếp file trên VPS", "Runs make directly in live VPS SSH Terminal; keeps .theos cache or edits remote files live")
        case .privateSSHVPS: return L10n.tr("Chỉ tải file thay đổi qua SSH (SHA-256), giữ cache .theos và tự tải .deb về máy", "Uploads only changed files over SSH, keeps .theos cache and fetches .deb/.dylib")
        case .offlineExport: return L10n.tr("Tạo sẵn GitHub Actions workflow & đóng gói .zip sạch để tự build", "Generates GitHub Actions workflow & clean .zip archive")
        }
    }
}

public enum TheosPackageScheme: String, CaseIterable, Identifiable, Codable {
    case rootless = "rootless"
    case roothide = "roothide"
    case rootful = "rootful"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rootless: return L10n.tr("Rootless (/var/jb — iOS 15+ Dopamine/Palera1n)", "Rootless (/var/jb — iOS 15+ Dopamine/Palera1n)")
        case .roothide: return L10n.tr("RootHide (Ẩn Jailbreak)", "RootHide (Hide Jailbreak)")
        case .rootful: return L10n.tr("Rootful (iOS 14 trở xuống)", "Rootful (Legacy iOS 14 & below)")
        }
    }
}

public enum TheosTemplateKind: String, CaseIterable, Identifiable {
    case standardTweak = "standardTweak"
    case modMenuDylib = "modMenuDylib"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standardTweak: return L10n.tr("Logos Tweak (.x -> .deb / .dylib)", "Logos Tweak (.x -> .deb / .dylib)")
        case .modMenuDylib: return L10n.tr("Floating Mod Menu HUD (.xm + Objective-C++ UI -> .dylib / .deb)", "Floating Mod Menu HUD (.xm + Objective-C++ UI -> .dylib / .deb)")
        }
    }

    public var summary: String {
        switch self {
        case .standardTweak:
            return L10n.tr(
                "Makefile + Tweak.x + control + plist chuẩn Theos. Phù hợp tweak hệ thống hoặc app.",
                "Standard Theos Makefile + Tweak.x + control + plist. Ideal for system or app tweaks."
            )
        case .modMenuDylib:
            return L10n.tr(
                "Kèm cửa sổ HUD nổi kéo thả được (MenuOverlayView.h/.mm) với công tắc lưu trạng thái.",
                "Includes draggable floating HUD window (MenuOverlayView.h/.mm) with persistent toggles."
            )
        }
    }
}

public struct TheosArtifactItem: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let size: Int64
    public let localURL: URL

    public init(name: String, size: Int64, localURL: URL) {
        self.id = localURL.path
        self.name = name
        self.size = size
        self.localURL = localURL
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

private struct TheosBuildJobResponse: Decodable {
    struct FileEntry: Decodable {
        let name: String
        let size: Int64
    }

    let id: String
    let state: String
    let position: Int?
    let priorityBuild: Bool?
    let log: String?
    let logOffset: Int?
    let logTruncated: Bool?
    let exitCode: Int?
    let error: String?
    let files: [FileEntry]?
    let elapsed: Double?
}

private struct TheosServerErrorResponse: Decodable {
    let error: String?
    let message: String?
}

private struct TheosHealthResponse: Decodable {
    struct Limits: Decodable {
        let maxUploadMB: Int?
        let maxProjectMB: Int?
        let casBatchMB: Int?
        let timeoutSec: Int?
        let perDeviceHour: Int?
    }

    let ok: Bool
    let version: String?
    let casDelta: Bool?
    let queued: Int?
    let running: Int?
    let capacity: Int?
    let limits: Limits?
}

private struct TheosCASCheckResponse: Decodable {
    let ok: Bool?
    let missing: [String]
    let chunkMaxBytes: Int?
    let batchMaxBytes: Int?
    let maxProjectMB: Int?
}

private struct TheosMissingBlobsResponse: Decodable {
    let error: String?
    let missing: [String]?
    let message: String?
}

private struct CASManifestEntry: Encodable, Sendable {
    let path: String
    let size: Int64
    let chunks: [String]
    let exec: Bool
}

private struct CASManifestSubmission: Encodable {
    let projectName: String
    let scheme: String
    let clean: Bool
    let files: [CASManifestEntry]
}

private struct CASCachedFileRecord: Codable, Sendable {
    let size: Int64
    let mtimeMs: Int64
    let exec: Bool
    let chunks: [String]
}

private struct CASChunkLoc: Sendable {
    let fileURL: URL
    let offset: UInt64
    let length: Int
    let sha256Hex: String
    let sha256Raw: Data
}

private struct CASWorkspaceScan: Sendable {
    let projectName: String
    let totalBytes: Int64
    let files: [CASManifestEntry]
    let chunksByHash: [String: CASChunkLoc]
    let orderedUniqueHashes: [String]
    let cacheHits: Int
    let truncatedReason: String?
}

private final class TheosRedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let stateLock = NSLock()
    private var _didConnectToBlockedPeerIP = false
    private var _didFinishMetrics = false
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didConnectToBlockedPeerIP: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didConnectToBlockedPeerIP
    }

    private func hasFinishedMetrics() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didFinishMetrics
    }

    private func installMetricsWaiter(_ continuation: CheckedContinuation<Bool, Never>) -> WaiterInstallResult {
        stateLock.lock()
        if _didFinishMetrics {
            stateLock.unlock()
            return .alreadyFinished
        }
        if Task.isCancelled {
            stateLock.unlock()
            return .cancelled
        }
        _metricsWaiters.append(continuation)
        stateLock.unlock()
        return .installed
    }

    private func drainMetricsWaiters() {
        stateLock.lock()
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        let finished = _didFinishMetrics
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    private func recordMetricsCheck(blocked: Bool) {
        stateLock.lock()
        if blocked {
            _didConnectToBlockedPeerIP = true
        }
        _didFinishMetrics = true
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 500_000_000) async -> Bool {
        if hasFinishedMetrics() { return true }
        if Task.isCancelled { return hasFinishedMetrics() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters()
                    }
                case .alreadyFinished:
                    continuation.resume(returning: true)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        Self.validateRedirect(
            task: task,
            response: response,
            newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blocked = false
        for tx in metrics.transactionMetrics {
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if !Self.isAllowedPeerIPAddress(rawAddress) {
                blocked = true
                break
            }
        }
        if blocked {
            task.cancel()
        }
        recordMetricsCheck(blocked: blocked)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int
    }

    static func validateRedirect(
        task: URLSessionTask,
        response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              let targetScheme = targetURL.scheme?.lowercased(),
              targetScheme == "https" || targetScheme == "http",
              targetURL.user == nil,
              targetURL.password == nil,
              let rawTargetHost = targetURL.host,
              !rawTargetHost.isEmpty else {
            completionHandler(nil)
            return
        }

        let origURL = task.originalRequest?.url
        let prevURL = response.url
        let origScheme = origURL?.scheme?.lowercased()
        let prevScheme = prevURL?.scheme?.lowercased()
        if (origScheme == "https" || prevScheme == "https") && targetScheme != "https" {
            completionHandler(nil)
            return
        }

        guard isAllowedRedirectHost(rawTargetHost) else {
            completionHandler(nil)
            return
        }

        var sanitized = request
        let targetOrigin = normalizedOrigin(for: targetURL)
        let origOrigin = origURL.map(normalizedOrigin(for:))
        let prevOrigin = prevURL.map(normalizedOrigin(for:))
        let isCrossOrigin = (origOrigin != nil && origOrigin != targetOrigin)
            || (prevOrigin != nil && prevOrigin != targetOrigin)
        if isCrossOrigin {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                completionHandler(nil)
                return
            }
            let sensitive: Set<String> = ["x-device-id", "x-3012-pro-token", "authorization", "cookie"]
            if let headers = sanitized.allHTTPHeaderFields {
                for key in headers.keys where sensitive.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "X-Device-ID")
            sanitized.setValue(nil, forHTTPHeaderField: "X-3012-Pro-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }

    private static func normalizedOrigin(for url: URL) -> Origin {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let defaultPort = (scheme == "https") ? 443 : 80
        let port = url.port ?? defaultPort
        return Origin(scheme: scheme, host: host, port: port)
    }

    private static func cleanHostLiteral(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIdx = host.firstIndex(of: "%") {
            host = String(host[..<zoneIdx])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func isBlockedMetadataOrLinkLocalIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        if b0 == 169 && b1 == 254 { return true } // 169.254.0.0/16 link-local & cloud metadata (169.254.169.254)
        if b0 == 0 { return true } // 0.0.0.0/8 unspecified
        if ip == 0x6464_64C8 { return true } // 100.100.100.200 cloud metadata
        return false
    }

    private static func isBlockedMetadataOrLinkLocalIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }
        if bytes.allSatisfy({ $0 == 0 }) { return true } // ::
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10 link-local
        // AWS IPv6 IMDS fd00:ec2::254
        if bytes[0] == 0xFD && bytes[1] == 0x00 && bytes[2] == 0x0E && bytes[3] == 0xC2
            && bytes[4..<14].allSatisfy({ $0 == 0 }) && bytes[14] == 0x02 && bytes[15] == 0x54 {
            return true
        }
        // IPv4-mapped IPv6 ::ffff:a.b.c.d
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-translated ::ffff:0:0:0/96 (SIIT)
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-compatible IPv6 ::a.b.c.d (::/96, preserving ::1 loopback for local self-hosted builds)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            let isLoopback = bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 1
            if !isLoopback {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // NAT64 local-use 64:ff9b:1::/48 (RFC 8215, block unconditionally) and well-known 64:ff9b::/96 (RFC 6052)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 {
                return true
            }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // 6to4 2002::/16 (embedded IPv4 in bytes 2..5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        return false
    }

    static func isAllowedPeerIPAddress(_ rawAddress: String) -> Bool {
        let clean = cleanHostLiteral(rawAddress)
        guard !clean.isEmpty else { return false }
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, clean, &v4) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, clean, &v6) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv6(v6)
        }
        return false
    }

    static func isAllowedRedirectHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return false }
        if host == "metadata.google.internal"
            || host == "metadata.goog"
            || host.hasSuffix(".metadata.google.internal")
            || host.hasSuffix(".metadata.goog")
            || host == "metadata"
            || host == "instance-data" {
            return false
        }

        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv6(v6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(host, nil, &hints, &resultPtr)
        guard status == 0, let first = resultPtr else { return false }
        defer { Darwin.freeaddrinfo(first) }

        var resolvedCount = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { return false }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                if isBlockedMetadataOrLinkLocalIPv4(sin.sin_addr) { return false }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                if isBlockedMetadataOrLinkLocalIPv6(sin6.sin6_addr) { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }
}

private final class TheosBoundedUploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxResponseBytes: Int
    let redirectDelegate: TheosRedirectValidatingDelegate
    private let lock = NSLock()
    private var response: URLResponse?
    private var buffer = Data()
    private var exceededLimit = false
    private var isResolved = false
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var pendingResult: Result<(Data, URLResponse), Error>?
    private weak var activeTask: URLSessionUploadTask?

    init(maxResponseBytes: Int, redirectDelegate: TheosRedirectValidatingDelegate) {
        self.maxResponseBytes = maxResponseBytes
        self.redirectDelegate = redirectDelegate
    }

    func attach(task: URLSessionUploadTask, continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        lock.lock()
        if isResolved {
            let result = pendingResult ?? .failure(CancellationError())
            pendingResult = nil
            lock.unlock()
            task.cancel()
            continuation.resume(with: result)
            return
        }
        if Task.isCancelled {
            isResolved = true
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.activeTask = task
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        let shouldResolve = !isResolved
        isResolved = true
        let task = activeTask
        activeTask = nil
        let cont = continuation
        continuation = nil
        if shouldResolve && cont == nil {
            pendingResult = .failure(CancellationError())
        }
        lock.unlock()
        task?.cancel()
        if shouldResolve {
            cont?.resume(throwing: CancellationError())
        }
    }

    private func resolve(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            return
        }
        isResolved = true
        let cont = continuation
        continuation = nil
        activeTask = nil
        if cont == nil {
            pendingResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        redirectDelegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        redirectDelegate.urlSession(session, task: task, didFinishCollecting: metrics)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if response.expectedContentLength > Int64(maxResponseBytes) {
            lock.lock()
            self.response = response
            self.exceededLimit = true
            self.buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = response
        self.buffer.removeAll(keepingCapacity: false)
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxResponseBytes) {
            self.buffer.reserveCapacity(Int(response.expectedContentLength))
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if exceededLimit || isResolved {
            lock.unlock()
            dataTask.cancel()
            return
        }
        if buffer.count + data.count > maxResponseBytes {
            exceededLimit = true
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        redirectDelegate.urlSession(session, task: task, didCompleteWithError: error)
        lock.lock()
        let wasExceeded = exceededLimit
        let capturedData = buffer
        let capturedResponse = response ?? task.response
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()

        if wasExceeded {
            resolve(.failure(NSError(
                domain: "TheosBuildService",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Build server response exceeds 8 MiB limit."]
            )))
            return
        }
        if redirectDelegate.didConnectToBlockedPeerIP {
            resolve(.failure(NSError(
                domain: "TheosBuildService",
                code: -1003,
                userInfo: [NSLocalizedDescriptionKey: "Blocked connection to link-local or cloud metadata address."]
            )))
            return
        }
        if let error {
            resolve(.failure(error))
            return
        }
        guard let capturedResponse else {
            resolve(.failure(URLError(.badServerResponse)))
            return
        }
        resolve(.success((capturedData, capturedResponse)))
    }
}

private final class TheosBoundedDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Outcome: Sendable {
        case downloaded(statusCode: Int, contentType: String?, fileURL: URL)
        case exceededSizeLimit
    }

    private let maxBytes: Int64
    private let stagingURL: URL
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var pendingResult: Result<Outcome, Error>?
    private var isResolved = false
    private var exceededLimit = false
    private var blockedPeerIP = false
    private var movedToStaging = false
    private var moveError: Error?
    private weak var activeTask: URLSessionDownloadTask?

    init(maxBytes: Int64, stagingURL: URL) {
        self.maxBytes = maxBytes
        self.stagingURL = stagingURL
    }

    func attach(task: URLSessionDownloadTask, continuation: CheckedContinuation<Outcome, Error>) {
        lock.lock()
        if isResolved {
            let result = pendingResult ?? .failure(CancellationError())
            pendingResult = nil
            lock.unlock()
            task.cancel()
            continuation.resume(with: result)
            return
        }
        if Task.isCancelled {
            isResolved = true
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.activeTask = task
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        let shouldResolve = !isResolved
        isResolved = true
        let task = activeTask
        activeTask = nil
        let cont = continuation
        continuation = nil
        if shouldResolve && cont == nil {
            pendingResult = .failure(CancellationError())
        }
        lock.unlock()
        task?.cancel()
        try? FileManager.default.removeItem(at: stagingURL)
        if shouldResolve {
            cont?.resume(throwing: CancellationError())
        }
    }

    private func resolve(_ result: Result<Outcome, Error>) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            try? FileManager.default.removeItem(at: stagingURL)
            return
        }
        isResolved = true
        let cont = continuation
        continuation = nil
        activeTask = nil
        if cont == nil {
            pendingResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        for tx in metrics.transactionMetrics {
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if !TheosRedirectValidatingDelegate.isAllowedPeerIPAddress(rawAddress) {
                lock.lock()
                blockedPeerIP = true
                lock.unlock()
                task.cancel()
                return
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        TheosRedirectValidatingDelegate.validateRedirect(
            task: task,
            response: response,
            newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            downloadTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        let alreadyDone = isResolved
        lock.unlock()
        if alreadyDone {
            try? FileManager.default.removeItem(at: location)
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse,
           http.expectedContentLength > maxBytes {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            try? FileManager.default.removeItem(at: location)
            return
        }
        let diskSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
        if diskSize > maxBytes {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            try? FileManager.default.removeItem(at: location)
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
            try fm.moveItem(at: location, to: stagingURL)
            lock.lock()
            if isResolved {
                lock.unlock()
                try? fm.removeItem(at: stagingURL)
                return
            }
            movedToStaging = true
            lock.unlock()
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let wasExceeded = exceededLimit
        let wasBlockedPeer = blockedPeerIP
        let didMove = movedToStaging
        let capturedMoveError = moveError
        lock.unlock()

        if wasBlockedPeer {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(NSError(
                domain: "TheosBuildService",
                code: -1003,
                userInfo: [NSLocalizedDescriptionKey: "Blocked download from link-local or cloud metadata address."]
            )))
            return
        }
        if wasExceeded {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.success(.exceededSizeLimit))
            return
        }
        if let error {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(error))
            return
        }
        if let capturedMoveError {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(capturedMoveError))
            return
        }
        guard didMove, let http = task.response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(URLError(.badServerResponse)))
            return
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        resolve(.success(.downloaded(statusCode: http.statusCode, contentType: contentType, fileURL: stagingURL)))
    }
}

@MainActor
public final class TheosBuildService: ObservableObject {
    public static let defaultServerURL = "https://build.kaydus.xyz"

    @Published public var buildMode: TheosBuildMode {
        didSet { UserDefaults.standard.set(buildMode.rawValue, forKey: "3012.theos.buildMode") }
    }
    @Published public var packageScheme: TheosPackageScheme {
        didSet { UserDefaults.standard.set(packageScheme.rawValue, forKey: "3012.theos.packageScheme") }
    }
    @Published public var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "3012.theos.serverURL") }
    }
    @Published public var hasAcceptedPrivacyConsent: Bool {
        didSet { UserDefaults.standard.set(hasAcceptedPrivacyConsent, forKey: "3012.theos.privacyConsent") }
    }
    @Published public var cleanBuildOnServer: Bool = false

    @Published public private(set) var isBuilding: Bool = false
    @Published public private(set) var buildStatusText: String = "Sẵn sàng build .deb / .dylib"
    @Published public var buildLog: String = ""
    @Published public private(set) var downloadedArtifacts: [TheosArtifactItem] = []
    @Published public private(set) var serverHealthSummary: String? = nil
    @Published public private(set) var lastRemoteBuildDir: String? = nil

    public var onOpenTerminalForLiveMake: (() -> Void)?
    public var onBeforeRemoteMake: (() -> Void)?

    private final class DirectMakeCompletionGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Int?, Never>?
        private var pendingResult: Int?
        private var hasPending = false
        private var isFinished = false
        private var sawPTYReady = false

        func recordPTYState(isReady: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if isReady {
                sawPTYReady = true
                return false
            }
            return sawPTYReady
        }

        func install(_ continuation: CheckedContinuation<Int?, Never>) {
            lock.lock()
            if isFinished {
                let value = hasPending ? pendingResult : nil
                pendingResult = nil
                hasPending = false
                lock.unlock()
                continuation.resume(returning: value)
                return
            }
            if Task.isCancelled {
                isFinished = true
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func finish(exitCode: Int?) {
            lock.lock()
            guard !isFinished else {
                lock.unlock()
                return
            }
            isFinished = true
            let cont = continuation
            continuation = nil
            if cont == nil {
                pendingResult = exitCode
                hasPending = true
            }
            lock.unlock()
            cont?.resume(returning: exitCode)
        }
    }

    private final class BuildLifecycleBox: @unchecked Sendable {
        private let lock = NSLock()
        private var activeTask: Task<Void, Never>?
        private var directMakeGate: DirectMakeCompletionGate?

        func setActiveTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = activeTask
            activeTask = task
            lock.unlock()
            previous?.cancel()
        }

        func cancelActiveTask() {
            lock.lock()
            let task = activeTask
            activeTask = nil
            lock.unlock()
            task?.cancel()
        }

        func setDirectMakeGate(_ gate: DirectMakeCompletionGate?) {
            lock.lock()
            directMakeGate = gate
            lock.unlock()
        }

        func clearDirectMakeGateIfMatching(_ gate: DirectMakeCompletionGate) {
            lock.lock()
            if directMakeGate === gate {
                directMakeGate = nil
            }
            lock.unlock()
        }

        func finishDirectMakeGate(exitCode: Int?) {
            lock.lock()
            let gate = directMakeGate
            directMakeGate = nil
            lock.unlock()
            gate?.finish(exitCode: exitCode)
        }

        func tearDown() {
            lock.lock()
            let task = activeTask
            let gate = directMakeGate
            activeTask = nil
            directMakeGate = nil
            lock.unlock()
            task?.cancel()
            gate?.finish(exitCode: nil)
        }
    }

    private let lifecycleBox = BuildLifecycleBox()
    private var buildGeneration: Int = 0
    private var directMakeGeneration: UInt64 = 0
    private weak var activeDirectMakeSSHService: SSHWorkspaceService?
    private var activeJobID: String?
    private var activeBuildBaseURL: URL?
    private let deviceID: String
    nonisolated private static let maxCommunityUploadBytes = 20 * 1024 * 1024
    nonisolated private static let maxArtifactDownloadBytes: Int64 = 100 * 1024 * 1024
    nonisolated private static let maxCommunityProjectBytes: Int64 = 300 * 1024 * 1024
    nonisolated private static let maxCommunityProjectFiles = 4000
    nonisolated private static let casChunkSize = 8 * 1024 * 1024
    nonisolated private static let casMaxBatchBytes = 15 * 1024 * 1024
    nonisolated private static let emptyFileSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    public init() {
        if let rawMode = UserDefaults.standard.string(forKey: "3012.theos.buildMode"),
           let mode = TheosBuildMode(rawValue: rawMode) {
            self.buildMode = mode
        } else {
            self.buildMode = .communityServer
        }

        if let rawScheme = UserDefaults.standard.string(forKey: "3012.theos.packageScheme"),
           let scheme = TheosPackageScheme(rawValue: rawScheme) {
            self.packageScheme = scheme
        } else {
            self.packageScheme = .rootless
        }

        let storedURL = UserDefaults.standard.string(forKey: "3012.theos.serverURL")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if storedURL.isEmpty || Self.isMisconfiguredRootHost(storedURL) {
            self.serverURL = Self.defaultServerURL
            UserDefaults.standard.set(Self.defaultServerURL, forKey: "3012.theos.serverURL")
        } else {
            self.serverURL = storedURL
        }
        self.hasAcceptedPrivacyConsent = UserDefaults.standard.bool(forKey: "3012.theos.privacyConsent")

        if let existingID = KeychainVault.loadString(forKey: "theos.device.id"),
           existingID.count >= 8 {
            self.deviceID = existingID
        } else {
            let freshID = UUID().uuidString
            KeychainVault.saveString(freshID, forKey: "theos.device.id")
            self.deviceID = freshID
        }
    }

    deinit {
        lifecycleBox.tearDown()
    }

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

    // MARK: - 1-Tap Project Templates
    @discardableResult
    public func scaffoldTemplate(
        kind: TheosTemplateKind,
        tweakName rawName: String,
        packageID rawBundleID: String,
        bundleFilter rawFilter: String,
        in workspace: WorkspaceManager
    ) -> URL? {
        let cleanName = Self.sanitizeSymbolName(rawName, fallback: kind == .modMenuDylib ? "ModMenu3012" : "MyTweak3012")
        let rawPkg = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let validPkgScalars = rawPkg.unicodeScalars.filter {
            ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) || $0 == "." || $0 == "-"
        }
        let trimmedPkg = String(String.UnicodeScalarView(validPkgScalars)).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        let fallbackPkgSlug = cleanName.lowercased().replacingOccurrences(of: "_", with: "-")
        let cleanPkgID = trimmedPkg.isEmpty ? "com.dev.\(fallbackPkgSlug)" : trimmedPkg
        let cleanFilter = rawFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "com.apple.springboard"
            : rawFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let escapedFilter = Self.escapeXML(cleanFilter)

        let root = workspace.rootURL
        let files: [(relPath: String, content: String)]

        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Filter</key>
        \t<dict>
        \t\t<key>Bundles</key>
        \t\t<array>
        \t\t\t<string>\(escapedFilter)</string>
        \t\t</array>
        \t</dict>
        </dict>
        </plist>
        """

        let controlContent = """
        Package: \(cleanPkgID)
        Name: \(cleanName)
        Version: 1.0.0
        Architecture: iphoneos-arm
        Description: Built with 3012 Mobile IDE
        Maintainer: 3012 Developer
        Author: 3012 Developer
        Section: Tweaks
        Depends: mobilesubstrate (>= 0.9.5000)
        """

        let workflowYML = Self.githubWorkflowTemplate(scheme: packageScheme)

        switch kind {
        case .standardTweak:
            let makefile = """
            TARGET := iphone:clang:latest:14.0
            INSTALL_TARGET_PROCESSES = SpringBoard
            ARCHS = arm64 arm64e

            include $(THEOS)/makefiles/common.mk

            TWEAK_NAME = \(cleanName)

            \(cleanName)_FILES = Tweak.x
            \(cleanName)_CFLAGS = -fobjc-arc

            include $(THEOS_MAKE_PATH)/tweak.mk
            """

            let tweakX = """
            #import <UIKit/UIKit.h>

            %hook SpringBoard

            - (void)applicationDidFinishLaunching:(id)application {
                %orig;
                NSLog(@"[\(cleanName)] Tweak loaded via 3012 Mobile IDE!");
            }

            %end
            """

            files = [
                ("Makefile", makefile),
                ("control", controlContent + "\n"),
                ("\(cleanName).plist", plistContent + "\n"),
                ("Tweak.x", tweakX + "\n"),
                (".github/workflows/theos-build.yml", workflowYML)
            ]

        case .modMenuDylib:
            let makefile = """
            export _LOGOS_DEFAULT_GENERATOR = internal
            TARGET := iphone:clang:latest:14.0
            ARCHS = arm64 arm64e

            include $(THEOS)/makefiles/common.mk

            TWEAK_NAME = \(cleanName)

            \(cleanName)_FILES = Tweak.xm MenuOverlayView.mm
            \(cleanName)_FRAMEWORKS = UIKit QuartzCore CoreGraphics
            \(cleanName)_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

            include $(THEOS_MAKE_PATH)/tweak.mk
            """

            let overlayHeader = """
            #import <UIKit/UIKit.h>

            NS_ASSUME_NONNULL_BEGIN

            @interface MenuOverlayView : UIView
            + (instancetype)sharedMenu;
            - (void)installOnKeyWindow;
            - (BOOL)isFeatureEnabledForKey:(NSString *)key;
            @end

            NS_ASSUME_NONNULL_END
            """

            let overlayImpl = """
            #import "MenuOverlayView.h"
            #import <QuartzCore/QuartzCore.h>

            @interface MenuOverlayView ()
            @property (nonatomic, strong) UIButton *floatingToggleButton;
            @property (nonatomic, strong) UIView *panelView;
            @property (nonatomic, assign) BOOL isMenuExpanded;
            @end

            @implementation MenuOverlayView

            + (instancetype)sharedMenu {
                static MenuOverlayView *instance = nil;
                static dispatch_once_t onceToken;
                dispatch_once(&onceToken, ^{
                    instance = [[MenuOverlayView alloc] initWithFrame:CGRectMake(20, 96, 252, 224)];
                });
                return instance;
            }

            - (instancetype)initWithFrame:(CGRect)frame {
                self = [super initWithFrame:frame];
                if (self) {
                    self.backgroundColor = [UIColor clearColor];
                    self.layer.zPosition = 99999.0;
                    [self buildHUD];
                }
                return self;
            }

            - (void)buildHUD {
                self.floatingToggleButton = [UIButton buttonWithType:UIButtonTypeSystem];
                self.floatingToggleButton.frame = CGRectMake(0, 0, 46, 46);
                self.floatingToggleButton.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.94];
                [self.floatingToggleButton setTitle:@"3012" forState:UIControlStateNormal];
                [self.floatingToggleButton setTitleColor:[UIColor colorWithRed:0.06 green:0.72 blue:0.51 alpha:1.0] forState:UIControlStateNormal];
                self.floatingToggleButton.titleLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
                self.floatingToggleButton.layer.cornerRadius = 12.0;
                self.floatingToggleButton.layer.borderWidth = 1.2;
                self.floatingToggleButton.layer.borderColor = [UIColor colorWithRed:0.06 green:0.72 blue:0.51 alpha:0.85].CGColor;
                [self.floatingToggleButton addTarget:self action:@selector(toggleMenuVisibility) forControlEvents:UIControlEventTouchUpInside];

                UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
                [self addGestureRecognizer:pan];
                [self addSubview:self.floatingToggleButton];

                self.panelView = [[UIView alloc] initWithFrame:CGRectMake(0, 52, 248, 168)];
                self.panelView.backgroundColor = [UIColor colorWithRed:0.06 green:0.08 blue:0.11 alpha:0.95];
                self.panelView.layer.cornerRadius = 12.0;
                self.panelView.layer.borderWidth = 1.0;
                self.panelView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
                self.panelView.hidden = YES;

                UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(12, 10, 224, 20)];
                header.text = @"\(cleanName) — Mod Menu";
                header.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
                header.textColor = [UIColor whiteColor];
                [self.panelView addSubview:header];

                [self addToggleRowAtY:44 title:@"God Mode / Feature 1" prefKey:@"mod_feature_1"];
                [self addToggleRowAtY:86 title:@"Speed Multiplier x2" prefKey:@"mod_feature_2"];
                [self addToggleRowAtY:128 title:@"No Cooldown" prefKey:@"mod_feature_3"];

                [self addSubview:self.panelView];
                self.isMenuExpanded = NO;
            }

            - (void)addToggleRowAtY:(CGFloat)y title:(NSString *)title prefKey:(NSString *)prefKey {
                UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(12, y, 162, 30)];
                label.text = title;
                label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
                label.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
                [self.panelView addSubview:label];

                UISwitch *toggle = [[UISwitch alloc] init];
                toggle.center = CGPointMake(214, y + 15);
                toggle.transform = CGAffineTransformMakeScale(0.78, 0.78);
                toggle.onTintColor = [UIColor colorWithRed:0.06 green:0.72 blue:0.51 alpha:1.0];
                toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:prefKey];
                toggle.accessibilityIdentifier = prefKey;
                [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
                [self.panelView addSubview:toggle];
            }

            - (void)switchChanged:(UISwitch *)sender {
                NSString *key = sender.accessibilityIdentifier;
                if (key.length > 0) {
                    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:key];
                }
            }

            - (void)toggleMenuVisibility {
                self.isMenuExpanded = !self.isMenuExpanded;
                self.panelView.hidden = !self.isMenuExpanded;
            }

            - (void)handleDrag:(UIPanGestureRecognizer *)pan {
                if (!self.superview) return;
                CGPoint delta = [pan translationInView:self.superview];
                self.center = CGPointMake(self.center.x + delta.x, self.center.y + delta.y);
                [pan setTranslation:CGPointZero inView:self.superview];
            }

            - (BOOL)isFeatureEnabledForKey:(NSString *)key {
                return [[NSUserDefaults standardUserDefaults] boolForKey:key];
            }

            - (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
                if (self.panelView.hidden) {
                    CGPoint pt = [self convertPoint:point toView:self.floatingToggleButton];
                    if ([self.floatingToggleButton pointInside:pt withEvent:event]) {
                        return self.floatingToggleButton;
                    }
                    return nil;
                }
                return [super hitTest:point withEvent:event];
            }

            - (void)installOnKeyWindow {
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIWindow *targetWindow = nil;
                    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                        UIWindowScene *ws = (UIWindowScene *)scene;
                        for (UIWindow *win in ws.windows) {
                            if (win.isKeyWindow) {
                                targetWindow = win;
                                break;
                            }
                        }
                        if (targetWindow) break;
                    }
                    if (!targetWindow) {
                        targetWindow = [UIApplication sharedApplication].windows.firstObject;
                    }
                    if (targetWindow && self.superview != targetWindow) {
                        [targetWindow addSubview:self];
                    }
                });
            }

            @end
            """

            let tweakXM = """
            #import <UIKit/UIKit.h>
            #import "MenuOverlayView.h"

            %hook UIWindow

            - (void)makeKeyAndVisible {
                %orig;
                [[MenuOverlayView sharedMenu] installOnKeyWindow];
            }

            %end

            %ctor {
                [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                                  object:nil
                                                                   queue:[NSOperationQueue mainQueue]
                                                              usingBlock:^(NSNotification * _Nonnull note) {
                    [[MenuOverlayView sharedMenu] installOnKeyWindow];
                }];
            }
            """

            files = [
                ("Makefile", makefile),
                ("control", controlContent + "\n"),
                ("\(cleanName).plist", plistContent + "\n"),
                ("MenuOverlayView.h", overlayHeader + "\n"),
                ("MenuOverlayView.mm", overlayImpl + "\n"),
                ("Tweak.xm", tweakXM + "\n"),
                (".github/workflows/theos-build.yml", workflowYML)
            ]
        }

        let fm = FileManager.default
        for entry in files {
            let components = entry.relPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard let fileName = components.last else { continue }
            let parentDirs = Array(components.dropLast())
            guard let dest = Self.prepareSafeWorkspaceWriteTarget(
                workspaceRoot: root,
                relativeDirectories: parentDirs,
                fileName: fileName
            ) else {
                buildStatusText = "Từ chối ghi đè symlink hoặc đường dẫn không hợp lệ: \(entry.relPath)"
                continue
            }
            do {
                try entry.content.write(to: dest, atomically: true, encoding: .utf8)
                let destCanon = WorkspaceManager.canonicalPath(dest)
                if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == destCanon }) {
                    workspace.openTabs[tabIdx].content = entry.content
                    workspace.openTabs[tabIdx].savedContent = entry.content
                }
                if !workspace.suppressOutboundSyncEvents {
                    workspace.onWorkspaceMutation?(.upsertFile(relativePath: entry.relPath, content: entry.content))
                }
            } catch {
                buildStatusText = "Không ghi được \(entry.relPath): \(error.localizedDescription)"
            }
        }
        workspace.reloadTree()
        workspace.onFileSavedOrChanged?()

        let primaryName = kind == .modMenuDylib ? "Tweak.xm" : "Tweak.x"
        let primaryURL = root.appendingPathComponent(primaryName)
        if fm.fileExists(atPath: primaryURL.path) {
            workspace.openFile(at: primaryURL)
            return primaryURL
        }
        return nil
    }

    // MARK: - Server Health Check
    public func checkServerHealth() async {
        guard let primaryBase = normalizedBaseURL() else {
            serverHealthSummary = "URL máy chủ không hợp lệ."
            return
        }
        do {
            let result = try await performTheosRequest(
                primaryBaseURL: primaryBase,
                escapedPath: "v1/health",
                method: "GET",
                requestTimeout: 12,
                resourceTimeout: 30,
                maxAttempts: 3
            )
            let code = result.response.statusCode
            guard (200...299).contains(code),
                  let health = try? JSONDecoder().decode(TheosHealthResponse.self, from: result.data),
                  health.ok else {
                serverHealthSummary = "Máy chủ phản hồi lỗi HTTP \(code)."
                return
            }
            let running = health.running ?? 0
            let capacity = health.capacity ?? 2
            let queued = health.queued ?? 0
            let ver = health.version ?? "1.0"
            let maxProj = health.limits?.maxProjectMB ?? health.limits?.maxUploadMB ?? 20
            let casBadge = (health.casDelta == true) ? " • CAS Delta \(maxProj)MB" : ""
            let hostNote = (result.usedBaseURL.host == primaryBase.host) ? "" : " • \(result.usedBaseURL.host ?? "")"
            serverHealthSummary = "Online v\(ver)\(casBadge) — Đang chạy \(running)/\(capacity) • Hàng đợi: \(queued)\(hostNote)"
        } catch {
            serverHealthSummary = "Không kết nối được: \(error.localizedDescription)"
        }
    }

    // MARK: - Build Orchestration
    public func startBuild(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager? = nil,
        onWorkspaceChanged: @escaping () -> Void
    ) {
        guard !isBuilding else { return }
        lifecycleBox.cancelActiveTask()
        buildGeneration &+= 1
        let gen = buildGeneration

        isBuilding = true
        activeBuildBaseURL = nil
        buildLog = "[3012 Theos] Chuẩn bị đóng gói dự án từ \(workspaceRoot.lastPathComponent)...\n"
        buildStatusText = "Đang chuẩn bị biên dịch..."
        runner.consoleOutput = buildLog

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.buildGeneration == gen {
                    self.isBuilding = false
                    self.activeJobID = nil
                    self.activeBuildBaseURL = nil
                    self.refreshLocalPackages(in: workspaceRoot)
                    onWorkspaceChanged()
                }
            }

            switch self.buildMode {
            case .directVPSTerminal:
                await self.buildViaDirectVPSTerminal(
                    workspaceRoot: workspaceRoot,
                    sshService: sshService,
                    runner: runner,
                    workspace: workspace,
                    onWorkspaceChanged: onWorkspaceChanged
                )
            case .communityServer:
                await self.buildViaCommunityServer(
                    workspaceRoot: workspaceRoot,
                    runner: runner,
                    workspace: workspace,
                    onWorkspaceChanged: onWorkspaceChanged
                )
            case .privateSSHVPS:
                await self.buildViaPrivateSSHVPS(
                    workspaceRoot: workspaceRoot,
                    sshService: sshService,
                    runner: runner,
                    workspace: workspace,
                    onWorkspaceChanged: onWorkspaceChanged
                )
            case .offlineExport:
                await self.exportOfflineGitHubPackage(
                    workspaceRoot: workspaceRoot,
                    runner: runner,
                    onWorkspaceChanged: onWorkspaceChanged
                )
            }
        }
        lifecycleBox.setActiveTask(task)
    }

    public func cancelBuild() {
        buildGeneration &+= 1
        let jobToCancel = activeJobID
        let cancelBase = activeBuildBaseURL ?? normalizedBaseURL()
        activeJobID = nil
        directMakeGeneration &+= 1
        activeDirectMakeSSHService?.onPTYMakeCompleted = nil
        activeDirectMakeSSHService = nil
        lifecycleBox.finishDirectMakeGate(exitCode: nil)
        lifecycleBox.cancelActiveTask()
        activeBuildBaseURL = nil
        isBuilding = false
        buildStatusText = "Đã huỷ build."
        appendLog("\n[3012] Người dùng đã huỷ tiến trình build.\n", runner: nil)

        if let jobID = jobToCancel, Self.isValidJobID(jobID), let base = cancelBase {
            let deleteURL = base.appendingPathComponent("v1/builds/\(jobID)")
            let dev = deviceID
            Task.detached {
                guard let baseHost = base.host, !baseHost.isEmpty,
                      TheosRedirectValidatingDelegate.isAllowedRedirectHost(baseHost) else {
                    return
                }
                let redirectDelegate = TheosRedirectValidatingDelegate()
                let session = Self.makeEphemeralTheosSession(
                    requestTimeout: 10,
                    resourceTimeout: 15,
                    delegate: redirectDelegate
                )
                var didBlockPeer = false
                defer {
                    if didBlockPeer {
                        session.invalidateAndCancel()
                    } else {
                        session.finishTasksAndInvalidate()
                    }
                }
                var req = URLRequest(url: deleteURL)
                req.httpMethod = "DELETE"
                req.timeoutInterval = 10
                req.assumesHTTP3Capable = false
                req.setValue(dev, forHTTPHeaderField: "X-Device-ID")
                req.setValue("close", forHTTPHeaderField: "Connection")
                _ = try? await session.data(for: req)
                let metricsVerified = await redirectDelegate.waitForMetricsIfNeeded()
                if !metricsVerified || redirectDelegate.didConnectToBlockedPeerIP {
                    didBlockPeer = true
                }
            }
        }
    }

    // MARK: - Mode 1: Community Remote Build Server (CAS Delta + Incremental .theos + Zip Fallback)
    private func buildViaCommunityServer(
        workspaceRoot: URL,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard isTheosWorkspace(workspaceRoot) else {
            let msg = "[3012] Chưa tìm thấy Makefile / control của Theos trong thư mục dự án. Hãy bấm 'Tạo Mẫu Tweak / Mod Menu' trước.\n"
            appendLog(msg, runner: runner)
            buildStatusText = "Thiếu Makefile Theos"
            return
        }
        guard let primaryBase = normalizedBaseURL() else {
            appendLog("[3012] URL Build Server không hợp lệ.\n", runner: runner)
            buildStatusText = "Sai URL máy chủ"
            return
        }

        guard workspace?.saveAllTabs() != false else {
            buildStatusText = L10n.tr("Chưa lưu được mã nguồn", "Source files were not saved")
            return
        }
        onBeforeRemoteMake?()

        buildStatusText = "Đang quét mã băm SHA-256 dự án..."
        let scan = await Task.detached(priority: .userInitiated) {
            Self.scanWorkspaceForCAS(workspaceRoot: workspaceRoot)
        }.value

        if let errMsg = scan.truncatedReason {
            appendLog("[3012] \(errMsg)\n", runner: runner)
            buildStatusText = "Vượt giới hạn dự án"
            return
        }
        if scan.files.isEmpty {
            appendLog("[3012] Không tìm thấy file nguồn hợp lệ trong dự án.\n", runner: runner)
            buildStatusText = "Dự án trống"
            return
        }

        let totalProjStr = Self.formatByteCount(scan.totalBytes)
        appendLog("[3012] Dự án \(scan.projectName): \(scan.files.count) file (\(totalProjStr), tái dùng cache hash \(scan.cacheHits) file).\n", runner: runner)

        do {
            let checkBody = try JSONEncoder().encode(["hashes": scan.orderedUniqueHashes])
            buildStatusText = "Đang đối chiếu với máy chủ..."
            let checkResult = try await performTheosRequest(
                primaryBaseURL: primaryBase,
                escapedPath: "v1/cas/check",
                method: "POST",
                headers: [
                    "Content-Type": "application/json",
                    "X-Device-ID": deviceID
                ],
                body: checkBody,
                requestTimeout: 30,
                resourceTimeout: 45,
                maxAttempts: 3,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Kết nối gián đoạn khi kiểm tra cache, đang thử lại (lần \(attempt + 1)/3 -> \(nextHost))...\n", runner: runner)
                }
            )

            let checkCode = checkResult.response.statusCode
            if checkCode == 404 {
                if scan.totalBytes <= Int64(Self.maxCommunityUploadBytes) {
                    appendLog("[3012] Máy chủ đang dùng API cũ — tự động dùng luồng gửi .zip...\n", runner: runner)
                    await buildViaCommunityServerLegacyZip(
                        workspaceRoot: workspaceRoot,
                        primaryBase: primaryBase,
                        runner: runner,
                        onWorkspaceChanged: onWorkspaceChanged
                    )
                } else {
                    appendLog("[3012] Máy chủ cần cập nhật BuildServer v2.0 để hỗ trợ dự án lớn > 20 MB (\(totalProjStr)).\n", runner: runner)
                    buildStatusText = "Server chưa hỗ trợ > 20 MB"
                }
                return
            }

            if !(200...299).contains(checkCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: checkResult.data)
                let msg = apiErr?.message ?? "HTTP \(checkCode)"
                appendLog("[3012] Máy chủ từ chối kiểm tra cache: \(msg)\n", runner: runner)
                buildStatusText = msg
                return
            }

            let checkResp = try JSONDecoder().decode(TheosCASCheckResponse.self, from: checkResult.data)
            if let serverMaxProjMB = checkResp.maxProjectMB,
               scan.totalBytes > Int64(serverMaxProjMB) * 1024 * 1024 {
                appendLog("[3012] Dự án (\(totalProjStr)) vượt giới hạn \(serverMaxProjMB) MB trên máy chủ.\n", runner: runner)
                buildStatusText = "Vượt giới hạn \(serverMaxProjMB) MB"
                return
            }

            let effectiveBase = checkResult.usedBaseURL
            activeBuildBaseURL = effectiveBase

            if !checkResp.missing.isEmpty {
                let uploaded = try await uploadMissingCASChunks(
                    hashes: checkResp.missing,
                    chunksByHash: scan.chunksByHash,
                    baseURL: effectiveBase,
                    totalProjectBytes: scan.totalBytes,
                    batchLimitBytes: min(Self.casMaxBatchBytes, max(1024 * 1024, (checkResp.batchMaxBytes ?? Self.casMaxBatchBytes) - 65536)),
                    runner: runner
                )
                if !uploaded { return }
            } else {
                appendLog("[3012] 100% file đã có trên cache máy chủ — gửi 0 KB dữ liệu!\n", runner: runner)
            }

            buildStatusText = "Đang khởi chạy build trên máy chủ..."
            let wasCleanRequested = cleanBuildOnServer
            let manifestObj = CASManifestSubmission(
                projectName: scan.projectName,
                scheme: packageScheme.rawValue,
                clean: wasCleanRequested,
                files: scan.files
            )
            let manifestData = try JSONEncoder().encode(manifestObj)
            var casSubmitHeaders: [String: String] = [
                "Content-Type": "application/json",
                "X-Device-ID": deviceID,
                "X-Package-Scheme": packageScheme.rawValue,
                "X-Clean-Build": wasCleanRequested ? "1" : "0"
            ]
            if CloudAccountCore.isOfficialProBuildHost(effectiveBase),
               let proToken = await CloudAccountService.shared.validBuildServerProToken() {
                casSubmitHeaders["X-3012-Pro-Token"] = proToken
                appendLog("[3012] Đã yêu cầu ưu tiên BuildServer Pro.\n", runner: runner)
            }

            var submitResult = try await performTheosRequest(
                primaryBaseURL: effectiveBase,
                escapedPath: "v1/builds/cas",
                method: "POST",
                headers: casSubmitHeaders,
                body: manifestData,
                requestTimeout: 60,
                resourceTimeout: 90,
                maxAttempts: 3,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Đang thử gửi lại manifest build (lần \(attempt + 1)/3 -> \(nextHost))...\n", runner: runner)
                }
            )

            if submitResult.response.statusCode == 409,
               let missingResp = try? JSONDecoder().decode(TheosMissingBlobsResponse.self, from: submitResult.data),
               let retryHashes = missingResp.missing, !retryHashes.isEmpty {
                appendLog("[3012] Máy chủ yêu cầu gửi bổ sung \(retryHashes.count) khối vừa hết hạn...\n", runner: runner)
                let reuploaded = try await uploadMissingCASChunks(
                    hashes: retryHashes,
                    chunksByHash: scan.chunksByHash,
                    baseURL: effectiveBase,
                    totalProjectBytes: scan.totalBytes,
                    batchLimitBytes: Self.casMaxBatchBytes,
                    runner: runner
                )
                if !reuploaded { return }
                submitResult = try await performTheosRequest(
                    primaryBaseURL: effectiveBase,
                    escapedPath: "v1/builds/cas",
                    method: "POST",
                    headers: casSubmitHeaders,
                    body: manifestData,
                    requestTimeout: 60,
                    resourceTimeout: 90,
                    maxAttempts: 2
                )
            }

            if !(200...299).contains(submitResult.response.statusCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: submitResult.data)
                let msg = apiErr?.message ?? "HTTP \(submitResult.response.statusCode)"
                appendLog("[3012] Máy chủ từ chối build: \(msg)\n", runner: runner)
                buildStatusText = msg
                return
            }

            if wasCleanRequested {
                cleanBuildOnServer = false
            }

            let initialJob = try JSONDecoder().decode(TheosBuildJobResponse.self, from: submitResult.data)
            await pollAndDownloadCommunityJob(
                initialJob: initialJob,
                primaryBase: submitResult.usedBaseURL,
                workspaceRoot: workspaceRoot,
                runner: runner,
                onWorkspaceChanged: onWorkspaceChanged
            )
        } catch {
            if !Task.isCancelled {
                appendLog("\n[3012] Lỗi kết nối build server: \(error.localizedDescription)\n", runner: runner)
                buildStatusText = "Lỗi mạng"
            }
        }
    }

    private func uploadMissingCASChunks(
        hashes: [String],
        chunksByHash: [String: CASChunkLoc],
        baseURL: URL,
        totalProjectBytes: Int64,
        batchLimitBytes: Int,
        runner: CodeRunnerService
    ) async throws -> Bool {
        var missingLocs: [CASChunkLoc] = []
        var missingTotalBytes: Int64 = 0
        for sha in hashes {
            let low = sha.lowercased()
            if let loc = chunksByHash[low] {
                missingLocs.append(loc)
                missingTotalBytes += Int64(loc.length)
            }
        }
        guard !missingLocs.isEmpty else { return true }

        var batches: [[CASChunkLoc]] = []
        var currentBatch: [CASChunkLoc] = []
        var currentBytes = 12
        for loc in missingLocs {
            let entrySize = 36 + loc.length
            if !currentBatch.isEmpty && (currentBytes + entrySize > batchLimitBytes || currentBatch.count >= 2000) {
                batches.append(currentBatch)
                currentBatch = []
                currentBytes = 12
            }
            currentBatch.append(loc)
            currentBytes += entrySize
        }
        if !currentBatch.isEmpty {
            batches.append(currentBatch)
        }

        let uploadStr = Self.formatByteCount(missingTotalBytes)
        let projStr = Self.formatByteCount(totalProjectBytes)
        if totalProjectBytes > 0 {
            let savedPct = max(0.0, (1.0 - Double(missingTotalBytes) / Double(totalProjectBytes)) * 100.0)
            let savedStr = String(format: "%.1f%%", savedPct)
            appendLog("[3012] Chỉ gửi \(missingLocs.count) phần thay đổi (\(uploadStr) / \(projStr) — tiết kiệm \(savedStr)) trong \(batches.count) gói...\n", runner: runner)
        } else {
            appendLog("[3012] Đang tải lên \(uploadStr) qua \(batches.count) gói...\n", runner: runner)
        }

        var sentBytes: Int64 = 0
        for (idx, batch) in batches.enumerated() {
            try Task.checkCancellation()
            let batchBytes = batch.reduce(Int64(0)) { $0 + Int64($1.length) }
            let batchLabel = "\(idx + 1)/\(batches.count)"
            let progStr = "\(Self.formatByteCount(sentBytes))/\(uploadStr)"
            buildStatusText = "Đang tải gói \(batchLabel) (\(progStr))..."

            guard let batchFileURL = await Task.detached(priority: .userInitiated, operation: { () -> URL? in
                Self.writeCASBatchTempFile(batch: batch)
            }).value else {
                appendLog("[3012] Không tạo được gói dữ liệu tạm để tải lên.\n", runner: runner)
                buildStatusText = "Lỗi đọc file"
                return false
            }
            defer { try? FileManager.default.removeItem(at: batchFileURL) }

            let upResult = try await performTheosRequest(
                primaryBaseURL: baseURL,
                escapedPath: "v1/cas/upload",
                method: "POST",
                headers: [
                    "Content-Type": "application/octet-stream",
                    "X-Device-ID": deviceID
                ],
                bodyFileURL: batchFileURL,
                requestTimeout: 150,
                resourceTimeout: 240,
                maxAttempts: 4,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Kết nối gián đoạn ở gói \(batchLabel), đang thử lại (lần \(attempt + 1)/4 -> \(nextHost))...\n", runner: runner)
                    self?.buildStatusText = "Đang thử lại gói \(batchLabel) (\(attempt + 1)/4)..."
                }
            )
            if !(200...299).contains(upResult.response.statusCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: upResult.data)
                let msg = apiErr?.message ?? "HTTP \(upResult.response.statusCode)"
                appendLog("[3012] Lỗi tải lên gói \(batchLabel): \(msg)\n", runner: runner)
                buildStatusText = msg
                return false
            }
            sentBytes += batchBytes
        }
        return true
    }

    private func buildViaCommunityServerLegacyZip(
        workspaceRoot: URL,
        primaryBase: URL,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard let zipData = await Task.detached(priority: .userInitiated, operation: { () -> Data? in
            Self.createCleanTheosZipData(workspaceRoot: workspaceRoot)
        }).value else {
            appendLog("[3012] Không thể nén dự án thành file .zip.\n", runner: runner)
            buildStatusText = "Lỗi nén .zip"
            return
        }

        let zipSize = zipData.count
        if zipSize > Self.maxCommunityUploadBytes {
            let sizeMB = String(format: "%.1f", Double(zipSize) / (1024.0 * 1024.0))
            appendLog(
                "[3012] Dự án sau khi nén (\(sizeMB) MB) vượt giới hạn 20 MB của Máy chủ Cộng đồng.\n" +
                "[3012] Gợi ý: Cập nhật BuildServer v2.0 hoặc chuyển sang chế độ VPS SSH Cá nhân / Ngoại tuyến (.zip + GitHub Actions).\n",
                runner: runner
            )
            buildStatusText = "Vượt giới hạn 20 MB"
            return
        }

        let sizeKB = max(1, zipSize / 1024)
        appendLog("[3012] Đã nén sạch dự án (\(sizeKB) KB). Đang gửi lên \(primaryBase.absoluteString) (scheme: \(packageScheme.rawValue))...\n", runner: runner)
        buildStatusText = "Đang tải lên máy chủ build..."

        do {
            var legacyHeaders: [String: String] = [
                "Content-Type": "application/zip",
                "X-Device-ID": deviceID,
                "X-Package-Scheme": packageScheme.rawValue
            ]
            if CloudAccountCore.isOfficialProBuildHost(primaryBase),
               let proToken = await CloudAccountService.shared.validBuildServerProToken() {
                legacyHeaders["X-3012-Pro-Token"] = proToken
                appendLog("[3012] Đã yêu cầu ưu tiên BuildServer Pro.\n", runner: runner)
            }
            let uploadResult = try await performTheosRequest(
                primaryBaseURL: primaryBase,
                escapedPath: "v1/builds",
                method: "POST",
                headers: legacyHeaders,
                body: zipData,
                requestTimeout: 150,
                resourceTimeout: 240,
                maxAttempts: 4,
                onRetry: { [weak self] attempt, nextHost in
                    self?.appendLog("[3012] Kết nối gián đoạn khi tải lên, đang tự thử lại (lần \(attempt + 1)/4 -> \(nextHost))...\n", runner: runner)
                    self?.buildStatusText = "Đang kết nối lại máy chủ build (\(attempt + 1)/4)..."
                }
            )
            activeBuildBaseURL = uploadResult.usedBaseURL

            let http = uploadResult.response
            if !(200...299).contains(http.statusCode) {
                let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: uploadResult.data)
                let msg = apiErr?.message ?? "HTTP \(http.statusCode)"
                appendLog("[3012] Máy chủ từ chối build: \(msg)\n", runner: runner)
                buildStatusText = msg
                return
            }

            let job = try JSONDecoder().decode(TheosBuildJobResponse.self, from: uploadResult.data)
            await pollAndDownloadCommunityJob(
                initialJob: job,
                primaryBase: uploadResult.usedBaseURL,
                workspaceRoot: workspaceRoot,
                runner: runner,
                onWorkspaceChanged: onWorkspaceChanged
            )
        } catch {
            if !Task.isCancelled {
                appendLog("\n[3012] Lỗi kết nối build server: \(error.localizedDescription)\n", runner: runner)
                buildStatusText = "Lỗi mạng"
            }
        }
    }

    private func pollAndDownloadCommunityJob(
        initialJob: TheosBuildJobResponse,
        primaryBase: URL,
        workspaceRoot: URL,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        do {
            if initialJob.priorityBuild == true {
                appendLog("[3012] Máy chủ đã xác nhận ưu tiên BuildServer Pro.\n", runner: runner)
            }
            var job = initialJob
            guard Self.isValidJobID(job.id) else {
                appendLog("\n[3012] Máy chủ trả về mã phiên build (job.id) không hợp lệ.\n", runner: runner)
                buildStatusText = "Job ID không hợp lệ"
                return
            }
            let validatedJobID = job.id
            activeBuildBaseURL = primaryBase
            activeJobID = validatedJobID
            var logOffset = job.logOffset ?? 0
            if let initialLog = job.log, !initialLog.isEmpty {
                appendLog(initialLog, runner: runner)
            }

            // Poll job logs & status with resilient retry across transient drops
            var consecutivePollFailures = 0
            let maxConsecutivePollFailures = 8
            let pollDeadline = Date().addingTimeInterval(20 * 60)

            while !Task.isCancelled && (job.state == "queued" || job.state == "running") {
                if Date() >= pollDeadline {
                    appendLog("\n[3012] Quá thời gian chờ build tối đa trên máy chủ (20 phút).\n", runner: runner)
                    buildStatusText = "Build quá thời gian (20 phút)"
                    return
                }
                if consecutivePollFailures == 0 {
                    if job.state == "queued" {
                        let pos = job.position ?? 1
                        buildStatusText = "Đang xếp hàng vị trí #\(pos)..."
                    } else {
                        buildStatusText = "Đang biên dịch Theos (.deb / .dylib)..."
                    }
                }

                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if Date() >= pollDeadline {
                    appendLog("\n[3012] Quá thời gian chờ build tối đa trên máy chủ (20 phút).\n", runner: runner)
                    buildStatusText = "Build quá thời gian (20 phút)"
                    return
                }

                let pollBase = activeBuildBaseURL ?? primaryBase
                do {
                    let pollResult = try await performTheosRequest(
                        primaryBaseURL: pollBase,
                        escapedPath: "v1/builds/\(validatedJobID)",
                        queryItems: [URLQueryItem(name: "since", value: "\(logOffset)")],
                        method: "GET",
                        headers: ["X-Device-ID": deviceID],
                        requestTimeout: 20,
                        resourceTimeout: 35,
                        maxAttempts: 2
                    )
                    activeBuildBaseURL = pollResult.usedBaseURL

                    let pHttp = pollResult.response
                    if !(200...299).contains(pHttp.statusCode) {
                        if Self.isTransientGatewayStatus(pHttp.statusCode)
                            && consecutivePollFailures < maxConsecutivePollFailures
                            && Date() < pollDeadline {
                            consecutivePollFailures += 1
                            buildStatusText = "Mạng chập chờn — đang giữ phiên build (\(consecutivePollFailures)/\(maxConsecutivePollFailures))..."
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            continue
                        }
                        if pHttp.statusCode == 404 {
                            appendLog("\n[3012] Phiên build đã hết hạn trên máy chủ.\n", runner: runner)
                            buildStatusText = "Build hết hạn"
                        } else {
                            let apiErr = try? JSONDecoder().decode(TheosServerErrorResponse.self, from: pollResult.data)
                            let msg = apiErr?.message ?? "HTTP \(pHttp.statusCode)"
                            appendLog("\n[3012] Lỗi máy chủ khi theo dõi build: \(msg)\n", runner: runner)
                            buildStatusText = msg
                        }
                        return
                    }

                    job = try JSONDecoder().decode(TheosBuildJobResponse.self, from: pollResult.data)
                    guard Self.isValidJobID(job.id), job.id == validatedJobID else {
                        appendLog("\n[3012] Máy chủ trả về job.id không khớp phiên build hiện tại.\n", runner: runner)
                        buildStatusText = "Job ID không hợp lệ"
                        return
                    }
                    if consecutivePollFailures > 0 {
                        appendLog("\n[3012] Đã khôi phục kết nối theo dõi build.\n", runner: runner)
                    }
                    consecutivePollFailures = 0
                    if let nextOff = job.logOffset {
                        logOffset = nextOff
                    }
                    if let chunk = job.log, !chunk.isEmpty {
                        appendLog(chunk, runner: runner)
                    }
                } catch {
                    if Task.isCancelled { return }
                    if Self.isTransientNetworkError(error)
                        && consecutivePollFailures < maxConsecutivePollFailures
                        && Date() < pollDeadline {
                        consecutivePollFailures += 1
                        if consecutivePollFailures == 1 {
                            appendLog("\n[3012] Mạng tạm gián đoạn, đang giữ phiên build và kết nối lại...\n", runner: runner)
                        }
                        buildStatusText = "Mạng chập chờn — đang giữ phiên build (\(consecutivePollFailures)/\(maxConsecutivePollFailures))..."
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }
                    throw error
                }
            }

            if Task.isCancelled { return }

            if job.state == "succeeded", let files = job.files, !files.isEmpty {
                buildStatusText = "Đang tải \(files.count) file kết quả về máy..."

                var savedNames: [String] = []
                for f in files {
                    if Task.isCancelled { return }
                    let dlBase = activeBuildBaseURL ?? primaryBase
                    guard let outURL = Self.prepareSafeWorkspaceWriteTarget(
                        workspaceRoot: workspaceRoot,
                        relativeDirectories: ["packages"],
                        fileName: f.name
                    ) else {
                        appendLog("\n[3012] Từ chối ghi \(f.name): đường dẫn packages/ chứa symlink hoặc không hợp lệ.\n", runner: runner)
                        continue
                    }
                    let ok = try await downloadTheosArtifactToFile(
                        baseURL: dlBase,
                        jobID: validatedJobID,
                        fileName: f.name,
                        destinationURL: outURL,
                        workspaceRoot: workspaceRoot,
                        runner: runner
                    )
                    if ok {
                        savedNames.append(f.name)
                    }
                }

                if savedNames.isEmpty {
                    buildStatusText = "Build xong nhưng không tải được file."
                } else {
                    let listText = savedNames.joined(separator: ", ")
                    appendLog("\n[3012] Đã tải về packages/: \(listText)\n", runner: runner)
                    buildStatusText = "Thành công: \(listText)"
                    onWorkspaceChanged()
                }
            } else {
                let errCode = job.error ?? job.state
                buildStatusText = "Build thất bại (\(errCode))"
            }
        } catch {
            if !Task.isCancelled {
                appendLog("\n[3012] Lỗi kết nối build server: \(error.localizedDescription)\n", runner: runner)
                buildStatusText = "Lỗi mạng"
            }
        }
    }

    // MARK: - Mode 2A: Direct Linux VPS Terminal (Live Make / Zero Re-Zip)
    private func buildViaDirectVPSTerminal(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard sshService.isConnected else {
            appendLog("[3012] Chưa kết nối SSH VPS. Hãy bấm 'Gắn VPS SSH' để đăng nhập VPS Linux.\n", runner: runner)
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }
        guard isTheosWorkspace(workspaceRoot) else {
            appendLog("[3012] Chưa tìm thấy Makefile / control trong dự án hiện tại.\n", runner: runner)
            buildStatusText = "Thiếu Makefile Theos"
            return
        }

        guard let prepared = await prepareRemoteProjectOnVPS(
            workspaceRoot: workspaceRoot,
            sshService: sshService,
            runner: runner,
            workspace: workspace
        ) else {
            return
        }
        guard !Task.isCancelled else { return }

        let remoteDir = prepared.remoteDir
        lastRemoteBuildDir = remoteDir

        let initialEpoch = sshService.connectionEpoch
        guard sshService.isConnected else {
            appendLog("[3012] Kết nối SSH VPS đã ngắt trước khi chạy make.\n", runner: runner)
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }

        directMakeGeneration &+= 1
        let makeGen = directMakeGeneration
        let gate = DirectMakeCompletionGate()
        _ = gate.recordPTYState(isReady: sshService.isPTYReady)
        activeDirectMakeSSHService = sshService
        lifecycleBox.setDirectMakeGate(gate)

        defer {
            if directMakeGeneration == makeGen {
                sshService.onPTYMakeCompleted = nil
                if activeDirectMakeSSHService === sshService {
                    activeDirectMakeSSHService = nil
                }
                lifecycleBox.clearDirectMakeGateIfMatching(gate)
            }
        }

        sshService.onPTYMakeCompleted = { [weak self] exitCode in
            Task { @MainActor [weak self] in
                guard let self, self.directMakeGeneration == makeGen else { return }
                gate.finish(exitCode: exitCode)
            }
        }

        let disconnectObserver = sshService.objectWillChange.sink { [weak sshService] _ in
            Task { @MainActor [weak sshService] in
                guard let sshService else {
                    gate.finish(exitCode: nil)
                    return
                }
                let ptyDropped = gate.recordPTYState(isReady: sshService.isPTYReady)
                if !sshService.isConnected || sshService.connectionEpoch != initialEpoch || ptyDropped {
                    gate.finish(exitCode: nil)
                }
            }
        }
        defer { disconnectObserver.cancel() }

        onOpenTerminalForLiveMake?()

        let schemeEnv = packageScheme == .rootful ? "" : " THEOS_PACKAGE_SCHEME=\(packageScheme.rawValue)"
        let quotedDir = SSHWorkspaceService.shellQuote(remoteDir)
        let cmd = "cd \(quotedDir) && { if [ -z \"$THEOS\" ]; then for _t in \"$HOME/theos\" /opt/theos /var/theos /usr/local/theos; do [ -d \"$_t/makefiles\" ] && export THEOS=\"$_t\" && break; done; fi; true; } && { if [ ! -f Makefile ] && [ ! -f GNUmakefile ]; then _mf=$(find . -maxdepth 4 -type f \\( -iname Makefile -o -iname GNUmakefile \\) ! -path './.theos/*' | head -n 1); [ -n \"$_mf\" ] && cd \"$(dirname \"$_mf\")\"; fi; } && make -j2 package FINALPACKAGE=1\(schemeEnv); __rc=$?; printf '\\n[3012-MAKE-EXIT:%d]\\n' $__rc"

        appendLog("[3012] Đã mở Terminal VPS và chạy make trực tiếp tại \(remoteDir)\n", runner: runner)
        buildStatusText = "Đang chạy make trực tiếp trên Terminal VPS..."
        sshService.sendPTYCommand(cmd)
        if !sshService.isConnected || sshService.connectionEpoch != initialEpoch {
            gate.finish(exitCode: nil)
        }

        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: 900 * 1_000_000_000)
            } catch {
                return
            }
            gate.finish(exitCode: nil)
        }
        defer { timeoutTask.cancel() }

        let completedExitCode: Int? = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
                gate.install(continuation)
            }
        } onCancel: {
            gate.finish(exitCode: nil)
        }

        guard !Task.isCancelled, directMakeGeneration == makeGen else { return }
        guard let exitCode = completedExitCode else {
            if !sshService.isConnected || sshService.connectionEpoch != initialEpoch || !sshService.isPTYReady {
                buildStatusText = "Mất kết nối SSH VPS khi đang make"
                appendLog("\n[3012] Kết nối SSH VPS đã ngắt trong khi đang chạy make.\n", runner: runner)
            } else {
                buildStatusText = "Quá thời gian chờ make trên VPS"
                appendLog("\n[3012] Quá thời gian chờ make trên Terminal VPS (900s).\n", runner: runner)
            }
            return
        }

        if exitCode == 0 {
            await pullCompiledArtifactsFromVPS(
                remoteProjectDir: remoteDir,
                localWorkspaceRoot: workspaceRoot,
                sshService: sshService,
                runner: runner,
                onWorkspaceChanged: onWorkspaceChanged
            )
        } else {
            buildStatusText = "make trên VPS báo lỗi (exit \(exitCode))"
            appendLog("\n[3012] make trên Terminal VPS thoát với mã lỗi \(exitCode).\n", runner: runner)
        }
    }

    // MARK: - Mode 2B: Private SSH VPS Build (Incremental Delta Sync + Persistent Workspace)
    private func buildViaPrivateSSHVPS(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard sshService.isConnected else {
            appendLog("[3012] Chưa kết nối SSH VPS. Hãy mở tab Remote SSH bên trái hoặc bấm 'Gắn VPS SSH' để đăng nhập VPS trước.\n", runner: runner)
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }
        guard isTheosWorkspace(workspaceRoot) else {
            appendLog("[3012] Chưa tìm thấy Makefile / control trong dự án hiện tại.\n", runner: runner)
            buildStatusText = "Thiếu Makefile Theos"
            return
        }

        guard let prepared = await prepareRemoteProjectOnVPS(
            workspaceRoot: workspaceRoot,
            sshService: sshService,
            runner: runner,
            workspace: workspace
        ) else {
            return
        }
        guard !Task.isCancelled else { return }

        let remoteDir = prepared.remoteDir
        lastRemoteBuildDir = remoteDir
        let schemeArg = packageScheme == .rootful ? "" : "THEOS_PACKAGE_SCHEME=\(packageScheme.rawValue)"
        let quotedDir = SSHWorkspaceService.shellQuote(remoteDir)

        buildStatusText = "Đang biên dịch Theos trên VPS (giữ cache .theos)..."
        let buildScript = """
        if [ -z "$THEOS" ]; then
          for _t in "$HOME/theos" "/opt/theos" "/var/theos" "/usr/local/theos"; do
            [ -d "$_t/makefiles" ] && export THEOS="$_t" && break
          done
        fi
        cd \(quotedDir) || exit 1
        if [ ! -f Makefile ] && [ ! -f GNUmakefile ]; then
          _mf=$(find . -maxdepth 4 -type f \\( -iname Makefile -o -iname GNUmakefile \\) ! -path './.theos/*' | head -n 1)
          if [ -n "$_mf" ]; then cd "$(dirname "$_mf")" || exit 1; fi
        fi
        rm -rf packages || exit 1
        find . -maxdepth 8 -path '*/.theos/obj/*' -type f -name '*.dylib' -delete 2>/dev/null || true
        make -j2 package FINALPACKAGE=1 \(schemeArg) 2>&1
        """
        let vpsOutput = await sshService.executeCommandOnVPS(buildScript)
        guard !Task.isCancelled else { return }
        appendLog(vpsOutput + "\n", runner: runner)

        if vpsOutput.hasPrefix("[SSH Error]")
            || vpsOutput.hasPrefix("Chưa kết nối SSH")
            || vpsOutput.contains("[Process exited with code") {
            buildStatusText = "Build trên VPS thất bại (kiểm tra log make)"
            return
        }

        await pullCompiledArtifactsFromVPS(
            remoteProjectDir: remoteDir,
            localWorkspaceRoot: workspaceRoot,
            sshService: sshService,
            runner: runner,
            onWorkspaceChanged: onWorkspaceChanged
        )
    }

    private func prepareRemoteProjectOnVPS(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?
    ) async -> (remoteDir: String, mountedLive: Bool)? {
        guard !Task.isCancelled else { return nil }
        let dirtyBeforeSave: [(URL, String)] = workspace?.openTabs
            .filter(\.isDirty)
            .map { ($0.fileURL, $0.content) } ?? []
        guard workspace?.saveAllTabs() != false else {
            buildStatusText = L10n.tr("Chưa lưu được mã nguồn", "Source files were not saved")
            return nil
        }
        onBeforeRemoteMake?()

        if let mountedRemote = sshService.remoteDirectoryBound(to: workspaceRoot) {
            buildStatusText = "Đang đồng bộ SFTP tab vừa lưu..."
            await sshService.flushPendingSFTPWrites(extraDirtyFiles: dirtyBeforeSave)
            guard !Task.isCancelled else { return nil }
            lastRemoteBuildDir = mountedRemote
            appendLog("[3012] Dự án đang mở trực tiếp từ VPS (\(mountedRemote)) — không cần gửi file zip.\n", runner: runner)
            return (mountedRemote, true)
        }

        buildStatusText = "Đang kiểm tra file thay đổi (SHA-256 delta)..."
        let slug = Self.sanitizeRemoteSlug(workspaceRoot.lastPathComponent)
        let homeOut = await sshService.executeCommandOnVPS("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled else { return nil }
        let homeBase = (homeOut.isEmpty || homeOut.contains("[SSH Error]") || !homeOut.hasPrefix("/")) ? "/tmp" : homeOut
        let remoteProjDir = "\(homeBase)/3012-Workspaces/\(slug)"
        let quotedProjDir = SSHWorkspaceService.shellQuote(remoteProjDir)

        let mkdirOut = await sshService.executeCommandOnVPS("mkdir -p \(quotedProjDir)")
        guard !Task.isCancelled else { return nil }
        if mkdirOut.contains("[Process exited with code") || mkdirOut.hasPrefix("[SSH Error]") {
            appendLog(mkdirOut + "\n", runner: runner)
            buildStatusText = "Không tạo được workspace trên VPS"
            return nil
        }

        let localFiles = await Task.detached(priority: .userInitiated) {
            Self.collectCleanLocalFiles(in: workspaceRoot)
        }.value
        guard !Task.isCancelled else { return nil }

        let hashCmd = "cd \(quotedProjDir) && find . -type f ! -path './.theos/*' ! -path './packages/*' ! -path './.git/*' -exec sha256sum {} + 2>/dev/null || true"
        let hashOut = await sshService.executeCommandOnVPS(hashCmd)
        guard !Task.isCancelled else { return nil }
        var remoteHashes: [String: String] = [:]
        for line in hashOut.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 66 else { continue }
            let hex = String(trimmed.prefix(64)).lowercased()
            guard hex.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else { continue }
            var pathPart = String(trimmed.dropFirst(64)).trimmingCharacters(in: .whitespaces)
            if pathPart.hasPrefix("*") { pathPart.removeFirst() }
            if pathPart.hasPrefix("./") { pathPart.removeFirst(2) }
            guard !pathPart.isEmpty else { continue }
            remoteHashes[pathPart] = hex
        }

        let changedFiles = localFiles.filter { remoteHashes[$0.relPath] != $0.sha256Hex }
        let localRelSet = Set(localFiles.map(\.relPath))
        let staleRemoteFiles = Set(remoteHashes.keys).subtracting(localRelSet).sorted()

        if !staleRemoteFiles.isEmpty {
            var idx = 0
            while idx < staleRemoteFiles.count {
                guard !Task.isCancelled else { return nil }
                let slice = staleRemoteFiles[idx..<min(idx + 40, staleRemoteFiles.count)]
                let joinedArgs = slice.map { SSHWorkspaceService.shellQuote("./\($0)") }.joined(separator: " ")
                _ = await sshService.executeCommandOnVPS("cd \(quotedProjDir) && rm -f \(joinedArgs)")
                idx += 40
            }
        }

        if changedFiles.isEmpty {
            appendLog("[3012] 0 file thay đổi (delta sync 0 KB) — giữ nguyên cache tại \(remoteProjDir)\n", runner: runner)
        } else {
            let neededDirs = Array(Set(changedFiles.compactMap { file -> String? in
                let parent = (file.relPath as NSString).deletingLastPathComponent
                return (parent.isEmpty || parent == ".") ? nil : "./\(parent)"
            })).sorted()

            if !neededDirs.isEmpty {
                var dIdx = 0
                while dIdx < neededDirs.count {
                    guard !Task.isCancelled else { return nil }
                    let slice = neededDirs[dIdx..<min(dIdx + 40, neededDirs.count)]
                    let joinedDirs = slice.map { SSHWorkspaceService.shellQuote($0) }.joined(separator: " ")
                    _ = await sshService.executeCommandOnVPS("cd \(quotedProjDir) && mkdir -p \(joinedDirs)")
                    dIdx += 40
                }
            }

            let totalBytes = changedFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let kb = max(1, Int(totalBytes / 1024))
            appendLog("[3012] Đồng bộ delta \(changedFiles.count)/\(localFiles.count) file thay đổi (\(kb) KB) -> \(remoteProjDir)...\n", runner: runner)
            buildStatusText = "Đang đồng bộ \(changedFiles.count) file thay đổi..."

            for file in changedFiles {
                guard !Task.isCancelled else { return nil }
                do {
                    let fileData = try Self.readBoundedRegularFileDataThrowing(at: file.fileURL, maxBytes: 64 * 1024 * 1024)
                    try await sshService.uploadDataViaSFTP(data: fileData, remotePath: "\(remoteProjDir)/\(file.relPath)")
                } catch {
                    if Task.isCancelled { return nil }
                    appendLog("[3012] Lỗi upload SFTP (\(file.relPath)): \(error.localizedDescription)\n", runner: runner)
                    buildStatusText = "Lỗi đồng bộ SFTP"
                    return nil
                }
            }
        }

        guard !Task.isCancelled else { return nil }
        lastRemoteBuildDir = remoteProjDir
        return (remoteProjDir, false)
    }

    public func pullCompiledArtifactsFromVPS(
        remoteProjectDir: String? = nil,
        localWorkspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard !Task.isCancelled else { return }
        guard sshService.isConnected else {
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }
        guard let searchDir = remoteProjectDir ?? lastRemoteBuildDir ?? sshService.remoteDirectoryBound(to: localWorkspaceRoot),
              !searchDir.isEmpty else {
            appendLog("[3012] Chưa xác định thư mục build trên VPS. Hãy chạy make trước hoặc gắn thư mục VPS.\n", runner: runner)
            buildStatusText = "Chưa có thư mục build trên VPS"
            return
        }

        let quotedDir = SSHWorkspaceService.shellQuote(searchDir)
        let findCmd = """
        cd \(quotedDir) && {
          find . -maxdepth 5 -type f -name '*.deb' -path '*/packages/*' -print 2>/dev/null;
          _merged=$(find . -maxdepth 6 -type f -name '*.dylib' \\( -path '*/.theos/obj/*.dylib' -o -path '*/.theos/obj/rootless/*.dylib' -o -path '*/.theos/obj/roothide/*.dylib' \\) ! -path '*/arm64/*' ! -path '*/arm64e/*' ! -path '*/armv7/*' ! -path '*/armv7s/*' ! -path '*/debug/*' -print 2>/dev/null);
          if [ -n "$_merged" ]; then
            printf '%s\\n' "$_merged";
          else
            find . -maxdepth 7 -type f -name '*.dylib' -path '*/.theos/obj/*' -print 2>/dev/null;
          fi;
        }
        """
        let listOut = await sshService.executeCommandOnVPS(findCmd)
        guard !Task.isCancelled else { return }
        let baseRemote = searchDir.hasSuffix("/") ? String(searchDir.dropLast()) : searchDir
        var seenNames: Set<String> = []
        let remoteArtifacts: [String] = listOut
            .components(separatedBy: .newlines)
            .compactMap { rawLine -> String? in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !trimmed.hasPrefix("[SSH Error]"),
                      !trimmed.hasPrefix("[Process exited"),
                      trimmed.hasSuffix(".deb") || trimmed.hasSuffix(".dylib") else {
                    return nil
                }
                let fullPath: String
                if trimmed.hasPrefix("/") {
                    fullPath = trimmed
                } else {
                    let cleanRel = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
                    fullPath = "\(baseRemote)/\(cleanRel)"
                }
                let fileName = (fullPath as NSString).lastPathComponent
                guard !fileName.isEmpty, fileName != ".", fileName != ".." else { return nil }
                guard seenNames.insert(fileName.lowercased()).inserted else { return nil }
                return fullPath
            }

        guard !remoteArtifacts.isEmpty else {
            buildStatusText = "Chưa thấy .deb/.dylib trong \(searchDir)"
            appendLog("[3012] Không tìm thấy file .deb/.dylib trong \(searchDir) (hãy kiểm tra lại output của make).\n", runner: runner)
            return
        }

        var fetched: [String] = []
        for path in remoteArtifacts {
            if Task.isCancelled { return }
            let fileName = (path as NSString).lastPathComponent
            guard Self.isSafeSingleArtifactFileName(fileName) else { continue }
            if let decoded = try? await sshService.downloadDataViaSFTP(remotePath: path) {
                if Task.isCancelled { return }
                guard let outURL = Self.prepareSafeWorkspaceWriteTarget(
                    workspaceRoot: localWorkspaceRoot,
                    relativeDirectories: ["packages"],
                    fileName: fileName
                ) else {
                    appendLog("[3012] Từ chối ghi \(fileName): đường dẫn packages/ chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
                    continue
                }
                do {
                    try decoded.write(to: outURL, options: .atomic)
                    fetched.append(fileName)
                } catch {
                    appendLog("[3012] Không ghi được \(fileName): \(error.localizedDescription)\n", runner: runner)
                }
            }
        }

        guard !Task.isCancelled else { return }
        refreshLocalPackages(in: localWorkspaceRoot)
        if fetched.isEmpty {
            buildStatusText = "Không tải được .deb/.dylib từ VPS"
        } else {
            let summary = fetched.joined(separator: ", ")
            appendLog("[3012] Đã tải từ VPS về packages/: \(summary)\n", runner: runner)
            buildStatusText = "Thành công (VPS): \(summary)"
            onWorkspaceChanged()
        }
    }

    // MARK: - Mode 3: Offline GitHub Actions + Clean .zip Export
    private func exportOfflineGitHubPackage(
        workspaceRoot: URL,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard !Task.isCancelled else { return }
        if let workflowPath = Self.prepareSafeWorkspaceWriteTarget(
            workspaceRoot: workspaceRoot,
            relativeDirectories: [".github", "workflows"],
            fileName: "theos-build.yml"
        ) {
            try? Self.githubWorkflowTemplate(scheme: packageScheme).write(to: workflowPath, atomically: true, encoding: .utf8)
        } else {
            appendLog("[3012] Từ chối ghi .github/workflows/theos-build.yml vì chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
        }

        guard let zipData = await Task.detached(priority: .userInitiated, operation: { () -> Data? in
            Self.createCleanTheosZipData(workspaceRoot: workspaceRoot)
        }).value else {
            if !Task.isCancelled {
                appendLog("[3012] Lỗi đóng gói .zip ngoại tuyến.\n", runner: runner)
                buildStatusText = "Lỗi nén .zip"
            }
            return
        }
        guard !Task.isCancelled else { return }

        let archiveName = "\(workspaceRoot.lastPathComponent)-Theos.zip"
        guard let outURL = Self.prepareSafeWorkspaceWriteTarget(
            workspaceRoot: workspaceRoot,
            relativeDirectories: ["packages"],
            fileName: archiveName
        ) else {
            appendLog("[3012] Từ chối ghi file .zip vì đường dẫn packages/ chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
            buildStatusText = "Lỗi ghi file"
            return
        }
        do {
            try zipData.write(to: outURL, options: .atomic)
            appendLog("[3012] Đã tạo .github/workflows/theos-build.yml và đóng gói sẵn sàng tại packages/\(archiveName).\n", runner: runner)
            buildStatusText = "Đã xuất \(archiveName)"
            onWorkspaceChanged()
        } catch {
            appendLog("[3012] Không ghi được file .zip: \(error.localizedDescription)\n", runner: runner)
            buildStatusText = "Lỗi ghi file"
        }
    }

    @MainActor
    @discardableResult
    public func syncMakefileSourceFiles(
        in workspace: WorkspaceManager,
        projectRoot: URL? = nil,
        isEnglish: Bool = false
    ) -> String {
        let fm = FileManager.default
        let rootURL = (projectRoot ?? workspace.rootURL).standardizedFileURL
        let makefileURL = ["GNUmakefile", "Makefile"]
            .map { rootURL.appendingPathComponent($0) }
            .first(where: { fm.fileExists(atPath: $0.path) })

        guard let targetURL = makefileURL,
              let rawContent = Self.readBoundedRegularUTF8String(at: targetURL, maxBytes: 2 * 1024 * 1024) else {
            return isEnglish
                ? "Makefile not found in project root."
                : "Chưa thấy file Makefile / GNUmakefile ở thư mục gốc."
        }

        let excludedDirs: Set<String> = [".git", ".theos", "packages", ".build", "node_modules", "__MACOSX"]
        let sourceExts: Set<String> = ["x", "xm", "xi", "xmi", "m", "mm", "c", "cpp", "cc", "cxx"]
        let headerExts: Set<String> = ["h", "hpp", "hh"]

        var sourceFiles: [String] = []
        var headerDirs: Set<String> = []
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        if let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                if Self.isSymbolicLinkViaLstat(url) {
                    continue
                }
                let isRealDir = Self.isNonSymlinkDirectory(url)
                if excludedDirs.contains(name) || name.hasPrefix(".3012") {
                    if isRealDir { enumerator.skipDescendants() }
                    continue
                }
                if isRealDir { continue }

                let itemCanon = WorkspaceManager.canonicalPath(url)
                guard itemCanon.hasPrefix(rootPrefix) else { continue }
                let relPath = String(itemCanon.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if relPath.isEmpty { continue }

                let ext = url.pathExtension.lowercased()
                if sourceExts.contains(ext) {
                    sourceFiles.append(relPath)
                } else if headerExts.contains(ext) {
                    let parentRel = (relPath as NSString).deletingLastPathComponent
                    if !parentRel.isEmpty && parentRel != "." {
                        headerDirs.insert(parentRel)
                    }
                }
            }
        }

        guard !sourceFiles.isEmpty else {
            return isEnglish
                ? "No .x/.xm/.m/.mm/.c/.cpp source files found in workspace."
                : "Không tìm thấy file nguồn .x/.xm/.m/.mm/.c/.cpp nào trong thư mục dự án."
        }

        let sortedSources = sourceFiles.sorted { a, b in
            let priorityNames = ["tweak.x", "tweak.xm", "main.m", "main.mm", "main.c"]
            let aPri = priorityNames.contains((a as NSString).lastPathComponent.lowercased()) ? 0 : 1
            let bPri = priorityNames.contains((b as NSString).lastPathComponent.lowercased()) ? 0 : 1
            if aPri != bPri { return aPri < bPri }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }

        let lines = rawContent.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        // Detect TWEAK_NAME or existing *_FILES prefix
        var detectedName: String? = nil
        var existingFilesPrefix: String? = nil
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") || trimmed.isEmpty { continue }
            if detectedName == nil, let eqRange = trimmed.range(of: "=") {
                let lhsRaw = trimmed[..<eqRange.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " :+?"))
                if lhsRaw == "TWEAK_NAME" || lhsRaw == "APPLICATION_NAME" || lhsRaw == "TOOL_NAME" {
                    let val = trimmed[eqRange.upperBound...].trimmingCharacters(in: .whitespaces)
                    if let firstToken = val.split(separator: " ").first, !firstToken.isEmpty {
                        detectedName = String(firstToken)
                    }
                } else if lhsRaw.hasSuffix("_FILES") && existingFilesPrefix == nil {
                    existingFilesPrefix = String(lhsRaw.dropLast(6))
                }
            }
        }

        let targetName = detectedName ?? existingFilesPrefix ?? "Tweak3012"
        let filesKey = "\(targetName)_FILES"
        let cflagsKey = "\(targetName)_CFLAGS"
        let replacementFilesLine = "\(filesKey) = \(sortedSources.joined(separator: " "))"

        var newLines: [String] = []
        var didReplaceFiles = false
        var didUpdateCflags = false
        let missingIncludeFlags = headerDirs.sorted().map { "-I./\($0)" }.filter { !rawContent.contains($0) }

        var idx = 0
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isComment = trimmed.hasPrefix("#")

            if !isComment, !didReplaceFiles, let eqRange = trimmed.range(of: "=") {
                let lhs = trimmed[..<eqRange.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " :+?"))
                let matchesExistingFiles = existingFilesPrefix.map { lhs == "\($0)_FILES" } ?? false
                if lhs == filesKey || matchesExistingFiles {
                    // Consume any trailing backslash-continuation lines
                    while idx < lines.count - 1 && lines[idx].trimmingCharacters(in: .whitespaces).hasSuffix("\\") {
                        idx += 1
                    }
                    newLines.append(replacementFilesLine)
                    didReplaceFiles = true
                    idx += 1
                    continue
                }
                if lhs == cflagsKey, !missingIncludeFlags.isEmpty, !didUpdateCflags {
                    newLines.append("\(line) \(missingIncludeFlags.joined(separator: " "))")
                    didUpdateCflags = true
                    idx += 1
                    continue
                }
            }

            newLines.append(line)
            idx += 1
        }

        if !didReplaceFiles {
            if let includeIdx = newLines.lastIndex(where: { $0.contains("tweak.mk") || $0.contains("application.mk") || $0.contains("tool.mk") }) {
                newLines.insert(replacementFilesLine, at: includeIdx)
            } else {
                newLines.append(replacementFilesLine)
            }
        }
        if !missingIncludeFlags.isEmpty && !didUpdateCflags {
            let extraFlagsLine = "\(cflagsKey) += \(missingIncludeFlags.joined(separator: " "))"
            if let includeIdx = newLines.lastIndex(where: { $0.contains("tweak.mk") || $0.contains("application.mk") || $0.contains("tool.mk") }) {
                newLines.insert(extraFlagsLine, at: includeIdx)
            } else {
                newLines.append(extraFlagsLine)
            }
        }

        let updatedContent = newLines.joined(separator: "\n")
        guard Self.isSafeNonSymlinkWriteTarget(targetURL) else {
            return isEnglish
                ? "Refused to write Makefile because target is a symlink or non-regular file."
                : "Từ chối ghi Makefile vì đích là symlink hoặc không phải tệp thường."
        }
        do {
            try updatedContent.write(to: targetURL, atomically: true, encoding: .utf8)
            workspace.reloadTree()
            if let tabIdx = workspace.openTabs.firstIndex(where: { $0.fileURL.standardizedFileURL == targetURL.standardizedFileURL }) {
                workspace.openTabs[tabIdx].content = updatedContent
                workspace.openTabs[tabIdx].savedContent = updatedContent
            }
            workspace.onFileSavedOrChanged?()
            if !workspace.suppressOutboundSyncEvents,
               let rel = workspace.relativePathIfInsideRoot(targetURL) {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: rel, content: updatedContent))
            }
            let flagNote = missingIncludeFlags.isEmpty ? "" : " (\(missingIncludeFlags.joined(separator: " ")))"
            return isEnglish
                ? "Synced \(sortedSources.count) source file(s) into \(filesKey)\(flagNote)."
                : "Đã đồng bộ \(sortedSources.count) file nguồn vào \(filesKey)\(flagNote)."
        } catch {
            return isEnglish
                ? "Failed to write Makefile: \(error.localizedDescription)"
                : "Không ghi được Makefile: \(error.localizedDescription)"
        }
    }

    // MARK: - Resilient Networking Helpers
    nonisolated private static func isMisconfiguredRootHost(_ rawURL: String) -> Bool {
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

    nonisolated private static func makeEphemeralTheosSession(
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

    nonisolated private static func isTransientNetworkError(_ error: Error) -> Bool {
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

    nonisolated private static func isTransientGatewayStatus(_ statusCode: Int) -> Bool {
        statusCode == 502 || statusCode == 504 || (520...524).contains(statusCode)
    }

    private func candidateBaseURLs(for primary: URL) -> [URL] {
        if primary.host?.lowercased() == "kaydus.xyz", let def = URL(string: Self.defaultServerURL) {
            return [def]
        }
        return [primary]
    }

    private func performTheosRequest(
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

    private func downloadTheosArtifactToFile(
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

    // MARK: - Helpers & Streaming CAS Scanner
    nonisolated private static func isSafeSingleArtifactFileName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty,
              fileName != ".",
              fileName != "..",
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("\0") else {
            return false
        }
        return true
    }

    nonisolated private static func isSafeExistingFileOrAbsent(_ url: URL) -> Bool {
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) == 0 {
            return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
        }
        return errno == ENOENT
    }

    nonisolated private static func isCanonicalPathInside(_ url: URL, canonicalRoot: String) -> Bool {
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        let canon = WorkspaceManager.canonicalPath(url)
        return canon.hasPrefix(rootPrefix)
    }

    nonisolated private static func prepareSafeWorkspaceWriteTarget(
        workspaceRoot: URL,
        relativeDirectories: [String],
        fileName: String
    ) -> URL? {
        guard isSafeSingleArtifactFileName(fileName) else { return nil }
        let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let fm = FileManager.default
        var currentDir = workspaceRoot
        for comp in relativeDirectories {
            guard isSafeSingleArtifactFileName(comp) else { return nil }
            currentDir = currentDir.appendingPathComponent(comp, isDirectory: true)
            var st = Darwin.stat()
            if Darwin.lstat(currentDir.path, &st) == 0 {
                guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                    return nil
                }
            } else if errno == ENOENT {
                do {
                    try fm.createDirectory(at: currentDir, withIntermediateDirectories: false)
                } catch {
                    return nil
                }
                var postSt = Darwin.stat()
                guard Darwin.lstat(currentDir.path, &postSt) == 0,
                      (UInt32(postSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                    return nil
                }
            } else {
                return nil
            }
            guard isCanonicalPathInside(currentDir, canonicalRoot: canonRoot) else {
                return nil
            }
        }
        let targetURL = currentDir.appendingPathComponent(fileName)
        guard isSafeExistingFileOrAbsent(targetURL),
              isCanonicalPathInside(targetURL, canonicalRoot: canonRoot) else {
            return nil
        }
        return targetURL
    }

    nonisolated private static func isValidJobID(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 128 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57)
                || (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || v == 45
                || v == 95
        }
    }

    nonisolated private static func isSensitiveTheosPackagingPath(
        relPath: String,
        itemName: String,
        isDirectory: Bool
    ) -> Bool {
        let lowerName = itemName.lowercased()
        if lowerName == ".ssh" || lowerName == ".aws" {
            return true
        }
        if isDirectory {
            return AgentContextSecretGuard.isSensitivePath(relPath)
        }
        if lowerName == ".env" || lowerName.hasPrefix(".env.") {
            return true
        }
        let ext = (itemName as NSString).pathExtension.lowercased()
        let sensitiveExts: Set<String> = [
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        if sensitiveExts.contains(ext) {
            return true
        }
        return AgentContextSecretGuard.isSensitivePath(relPath)
    }

    nonisolated private static func formatByteCount(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        if bytes < 1024 { return "\(bytes) B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    nonisolated private static func dataFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    nonisolated private static func casIndexCacheURL(for workspaceRoot: URL) -> URL {
        let canon = WorkspaceManager.canonicalPath(workspaceRoot)
        let digest = SHA256.hash(data: Data(canon.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return cachesDir.appendingPathComponent("3012_cas_index_v1_\(hex).json")
    }

    nonisolated private static func scanWorkspaceForCAS(workspaceRoot: URL) -> CASWorkspaceScan {
        let fm = FileManager.default
        let projectName = sanitizeRemoteSlug(workspaceRoot.lastPathComponent)
        let excludedDirs: Set<String> = [
            ".git", ".theos", "packages", ".build", "build",
            "node_modules", "__MACOSX", ".swiftpm", "DerivedData", "__pycache__",
            ".ssh", ".aws"
        ]
        let excludedDirSuffixes = [".dsym", ".xcarchive"]
        let excludedFileExts: Set<String> = [
            "ipa", "tipa", "deb", "dmg", "iso",
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"

        let cacheURL = casIndexCacheURL(for: workspaceRoot)
        var previousCache: [String: CASCachedFileRecord] = [:]
        if let raw = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode([String: CASCachedFileRecord].self, from: raw) {
            previousCache = decoded
        }

        var nextCache: [String: CASCachedFileRecord] = [:]
        var files: [CASManifestEntry] = []
        var chunksByHash: [String: CASChunkLoc] = [:]
        var orderedUniqueHashes: [String] = []
        var seenUniqueHashes: Set<String> = []
        var totalBytes: Int64 = 0
        var cacheHits = 0
        var truncatedReason: String? = nil

        guard let enumerator = fm.enumerator(
            at: workspaceRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            return CASWorkspaceScan(
                projectName: projectName,
                totalBytes: 0,
                files: [],
                chunksByHash: [:],
                orderedUniqueHashes: [],
                cacheHits: 0,
                truncatedReason: "Không thể đọc thư mục dự án."
            )
        }

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            if isSymbolicLinkViaLstat(url) {
                continue
            }
            let isRealDir = isNonSymlinkDirectory(url)
            if excludedDirs.contains(name)
                || excludedDirSuffixes.contains(where: { lowerName.hasSuffix($0) })
                || name.hasPrefix(".3012")
                || name == ".DS_Store" {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            var itemStat = Darwin.stat()
            guard Darwin.lstat(url.path, &itemStat) == 0,
                  (UInt32(itemStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                continue
            }
            let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])

            let ext = url.pathExtension.lowercased()
            if excludedFileExts.contains(ext) || lowerName.hasSuffix("-theos.zip") {
                continue
            }

            let canonicalItem = WorkspaceManager.canonicalPath(url)
            guard canonicalItem.hasPrefix(rootPrefix) else { continue }
            let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty, !rel.contains(".."), rel.count <= 240 else { continue }
            guard rel.split(separator: "/").count <= 12 else { continue }
            if isSensitiveTheosPackagingPath(relPath: rel, itemName: name, isDirectory: false) {
                continue
            }

            if files.count >= maxCommunityProjectFiles {
                truncatedReason = "Dự án vượt quá giới hạn \(maxCommunityProjectFiles) file."
                break
            }

            let fileSize = Int64(rv?.fileSize ?? 0)
            totalBytes += fileSize
            if totalBytes > maxCommunityProjectBytes {
                let maxMB = maxCommunityProjectBytes / (1024 * 1024)
                truncatedReason = "Tổng dung lượng mã nguồn & tài nguyên vượt quá giới hạn \(maxMB) MB."
                break
            }

            let mtimeMs: Int64
            if let mdate = rv?.contentModificationDate {
                let rawMs = (mdate.timeIntervalSince1970 * 1000.0).rounded()
                mtimeMs = (rawMs.isFinite && rawMs >= -9.0e18 && rawMs <= 9.0e18) ? Int64(rawMs) : 0
            } else {
                mtimeMs = 0
            }

            let posixPerms = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
            let isExec: Bool = (posixPerms & 0o111) != 0

            var chunkHashes: [String] = []
            var chunkLocs: [CASChunkLoc] = []
            var usedCache = false

            if fileSize == 0 {
                usedCache = true
            } else if let cached = previousCache[rel],
                      cached.size == fileSize,
                      cached.mtimeMs == mtimeMs {
                let expectedCount = Int((fileSize + Int64(casChunkSize) - 1) / Int64(casChunkSize))
                if cached.chunks.count == expectedCount {
                    var builtLocs: [CASChunkLoc] = []
                    var allValid = true
                    for (idx, hex) in cached.chunks.enumerated() {
                        let low = hex.lowercased()
                        guard low.count == 64, let raw = dataFromHex(low), raw.count == 32 else {
                            allValid = false
                            break
                        }
                        let offset = UInt64(idx) * UInt64(casChunkSize)
                        let rem = fileSize - Int64(offset)
                        let len = Int(min(Int64(casChunkSize), rem))
                        builtLocs.append(CASChunkLoc(
                            fileURL: url,
                            offset: offset,
                            length: len,
                            sha256Hex: low,
                            sha256Raw: raw
                        ))
                    }
                    if allValid {
                        chunkHashes = builtLocs.map(\.sha256Hex)
                        chunkLocs = builtLocs
                        usedCache = true
                        cacheHits += 1
                    }
                }
            }

            if !usedCache && fileSize > 0 {
                do {
                    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard fd >= 0 else { continue }
                    defer { _ = Darwin.close(fd) }
                    var fSt = Darwin.stat()
                    guard Darwin.fstat(fd, &fSt) == 0,
                          (UInt32(fSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                        continue
                    }
                    let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    var offset: UInt64 = 0
                    while offset < UInt64(fileSize) {
                        let chunkStart = offset
                        let chunkTarget = Int(min(Int64(casChunkSize), fileSize - Int64(chunkStart)))
                        var hasher = SHA256()
                        var chunkRead = 0
                        while chunkRead < chunkTarget {
                            let step = min(1_048_576, chunkTarget - chunkRead)
                            let sliceData: Data? = try autoreleasepool {
                                try fh.read(upToCount: step)
                            }
                            guard let slice = sliceData, !slice.isEmpty else { break }
                            hasher.update(data: slice)
                            chunkRead += slice.count
                        }
                        guard chunkRead > 0 else { break }
                        let digest = Data(hasher.finalize())
                        let hex = digest.map { String(format: "%02x", $0) }.joined()
                        chunkHashes.append(hex)
                        chunkLocs.append(CASChunkLoc(
                            fileURL: url,
                            offset: chunkStart,
                            length: chunkRead,
                            sha256Hex: hex,
                            sha256Raw: digest
                        ))
                        offset += UInt64(chunkRead)
                    }
                } catch {
                    continue
                }
            }

            nextCache[rel] = CASCachedFileRecord(
                size: fileSize,
                mtimeMs: mtimeMs,
                exec: isExec,
                chunks: chunkHashes
            )
            files.append(CASManifestEntry(
                path: rel,
                size: fileSize,
                chunks: chunkHashes,
                exec: isExec
            ))
            for loc in chunkLocs {
                if loc.sha256Hex != emptyFileSHA256 {
                    if chunksByHash[loc.sha256Hex] == nil {
                        chunksByHash[loc.sha256Hex] = loc
                    }
                    if !seenUniqueHashes.contains(loc.sha256Hex) {
                        seenUniqueHashes.insert(loc.sha256Hex)
                        orderedUniqueHashes.append(loc.sha256Hex)
                    }
                }
            }
        }

        if truncatedReason == nil, let encoded = try? JSONEncoder().encode(nextCache) {
            try? encoded.write(to: cacheURL, options: .atomic)
        }

        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return CASWorkspaceScan(
            projectName: projectName,
            totalBytes: totalBytes,
            files: files,
            chunksByHash: chunksByHash,
            orderedUniqueHashes: orderedUniqueHashes,
            cacheHits: cacheHits,
            truncatedReason: truncatedReason
        )
    }

    nonisolated private static func writeCASBatchTempFile(batch: [CASChunkLoc]) -> URL? {
        guard !batch.isEmpty else { return nil }
        let fm = FileManager.default
        let batchURL = fm.temporaryDirectory.appendingPathComponent("3012_cas_batch_\(UUID().uuidString).bin")
        guard fm.createFile(atPath: batchURL.path, contents: nil) else { return nil }

        do {
            let outHandle = try FileHandle(forWritingTo: batchURL)
            defer { try? outHandle.close() }

            var header = Data("3012CAS1".utf8)
            var beCount = UInt32(batch.count).bigEndian
            withUnsafeBytes(of: &beCount) { header.append(contentsOf: $0) }
            try outHandle.write(contentsOf: header)

            for loc in batch {
                var meta = Data()
                meta.append(loc.sha256Raw)
                var beLen = UInt32(loc.length).bigEndian
                withUnsafeBytes(of: &beLen) { meta.append(contentsOf: $0) }
                try outHandle.write(contentsOf: meta)

                if loc.length > 0 {
                    let fd = Darwin.open(loc.fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard fd >= 0 else {
                        try? fm.removeItem(at: batchURL)
                        return nil
                    }
                    defer { _ = Darwin.close(fd) }
                    var fSt = Darwin.stat()
                    guard Darwin.fstat(fd, &fSt) == 0,
                          (UInt32(fSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                        try? fm.removeItem(at: batchURL)
                        return nil
                    }
                    let inHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    try inHandle.seek(toOffset: loc.offset)
                    var left = loc.length
                    while left > 0 {
                        let step = min(524_288, left)
                        let sliceOpt: Data? = try autoreleasepool {
                            try inHandle.read(upToCount: step)
                        }
                        guard let slice = sliceOpt, !slice.isEmpty else {
                            try? fm.removeItem(at: batchURL)
                            return nil
                        }
                        try outHandle.write(contentsOf: slice)
                        left -= slice.count
                    }
                }
            }
            return batchURL
        } catch {
            try? fm.removeItem(at: batchURL)
            return nil
        }
    }
    private func appendLog(_ text: String, runner: CodeRunnerService?) {
        buildLog += text
        if buildLog.count > 120_000 {
            buildLog = String(buildLog.suffix(100_000))
        }
        runner?.consoleOutput = buildLog
    }

    private func normalizedBaseURL() -> URL? {
        var raw = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || Self.isMisconfiguredRootHost(raw) {
            raw = Self.defaultServerURL
        }
        if !raw.hasPrefix("http://") && !raw.hasPrefix("https://") {
            raw = "https://" + raw
        }
        while raw.hasSuffix("/") { raw.removeLast() }
        return URL(string: raw)
    }

    private struct LocalDeltaFile: Sendable {
        let relPath: String
        let fileURL: URL
        let sizeBytes: Int64
        let sha256Hex: String
    }

    nonisolated private static func sanitizeRemoteSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character("-") }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return collapsed.isEmpty ? "project" : String(collapsed.prefix(48))
    }

    nonisolated private static func isSymbolicLinkViaLstat(_ url: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    nonisolated private static func isNonSymlinkDirectory(_ url: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    nonisolated private static func collectCleanLocalFiles(in workspaceRoot: URL) -> [LocalDeltaFile] {
        let fm = FileManager.default
        let excludedDirs: Set<String> = [
            ".git", ".theos", "packages", ".build", "build",
            "node_modules", "__MACOSX", ".swiftpm", "DerivedData", "__pycache__",
            ".ssh", ".aws"
        ]
        let excludedDirSuffixes = [".dsym", ".xcarchive"]
        let excludedFileExts: Set<String> = [
            "ipa", "tipa", "deb", "dmg", "iso",
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"

        var results: [LocalDeltaFile] = []
        guard let enumerator = fm.enumerator(
            at: workspaceRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return results
        }

        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            if isSymbolicLinkViaLstat(url) {
                continue
            }
            let isRealDir = isNonSymlinkDirectory(url)
            if excludedDirs.contains(name)
                || excludedDirSuffixes.contains(where: { lowerName.hasSuffix($0) })
                || name.hasPrefix(".3012")
                || name == ".DS_Store" {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }

            let ext = url.pathExtension.lowercased()
            if excludedFileExts.contains(ext) || lowerName.hasSuffix("-theos.zip") {
                continue
            }

            let canonicalItem = WorkspaceManager.canonicalPath(url)
            guard canonicalItem.hasPrefix(rootPrefix) else { continue }
            let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty, !rel.contains("..") else { continue }
            if isSensitiveTheosPackagingPath(relPath: rel, itemName: name, isDirectory: false) {
                continue
            }
            let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            var st = Darwin.stat()
            guard Darwin.fstat(fd, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                  st.st_size >= 0 else {
                _ = Darwin.close(fd)
                continue
            }
            let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var hasher = SHA256()
            var fileSize: Int64 = 0
            var readFailed = false
            do {
                defer { try? fh.close() }
                while true {
                    if Task.isCancelled {
                        readFailed = true
                        break
                    }
                    let chunk: Data? = try autoreleasepool {
                        try fh.read(upToCount: 262_144)
                    }
                    guard let slice = chunk, !slice.isEmpty else { break }
                    hasher.update(data: slice)
                    fileSize += Int64(slice.count)
                }
            } catch {
                readFailed = true
            }
            if readFailed { continue }
            let digest = hasher.finalize()
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            results.append(LocalDeltaFile(relPath: rel, fileURL: url, sizeBytes: fileSize, sha256Hex: hex))
        }
        return results
    }

    nonisolated private static func readBoundedRegularFileData(at url: URL, maxBytes: Int) -> Data? {
        try? readBoundedRegularFileDataThrowing(at: url, maxBytes: maxBytes)
    }

    nonisolated private static func readBoundedRegularFileDataThrowing(at url: URL, maxBytes: Int) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "Could not open regular file safely: \(url.lastPathComponent)"]
            )
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1010,
                userInfo: [NSLocalizedDescriptionKey: "Refused to read non-regular file: \(url.lastPathComponent)"]
            )
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1011,
                userInfo: [NSLocalizedDescriptionKey: "File exceeds size limit (\(maxBytes / (1024 * 1024)) MiB): \(url.lastPathComponent)"]
            )
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1011,
                userInfo: [NSLocalizedDescriptionKey: "File exceeds size limit (\(maxBytes / (1024 * 1024)) MiB): \(url.lastPathComponent)"]
            )
        }
        return data
    }

    nonisolated private static func readBoundedRegularUTF8String(at url: URL, maxBytes: Int = 2 * 1024 * 1024) -> String? {
        guard let data = readBoundedRegularFileData(at: url, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated private static func isSafeNonSymlinkWriteTarget(_ url: URL) -> Bool {
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) == 0 {
            return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
        }
        return errno == ENOENT
    }

    nonisolated private static func createCleanTheosZipData(workspaceRoot: URL) -> Data? {
        let fm = FileManager.default
        let maxTotalZipBytes: Int64 = 128 * 1024 * 1024
        var stagedBytes: Int64 = 0
        let stageID = UUID().uuidString
        let stageParent = fm.temporaryDirectory.appendingPathComponent("3012_stage_\(stageID)", isDirectory: true)
        let projectStage = stageParent.appendingPathComponent(workspaceRoot.lastPathComponent, isDirectory: true)
        let destZip = fm.temporaryDirectory.appendingPathComponent("3012_theos_\(stageID).zip")

        defer {
            try? fm.removeItem(at: stageParent)
            try? fm.removeItem(at: destZip)
        }

        do {
            try fm.createDirectory(at: projectStage, withIntermediateDirectories: true)
            let excludedDirs: Set<String> = [
                ".git", ".theos", "packages", ".build", "build",
                "node_modules", "__MACOSX", ".swiftpm", "DerivedData", "__pycache__",
                ".ssh", ".aws"
            ]
            let excludedDirSuffixes = [".dsym", ".xcarchive"]
            let excludedFileExts: Set<String> = [
                "ipa", "tipa", "deb", "dmg", "iso",
                "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
            ]
            let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
            let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
            if let enumerator = fm.enumerator(
                at: workspaceRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) {
                for case let url as URL in enumerator {
                    let name = url.lastPathComponent
                    let lowerName = name.lowercased()
                    if isSymbolicLinkViaLstat(url) {
                        continue
                    }
                    let isDir = isNonSymlinkDirectory(url)
                    if excludedDirs.contains(name)
                        || excludedDirSuffixes.contains(where: { lowerName.hasSuffix($0) })
                        || name.hasPrefix(".3012")
                        || name == ".DS_Store" {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    if !isDir {
                        let ext = url.pathExtension.lowercased()
                        if excludedFileExts.contains(ext) || lowerName.hasSuffix("-theos.zip") {
                            continue
                        }
                    }
                    let canonicalItem = WorkspaceManager.canonicalPath(url)
                    guard canonicalItem.hasPrefix(rootPrefix) else {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    guard !rel.isEmpty else { continue }
                    if isSensitiveTheosPackagingPath(relPath: rel, itemName: name, isDirectory: isDir) {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let targetURL = projectStage.appendingPathComponent(rel)
                    if isDir {
                        try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                    } else {
                        var itemStat = Darwin.stat()
                        guard Darwin.lstat(url.path, &itemStat) == 0,
                              (UInt32(itemStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                              itemStat.st_size >= 0 else {
                            continue
                        }
                        guard itemStat.st_size <= maxTotalZipBytes - stagedBytes else {
                            return nil
                        }
                        stagedBytes += itemStat.st_size
                        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.copyItem(at: url, to: targetURL)
                    }
                }
            }

            try fm.zipItem(at: projectStage, to: destZip, shouldKeepParent: true)
            return readBoundedRegularFileData(at: destZip, maxBytes: Int(maxTotalZipBytes))
        } catch {
            return nil
        }
    }

    nonisolated private static func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func sanitizeSymbolName(_ raw: String, fallback: String) -> String {
        let allowed = raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
        var out = String(String.UnicodeScalarView(allowed))
        if let first = out.first, first.isNumber {
            out = "T" + out
        }
        return out.isEmpty ? fallback : out
    }

    private static func githubWorkflowTemplate(scheme: TheosPackageScheme) -> String {
        let schemeLine = scheme == .rootful ? "" : " THEOS_PACKAGE_SCHEME=\(scheme.rawValue)"
        return """
        name: Build Theos Tweak

        on:
          workflow_dispatch:
          push:

        jobs:
          build:
            runs-on: ubuntu-22.04
            container:
              image: ghcr.io/theos/theos:latest
            steps:
              - uses: actions/checkout@v4
              - name: Build .deb & .dylib
                run: make -j2 package FINALPACKAGE=1\(schemeLine)
              - uses: actions/upload-artifact@v4
                with:
                  name: theos-packages
                  path: |
                    packages/*.deb
                    .theos/obj/*.dylib
        """
    }
}
