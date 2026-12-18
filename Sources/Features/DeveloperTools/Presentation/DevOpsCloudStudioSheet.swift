import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

// MARK: - Redirect-Sanitized Ephemeral HTTP Delegate (Cloud Deploy)

private final class CloudAPIRedirectSanitizer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    let allowedHost: String

    private let stateLock = NSLock()
    private var _didFinishMetrics = false
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    init(allowedHost: String) {
        self.allowedHost = allowedHost.lowercased()
    }

    var didConnectToNonPublicIP: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didConnectToNonPublicIP
    }

    var blockedPeerIP: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _blockedPeerIP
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

    private func recordMetricsPeerIPCheck(nonPublicIP: String?) {
        stateLock.lock()
        if let nonPublicIP {
            _didConnectToNonPublicIP = true
            if _blockedPeerIP == nil {
                _blockedPeerIP = nonPublicIP
            }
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

    static func isPublicIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        if b0 == 0 { return false }
        if b0 == 10 { return false }
        if b0 == 100 && (b1 & 0xC0) == 64 { return false }
        if b0 == 127 { return false }
        if b0 == 169 && b1 == 254 { return false }
        if b0 == 172 && (b1 & 0xF0) == 16 { return false }
        if b0 == 192 && b1 == 0 && b2 == 0 { return false }
        if b0 == 192 && b1 == 0 && b2 == 2 { return false }
        if b0 == 192 && b1 == 168 { return false }
        if b0 == 198 && (b1 == 18 || b1 == 19) { return false }
        if b0 == 198 && b1 == 51 && b2 == 100 { return false }
        if b0 == 203 && b1 == 0 && b2 == 113 { return false }
        if b0 >= 224 { return false }
        return true
    }

    static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        // :: (unspecified)
        if bytes.allSatisfy({ $0 == 0 }) { return false }
        // ::1 (loopback)
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }
        // ::ffff:0:0/96 (IPv4-mapped IPv6)
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // ::ffff:0:0:0/96 (IPv4-translated SIIT)
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // ::/96 (deprecated IPv4-compatible IPv6)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false }
        // 64:ff9b::/96 (NAT64 well-known) and 64:ff9b:1::/48 (NAT64 local-use)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return false }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
            }
            return false
        }
        // 2002::/16 (6to4 — embedded IPv4 in bytes 2..5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // 2001::/32 (Teredo)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return false }
        // fc00::/7 (ULA)
        if (bytes[0] & 0xFE) == 0xFC { return false }
        // fe80::/10 (link-local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        // fec0::/10 (deprecated site-local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false }
        // ff00::/8 (multicast)
        if bytes[0] == 0xFF { return false }
        // 2001:db8::/32 (documentation)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false }
        // 100::/64 (discard-only)
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return false }
        return true
    }

    static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        var cleaned = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        if let pct = cleaned.firstIndex(of: "%") {
            cleaned = String(cleaned[..<pct])
        }
        guard !cleaned.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &addr4) == 1 {
            return isPublicIPv4(addr4)
        }
        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }
        return false
    }

    static func resolveAndValidatePublicHost(_ rawHost: String, port: Int = 443) -> Bool {
        var cleanHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        while cleanHost.hasSuffix(".") {
            cleanHost.removeLast()
        }
        guard !cleanHost.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleanHost, &addr4) == 1 {
            return isPublicIPv4(addr4)
        }
        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleanHost, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, String(port), &hints, &resultPtr)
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
                guard isPublicIPv4(sin.sin_addr) else { return false }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                guard isPublicIPv6(sin6.sin6_addr) else { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              CloudDeployCore.isSafePublicHTTPSURL(nextURL.absoluteString),
              let newHostRaw = nextURL.host,
              !newHostRaw.isEmpty else {
            completionHandler(nil)
            return
        }
        let newPort = nextURL.port ?? 443
        guard Self.resolveAndValidatePublicHost(newHostRaw, port: newPort) else {
            completionHandler(nil)
            return
        }
        let originalHost = task.originalRequest?.url?.host?.lowercased() ?? allowedHost
        let originalPort = task.originalRequest?.url?.port ?? 443
        let newHost = newHostRaw.lowercased()
        var sanitized = request
        if newHost != originalHost || newHost != allowedHost || newPort != originalPort {
            let blockedLower: Set<String> = [
                "authorization",
                "proxy-authorization",
                "cookie",
                "x-api-key"
            ]
            if let existingHeaders = sanitized.allHTTPHeaderFields {
                for key in existingHeaders.keys where blockedLower.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitized.setValue(nil, forHTTPHeaderField: "X-API-Key")
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blockedIP: String? = nil
        var verifiedPublicPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                continue
            }
            guard let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                blockedIP = "unverified-peer"
                break
            }
            if !Self.isPublicIPAddressString(rawAddress) {
                blockedIP = rawAddress
                break
            }
            verifiedPublicPeerCount += 1
        }
        if blockedIP == nil && verifiedPublicPeerCount == 0 {
            blockedIP = "unverified-peer"
        }
        if blockedIP != nil {
            task.cancel()
        }
        recordMetricsPeerIPCheck(nonPublicIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if error != nil {
            drainMetricsWaiters()
        }
    }
}

// MARK: - Single-Resume Thread-Safe TCP Port Probe Controller

private enum TCPProbeOutcome: Sendable {
    case reachable(latencyMs: Int)
    case failed(reason: String, latencyMs: Int)
    case timedOut
    case cancelled
}

private final class TCPProbeController: @unchecked Sendable {
    private let lock = NSLock()
    private var finished: Bool = false
    private var connection: NWConnection?
    private var timeoutWorkItem: DispatchWorkItem?
    private var continuation: CheckedContinuation<TCPProbeOutcome, Never>?
    private let queue = DispatchQueue(label: "com.dev.app3012.tcpprobe", qos: .userInitiated)

    func probe(host: String, port: UInt16, timeoutSeconds: Double = 4.0) async -> TCPProbeOutcome {
        let start = Date()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                self.beginProbe(
                    host: host,
                    port: port,
                    timeoutSeconds: timeoutSeconds,
                    start: start,
                    continuation: cont
                )
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func beginProbe(
        host: String,
        port: UInt16,
        timeoutSeconds: Double,
        start: Date,
        continuation cont: CheckedContinuation<TCPProbeOutcome, Never>
    ) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            cont.resume(returning: .failed(reason: "Invalid port", latencyMs: 0))
            return
        }
        let nwHost = NWEndpoint.Host(host)
        let conn = NWConnection(host: nwHost, port: nwPort, using: .tcp)

        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.finish(.timedOut)
        }

        // Attach state handler BEFORE exposing `conn` under lock so `cancel()` cannot race handler installation.
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000.0))
            switch state {
            case .ready:
                self.finish(.reachable(latencyMs: elapsedMs))
            case .waiting(let error):
                self.finish(.failed(reason: error.localizedDescription, latencyMs: elapsedMs))
            case .failed(let error):
                self.finish(.failed(reason: error.localizedDescription, latencyMs: elapsedMs))
            case .cancelled:
                self.finish(.cancelled)
            default:
                break
            }
        }

        lock.lock()
        if finished {
            lock.unlock()
            conn.stateUpdateHandler = nil
            conn.cancel()
            cont.resume(returning: .cancelled)
            return
        }
        self.connection = conn
        self.timeoutWorkItem = timeoutItem
        self.continuation = cont
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)
        lock.unlock()
    }

    func cancel() {
        finish(.cancelled)
    }

    private func finish(_ outcome: TCPProbeOutcome) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let conn = connection
        let item = timeoutWorkItem
        let cont = continuation
        connection = nil
        timeoutWorkItem = nil
        continuation = nil
        lock.unlock()

        item?.cancel()
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        cont?.resume(returning: outcome)
    }
}

// MARK: - DevOps & Cloud Studio Sheet

public struct DevOpsCloudStudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject private var vault = BiometricVaultService.shared

    private enum StudioTab: Int, CaseIterable, Identifiable {
        case docker = 0
        case vpsOps = 1
        case multiDB = 2
        case cloud = 3
        case sftpJump = 4
        case netCrypto = 5

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .docker: return "Docker"
            case .vpsOps: return "VPS Ops"
            case .multiDB: return "Multi-DB"
            case .cloud: return "Cloud"
            case .sftpJump: return "SFTP/Jump"
            case .netCrypto: return "Net/Crypto"
            }
        }

        var icon: String {
            switch self {
            case .docker: return "shippingbox.fill"
            case .vpsOps: return "server.rack"
            case .multiDB: return "cylinder.split.1x2"
            case .cloud: return "icloud.and.arrow.up"
            case .sftpJump: return "folder.fill"
            case .netCrypto: return "wrench.and.screwdriver.fill"
            }
        }
    }

    private enum TransformMode: String, CaseIterable, Identifiable {
        case base64Encode = "Base64 Enc"
        case base64Decode = "Base64 Dec"
        case base64URLEncode = "B64URL Enc"
        case base64URLDecode = "B64URL Dec"
        case urlEncode = "URL Enc"
        case urlDecode = "URL Dec"
        case hexEncode = "Hex Enc"
        case hexDecode = "Hex Dec"
        case sha256 = "SHA-256"
        case uuidv4 = "UUID v4"

        var id: String { rawValue }
    }

    private struct ConfirmationEnvelope: Identifiable {
        let id = UUID()
        let action: PendingConfirmation
        let expectedSSHEpoch: UInt64
        let expectedRoot: URL
    }

    private enum PendingConfirmation {
        case dockerStop(container: String)
        case dockerComposeDown(composeDir: String?)
        case vpsServiceAction(manager: VPSServiceManagerKind, name: String, action: VPSServiceAction)
        case dbMutatingQuery(config: DBConnectionConfig, query: String)
        case cloudTriggerDeploy(provider: CloudDeployProvider, spec: CloudAPIRequestSpec, expectedHost: String)
        case sftpChmod(remotePath: String, octal: String)

        var requiresSSHMatch: Bool {
            switch self {
            case .cloudTriggerDeploy:
                return false
            case .dockerStop, .dockerComposeDown, .vpsServiceAction, .dbMutatingQuery, .sftpChmod:
                return true
            }
        }

        var title: String {
            switch self {
            case .dockerStop:
                return L10n.tr("Dừng Container Docker?", "Stop Docker Container?")
            case .dockerComposeDown:
                return L10n.tr("Chạy Docker Compose Down?", "Run Docker Compose Down?")
            case .vpsServiceAction(_, _, let action):
                return L10n.tr("Xác nhận \(action.rawValue) dịch vụ VPS?", "Confirm VPS Service \(action.rawValue)?")
            case .dbMutatingQuery:
                return L10n.tr("Truy vấn có thay đổi dữ liệu!", "Mutating Database Command!")
            case .cloudTriggerDeploy(let provider, _, _):
                return L10n.tr("Kích hoạt Deploy \(provider.displayName)?", "Trigger \(provider.displayName) Deploy?")
            case .sftpChmod:
                return L10n.tr("Áp dụng quyền chmod trên VPS?", "Apply chmod Permissions on VPS?")
            }
        }

        var message: String {
            switch self {
            case .dockerStop(let container):
                return L10n.tr(
                    "Dừng container '\(container)' trên VPS SSH hiện tại?",
                    "Stop container '\(container)' on the connected SSH VPS?"
                )
            case .dockerComposeDown(let dir):
                let dirLabel = dir.map { " (\($0))" } ?? ""
                return L10n.tr(
                    "Thao tác `docker compose down`\(dirLabel) sẽ dừng và gỡ các container trong stack hiện tại.",
                    "`docker compose down`\(dirLabel) will stop and remove containers in the current compose stack."
                )
            case .vpsServiceAction(let manager, let name, let action):
                return L10n.tr(
                    "Thực thi `\(manager.rawValue) \(action.rawValue)` cho dịch vụ '\(name)' trên VPS?",
                    "Execute `\(manager.rawValue) \(action.rawValue)` for service '\(name)' on VPS?"
                )
            case .dbMutatingQuery(let config, let query):
                let preview = String(query.prefix(160))
                return L10n.tr(
                    "Lệnh \(config.engine.displayName) này có thể sửa hoặc xóa dữ liệu:\n\(preview)",
                    "This \(config.engine.displayName) command may modify or delete data:\n\(preview)"
                )
            case .cloudTriggerDeploy(let provider, _, _):
                return L10n.tr(
                    "Gửi yêu cầu triển khai mới lên \(provider.displayName)?",
                    "Send a new deployment trigger request to \(provider.displayName)?"
                )
            case .sftpChmod(let path, let octal):
                return L10n.tr(
                    "Đặt quyền `chmod \(octal)` cho tệp/thư mục:\n\(path)",
                    "Set `chmod \(octal)` on remote path:\n\(path)"
                )
            }
        }

        var confirmButtonLabel: String {
            switch self {
            case .dockerStop: return L10n.tr("Dừng Container", "Stop Container")
            case .dockerComposeDown: return "Compose Down"
            case .vpsServiceAction(_, _, let action): return action.rawValue.capitalized
            case .dbMutatingQuery: return L10n.tr("Vẫn thực thi", "Execute Anyway")
            case .cloudTriggerDeploy: return L10n.tr("Deploy ngay", "Trigger Deploy")
            case .sftpChmod(_, let octal): return "chmod \(octal)"
            }
        }
    }

    // Shared Studio State
    @State private var selectedTab: StudioTab
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil
    @State private var pendingConfirmation: ConfirmationEnvelope? = nil

    // Tab 0 — Docker (#25)
    @State private var dockerContainers: [DockerContainerInfo] = []
    @State private var dockerComposeDir: String = ""
    @State private var dockerLogTarget: String = ""
    @State private var dockerLogTail: Int = 100
    @State private var dockerLogsOutput: String = ""
    @State private var dockerComposeOutput: String = ""
    @State private var isLoadingDocker: Bool = false
    @State private var dockerRunID: UInt64 = 0

    // Tab 1 — VPS Ops (#26)
    @State private var vpsSnapshot: VPSOpsSnapshot? = nil
    @State private var vpsServiceOutput: String = ""
    @State private var isLoadingVPSOps: Bool = false
    @State private var vpsOpsRunID: UInt64 = 0
    @State private var sslHostInput: String = ""
    @State private var sslPortInput: String = "443"
    @State private var sslCertStatus: VPSSSLCertStatus? = nil
    @State private var isCheckingSSL: Bool = false
    @State private var sslRunID: UInt64 = 0

    // Tab 2 — Multi-DB (#27)
    @State private var dbEngine: DBEngineKind = .postgres
    @State private var dbHost: String = "127.0.0.1"
    @State private var dbPortText: String = "5432"
    @State private var dbUsername: String = "postgres"
    @State private var dbDatabase: String = "postgres"
    @State private var dbPasswordInput: String = ""
    @State private var dbHasStoredPassword: Bool = false
    @State private var dbQueryText: String = "SELECT version();"
    @State private var dbQueryIsMutating: Bool = false
    @State private var dbResult: DBQueryResult? = nil
    @State private var isRunningDB: Bool = false
    @State private var dbRunID: UInt64 = 0

    // Tab 3 — Cloud Deploy (#28)
    @State private var cloudProvider: CloudDeployProvider = .cloudflarePages
    @State private var cloudProjectID: String = ""
    @State private var cloudAccountID: String = ""
    @State private var cloudTokenInput: String = ""
    @State private var cloudHookURLInput: String = ""
    @State private var cloudHasStoredSecret: Bool = false
    @State private var cloudDeployments: [CloudDeploymentRecord] = []
    @State private var isRunningCloud: Bool = false
    @State private var cloudRunID: UInt64 = 0
    @State private var cloudTask: Task<Void, Never>? = nil

    // Tab 4 — SFTP & ProxyJump (#29)
    @State private var localWorkspaceFiles: [String] = []
    @State private var excludedSecretCount: Int = 0
    @State private var sftpPathInput: String = "/"
    @State private var sftpLoadedPath: String = "/"
    @State private var sftpEntries: [SFTPEntry] = []
    @State private var isLoadingSFTP: Bool = false
    @State private var sftpRunID: UInt64 = 0
    @State private var chmodTargetPath: String = ""
    @State private var chmodPerms: ChmodPermissions = ChmodPermissions(
        ownerR: true, ownerW: true, ownerX: true,
        groupR: true, groupW: false, groupX: true,
        otherR: true, otherW: false, otherX: true
    )
    @State private var pjAlias: String = "prod-app"
    @State private var pjHost: String = "10.0.1.20"
    @State private var pjPortText: String = "22"
    @State private var pjUser: String = "deploy"
    @State private var pjJumpHost: String = "bastion.example.com"
    @State private var pjJumpPortText: String = "22"
    @State private var pjJumpUser: String = "ubuntu"
    @State private var pjIdentityFile: String = "~/.ssh/id_ed25519"
    @State private var renderedProxyJumpConfig: String = ""

    // Tab 5 — Net, JWT, Cron & Crypto (#30)
    @State private var tcpHostInput: String = "1.1.1.1"
    @State private var tcpPortInput: String = "443"
    @State private var isProbingTCP: Bool = false
    @State private var tcpProbeResultText: String = ""
    @State private var tcpProbeIsReachable: Bool? = nil
    @State private var tcpProbeRunID: UInt64 = 0
    @State private var activeTCPProbeController: TCPProbeController? = nil
    @State private var tcpProbeTask: Task<Void, Never>? = nil

    @State private var jwtInput: String = ""
    @State private var jwtDecoded: JWTDecodedParts? = nil
    @State private var jwtError: String? = nil

    @State private var cronInput: String = "*/15 * * * *"
    @State private var cronExplanation: String = ""
    @State private var cronIsValid: Bool = true

    @State private var cryptoInput: String = "3012 Mobile IDE"
    @State private var cryptoMode: TransformMode = .sha256
    @State private var cryptoOutput: String = ""

    @State private var qrInputText: String = "https://localhost:5500"
    @State private var generatedQRImage: UIImage? = nil

    private static let dockerTailOptions: [Int] = [50, 100, 200, 500]
    private static let cronPresets: [String] = [
        "*/5 * * * *",
        "0 9 * * 1-5",
        "30 2 1 * *",
        "0 */6 * * *"
    ]

    @MainActor
    public init(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService,
        initialTab: Int = 0
    ) {
        self.workspace = workspace
        self.sshService = sshService
        self._selectedTab = State(initialValue: StudioTab(rawValue: initialTab) ?? .docker)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                tabBarView

                if let notice = actionNotice {
                    statusBanner(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    statusBanner(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .docker:
                    dockerTabView
                case .vpsOps:
                    vpsOpsTabView
                case .multiDB:
                    multiDBTabView
                case .cloud:
                    cloudDeployTabView
                case .sftpJump:
                    sftpAndProxyJumpTabView
                case .netCrypto:
                    netCryptoBeltTabView
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: AppLanguage.current == .vietnamese)
            .navigationTitle(L10n.tr("DevOps, Cloud & Tiện ích Mạng", "DevOps, Cloud & Net Belt"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        cancelActiveTasks()
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapInitialState()
            }
            .onDisappear {
                cancelActiveTasks()
            }
            .onChange(of: sshService.connectionEpoch) { _ in
                invalidateSSHRuns()
                clearStaleConfirmationAndRemoteOutputs()
                dockerContainers = []
                vpsSnapshot = nil
                sftpEntries = []
                dbResult = nil
                syncRemotePathsFromSSH(forceReset: true)
            }
            .onChange(of: workspace.rootURL) { _ in
                invalidateAllRuns()
                clearStaleConfirmationAndRemoteOutputs()
                refreshLocalWorkspaceFiles()
                syncRemotePathsFromSSH(forceReset: true)
            }
            .onChange(of: workspace.fileTree.count) { _ in
                refreshLocalWorkspaceFiles()
            }
            .onChange(of: dbEngine) { newEngine in
                applyDBEngineDefaults(newEngine)
                loadDBPasswordFromKeychain(for: newEngine)
                dbQueryIsMutating = MultiDBQueryCore.isMutatingQuery(dbQueryText, engine: newEngine)
            }
            .onChange(of: dbQueryText) { newQuery in
                dbQueryIsMutating = MultiDBQueryCore.isMutatingQuery(newQuery, engine: dbEngine)
            }
            .onChange(of: cloudProvider) { newProvider in
                cloudRunID &+= 1
                cloudTask?.cancel()
                cloudTask = nil
                isRunningCloud = false
                cloudDeployments = []
                loadCloudSecretsFromKeychain(for: newProvider)
            }
            .onChange(of: cronInput) { newExpr in
                updateCronExplanation(newExpr)
            }
            .onChange(of: cryptoMode) { _ in
                runCryptoTransform()
            }
            .onChange(of: pjAlias) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjHost) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjPortText) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjUser) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjJumpHost) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjJumpPortText) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjJumpUser) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjIdentityFile) { _ in refreshProxyJumpPreview() }
            .alert(
                pendingConfirmation?.action.title ?? L10n.tr("Xác nhận thao tác", "Confirm Action"),
                isPresented: Binding(
                    get: { pendingConfirmation != nil },
                    set: { if !$0 { pendingConfirmation = nil } }
                ),
                presenting: pendingConfirmation
            ) { envelope in
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {
                    pendingConfirmation = nil
                }
                Button(envelope.action.confirmButtonLabel, role: .destructive) {
                    pendingConfirmation = nil
                    executeConfirmedAction(envelope)
                }
            } message: { envelope in
                Text(envelope.action.message)
            }
        }
    }

    // MARK: - Horizontal 6-Pill Tab Bar

    private var tabBarView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(StudioTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundColor(isSelected ? .white : .primary)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor : Color(uiColor: .secondarySystemFill))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Shared Banners & Helpers

    private func statusBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 13))
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }

    private var sshConnectionBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(sshService.isConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            if let profile = sshService.connectedProfile, sshService.isConnected {
                Text("SSH: \(profile.username)@\(profile.host):\(profile.port)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
            } else {
                Text(L10n.tr(
                    "Chưa kết nối SSH VPS — mở mục Kết nối để đăng nhập VPS trước.",
                    "SSH VPS disconnected — connect a VPS profile in Connections Hub first."
                ))
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(10)
    }

    private func requestConfirmation(_ item: PendingConfirmation) {
        pendingConfirmation = ConfirmationEnvelope(
            action: item,
            expectedSSHEpoch: sshService.connectionEpoch,
            expectedRoot: workspace.rootURL.standardizedFileURL
        )
    }

    private func executeConfirmedAction(_ envelope: ConfirmationEnvelope) {
        guard envelope.expectedRoot == workspace.rootURL.standardizedFileURL else {
            errorNotice = L10n.tr(
                "Đã hủy thao tác vì workspace đã thay đổi trong lúc chờ xác nhận.",
                "Cancelled action because the active workspace changed before confirmation."
            )
            return
        }
        if envelope.action.requiresSSHMatch {
            guard sshService.isConnected, envelope.expectedSSHEpoch == sshService.connectionEpoch else {
                errorNotice = L10n.tr(
                    "Đã hủy thao tác vì phiên SSH VPS đã thay đổi trong lúc chờ xác nhận.",
                    "Cancelled action because the SSH VPS connection changed before confirmation."
                )
                return
            }
        }
        switch envelope.action {
        case .dockerStop(let container):
            runDockerAction(.stop, container: container)
        case .dockerComposeDown(let composeDir):
            runDockerAction(.composeDown, container: nil, overrideComposeDir: composeDir)
        case .vpsServiceAction(let manager, let name, let action):
            runVPSServiceAction(manager: manager, serviceName: name, action: action)
        case .dbMutatingQuery(let config, let query):
            executeDBQueryNow(config: config, query: query)
        case .cloudTriggerDeploy(let provider, let spec, let expectedHost):
            executeCloudTriggerDeploy(provider: provider, spec: spec, expectedHost: expectedHost)
        case .sftpChmod(let path, let octal):
            executeSFTPChmod(remotePath: path, octal: octal)
        }
    }

    private func clearStaleConfirmationAndRemoteOutputs() {
        pendingConfirmation = nil
        chmodTargetPath = ""
        dockerLogTarget = ""
        dockerLogsOutput = ""
        dockerComposeOutput = ""
        vpsServiceOutput = ""
        sslCertStatus = nil
    }

    private static func isSSHErrorOutput(_ output: String) -> Bool {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[SSH Error]") || trimmed.hasPrefix("Chưa kết nối SSH")
    }

    private static func formatBytes(_ bytes: UInt64) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let val = Double(bytes)
        if val >= gb {
            return String(format: "%.1f GiB", val / gb)
        } else if val >= mb {
            return String(format: "%.1f MiB", val / mb)
        } else if val >= kb {
            return String(format: "%.1f KiB", val / kb)
        }
        return "\(bytes) B"
    }

    private static func formatKilobytes(_ kilobytes: UInt64) -> String {
        formatBytes(kilobytes &* 1024)
    }

    private static func dbPasswordKeychainKey(for engine: DBEngineKind) -> String {
        "devOpsDBPassword.\(engine.rawValue)"
    }

    private static func cloudTokenKeychainKey(for provider: CloudDeployProvider) -> String {
        "devOpsCloudToken.\(provider.rawValue)"
    }

    private static func cloudHookKeychainKey(for provider: CloudDeployProvider) -> String {
        "devOpsCloudHook.\(provider.rawValue)"
    }

    private func copyToClipboard(_ text: String, label: String) {
        UIPasteboard.general.string = text
        errorNotice = nil
        actionNotice = L10n.tr("Đã sao chép \(label).", "Copied \(label).")
    }

    // MARK: - Lifecycle & State Sync

    private func bootstrapInitialState() {
        syncRemotePathsFromSSH()
        refreshLocalWorkspaceFiles()
        loadDBPasswordFromKeychain(for: dbEngine)
        dbQueryIsMutating = MultiDBQueryCore.isMutatingQuery(dbQueryText, engine: dbEngine)
        loadCloudSecretsFromKeychain(for: cloudProvider)
        refreshProxyJumpPreview()
        updateCronExplanation(cronInput)
        runCryptoTransform()
    }

    private func syncRemotePathsFromSSH(forceReset: Bool = false) {
        let bound = sshService.remoteDirectoryBound(to: workspace.rootURL)
        let preferredDir = bound ?? sshService.currentRemoteDirectory
        if forceReset || dockerComposeDir.isEmpty || !SFTPDualPaneCore.isValidRemotePath(dockerComposeDir) {
            dockerComposeDir = SFTPDualPaneCore.isValidRemotePath(preferredDir) ? preferredDir : "/"
        }
        if SFTPDualPaneCore.isValidRemotePath(preferredDir) {
            let norm = SFTPDualPaneCore.normalizeRemotePath(preferredDir)
            sftpPathInput = norm
            sftpLoadedPath = norm
        }
    }

    private func refreshLocalWorkspaceFiles() {
        let allURLs = workspace.flattenFiles(in: workspace.fileTree)
        var visible: [String] = []
        var hiddenCount = 0
        for url in allURLs {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                continue
            }
            guard let rel = workspace.relativePathIfInsideRoot(url) else {
                continue
            }
            if AgentContextSecretGuard.isSensitivePath(rel) {
                hiddenCount += 1
                continue
            }
            visible.append(rel)
            if visible.count >= 250 { break }
        }
        localWorkspaceFiles = visible
        excludedSecretCount = hiddenCount
    }

    private func invalidateSSHRuns() {
        dockerRunID &+= 1
        vpsOpsRunID &+= 1
        sslRunID &+= 1
        dbRunID &+= 1
        sftpRunID &+= 1
        isLoadingDocker = false
        isLoadingVPSOps = false
        isCheckingSSL = false
        isRunningDB = false
        isLoadingSFTP = false
    }

    private func invalidateAllRuns() {
        invalidateSSHRuns()
        cloudRunID &+= 1
        cloudTask?.cancel()
        cloudTask = nil
        isRunningCloud = false
        cancelTCPProbe()
    }

    private func cancelActiveTasks() {
        invalidateAllRuns()
    }

    private func cancelTCPProbe() {
        tcpProbeRunID &+= 1
        tcpProbeTask?.cancel()
        tcpProbeTask = nil
        activeTCPProbeController?.cancel()
        activeTCPProbeController = nil
        isProbingTCP = false
    }

    // MARK: - TAB 0: Docker & Compose (#25)

    private var dockerTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Toolbar + Compose Actions
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.tr("Docker Containers & Compose", "Docker Containers & Compose"))
                            .font(.system(size: 14, weight: .bold))
                        Spacer()
                        Button {
                            refreshDockerContainers()
                        } label: {
                            HStack(spacing: 4) {
                                if isLoadingDocker {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Làm mới", "Refresh"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundColor(.accentColor)
                            .cornerRadius(8)
                        }
                        .disabled(!sshService.isConnected || isLoadingDocker)
                    }

                    HStack(spacing: 8) {
                        Text(L10n.tr("Thư mục Compose:", "Compose Dir:"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        TextField("/srv/app", text: $dockerComposeDir)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        Button {
                            runDockerAction(.composePs, container: nil)
                        } label: {
                            Label("Compose PS", systemImage: "list.bullet")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isLoadingDocker)

                        Button {
                            runDockerAction(.composeUp, container: nil)
                        } label: {
                            Label("Compose Up", systemImage: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isLoadingDocker)

                        Button {
                            let rawDir = dockerComposeDir.trimmingCharacters(in: .whitespacesAndNewlines)
                            let validatedDir: String?
                            if rawDir.isEmpty {
                                validatedDir = nil
                            } else {
                                let norm = SFTPDualPaneCore.normalizeRemotePath(rawDir)
                                guard SFTPDualPaneCore.isValidRemotePath(norm) else {
                                    errorNotice = L10n.tr(
                                        "Thư mục Compose không hợp lệ (cần đường dẫn tuyệt đối, không chứa `..`).",
                                        "Invalid Compose directory (must be an absolute path without `..`)."
                                    )
                                    return
                                }
                                validatedDir = norm
                            }
                            requestConfirmation(.dockerComposeDown(composeDir: validatedDir))
                        } label: {
                            Label("Down", systemImage: "stop.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(!sshService.isConnected || isLoadingDocker)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Container Cards
                if dockerContainers.isEmpty {
                    Text(L10n.tr(
                        "Nhấn Làm mới để liệt kê các container Docker đang chạy hoặc đã dừng trên VPS.",
                        "Tap Refresh to list running and stopped Docker containers on your VPS."
                    ))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                } else {
                    VStack(spacing: 10) {
                        ForEach(dockerContainers) { item in
                            dockerContainerRow(item)
                        }
                    }
                }

                // Compose Output
                if !dockerComposeOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Docker Compose Output")
                                .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            Button(L10n.tr("Xóa", "Clear")) {
                                dockerComposeOutput = ""
                            }
                            .font(.system(size: 11.5))
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(dockerComposeOutput)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }

                // Container Logs Viewer
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.tr("Nhật ký Container", "Container Logs"))
                            .font(.system(size: 13, weight: .bold))
                        if !dockerLogTarget.isEmpty {
                            Text("(\(dockerLogTarget))")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Picker("Tail", selection: $dockerLogTail) {
                            ForEach(DevOpsCloudStudioSheet.dockerTailOptions, id: \.self) { count in
                                Text("\(count) lines").tag(count)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    if dockerLogsOutput.isEmpty {
                        Text(L10n.tr("Chọn nút Logs trên một container để xem tail log mới nhất.", "Tap Logs on any container to view its recent output."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        HStack {
                            Spacer()
                            Button {
                                copyToClipboard(dockerLogsOutput, label: "Docker Logs")
                            } label: {
                                Label(L10n.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Button(L10n.tr("Xóa", "Clear")) {
                                dockerLogsOutput = ""
                            }
                            .font(.system(size: 11.5))
                        }
                        ScrollView([.horizontal, .vertical], showsIndicators: true) {
                            Text(dockerLogsOutput)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 140, maxHeight: 280)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func dockerContainerRow(_ item: DockerContainerInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        Text(item.state.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .foregroundColor(item.isRunning ? .green : .secondary)
                            .background((item.isRunning ? Color.green : Color.gray).opacity(0.16))
                            .cornerRadius(6)
                    }
                    Text("\(item.image) • \(String(item.id.prefix(12)))")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(item.status)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    if !item.ports.isEmpty {
                        Text(item.ports)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.accentColor)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 8) {
                if item.isRunning {
                    Button {
                        runDockerAction(.restart, container: item.name)
                    } label: {
                        Label("Restart", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoadingDocker)

                    Button {
                        requestConfirmation(.dockerStop(container: item.name))
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(isLoadingDocker)
                } else {
                    Button {
                        runDockerAction(.start, container: item.name)
                    } label: {
                        Label("Start", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoadingDocker)
                }

                Button {
                    dockerLogTarget = item.name
                    runDockerAction(.logs(tail: dockerLogTail), container: item.name)
                } label: {
                    Label("Logs", systemImage: "doc.text")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingDocker)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(12)
    }

    private func refreshDockerContainers() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        dockerRunID &+= 1
        let runID = dockerRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingDocker = true
        errorNotice = nil

        Task {
            let cmd = DockerOutputParser.buildListContainersCommand()
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == dockerRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingDocker = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            let parsed = DockerOutputParser.parseContainers(output)
            dockerContainers = parsed
            if parsed.isEmpty && output.lowercased().contains("cannot connect") {
                errorNotice = output
            } else {
                actionNotice = L10n.tr(
                    "Tìm thấy \(parsed.count) container Docker.",
                    "Loaded \(parsed.count) Docker container(s)."
                )
            }
        }
    }

    private func runDockerAction(
        _ action: DockerAction,
        container: String?,
        overrideComposeDir: String? = nil
    ) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let baseCmd = DockerOutputParser.buildContainerActionCommand(action: action, container: container) else {
            errorNotice = L10n.tr("Tên container Docker không hợp lệ.", "Invalid Docker container name or ID.")
            return
        }

        let finalCmd: String
        switch action {
        case .composePs, .composeUp, .composeDown:
            let rawDir = (overrideComposeDir ?? dockerComposeDir).trimmingCharacters(in: .whitespacesAndNewlines)
            if rawDir.isEmpty {
                finalCmd = baseCmd
            } else {
                let normalizedDir = SFTPDualPaneCore.normalizeRemotePath(rawDir)
                guard SFTPDualPaneCore.isValidRemotePath(normalizedDir) else {
                    errorNotice = L10n.tr(
                        "Thư mục Compose không hợp lệ (cần đường dẫn tuyệt đối, không chứa `..`).",
                        "Invalid Compose directory (must be an absolute path without `..`)."
                    )
                    return
                }
                finalCmd = "cd \(SSHWorkspaceService.shellQuote(normalizedDir)) && \(baseCmd)"
            }
        default:
            finalCmd = baseCmd
        }

        dockerRunID &+= 1
        let runID = dockerRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingDocker = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(finalCmd)
            guard runID == dockerRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingDocker = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }

            switch action {
            case .logs:
                dockerLogsOutput = output.isEmpty ? "(No log output)" : output
                actionNotice = L10n.tr("Đã tải nhật ký container.", "Fetched container logs.")
            case .composePs, .composeUp, .composeDown:
                dockerComposeOutput = output.isEmpty ? "(Completed with empty output)" : output
                if output.contains("[Process exited with code") {
                    errorNotice = output
                } else {
                    actionNotice = L10n.tr("Đã thực thi lệnh Docker Compose.", "Docker Compose command completed.")
                    if action == .composeUp || action == .composeDown {
                        refreshDockerContainers()
                    }
                }
            case .start, .stop, .restart:
                if output.contains("[Process exited with code") {
                    errorNotice = output
                } else {
                    actionNotice = output.isEmpty
                        ? L10n.tr("Đã thực thi thao tác container.", "Container action succeeded.")
                        : output
                    refreshDockerContainers()
                }
            }
        }
    }

    // MARK: - TAB 1: VPS Ops Dashboard (#26)

    private var vpsOpsTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Refresh Snapshot Bar
                HStack {
                    Text(L10n.tr("Giám sát Tài nguyên & Dịch vụ VPS", "VPS Health, Ports & Services"))
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button {
                        refreshVPSOpsSnapshot()
                    } label: {
                        HStack(spacing: 4) {
                            if isLoadingVPSOps {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(L10n.tr("Quét VPS", "Snapshot"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundColor(.accentColor)
                        .cornerRadius(8)
                    }
                    .disabled(!sshService.isConnected || isLoadingVPSOps)
                }

                if let snap = vpsSnapshot {
                    // Uptime & Memory
                    VStack(alignment: .leading, spacing: 10) {
                        if !snap.uptimeSummary.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "cpu")
                                    .foregroundColor(.accentColor)
                                Text(snap.loadAverage.isEmpty ? snap.uptimeSummary : "Load: \(snap.loadAverage)")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            }
                            Text(snap.uptimeSummary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        if let mem = snap.memory {
                            let clampedMemPercent = min(max(mem.usedPercent.isFinite ? mem.usedPercent : 0, 0), 100)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Label(L10n.tr("Bộ nhớ RAM", "Memory"), systemImage: "memorychip")
                                        .font(.system(size: 12.5, weight: .bold))
                                    Spacer()
                                    Text(String(format: "%.1f%% (%@ / %@)", mem.usedPercent, DevOpsCloudStudioSheet.formatBytes(mem.usedBytes), DevOpsCloudStudioSheet.formatBytes(mem.totalBytes)))
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                ProgressView(value: clampedMemPercent, total: 100.0)
                                    .tint(clampedMemPercent >= 90 ? .red : (clampedMemPercent >= 75 ? .orange : .green))
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)

                    // Disks
                    if !snap.disks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.tr("Ổ đĩa (df -P)", "Disk Usage"), systemImage: "externaldrive.fill")
                                .font(.system(size: 13, weight: .bold))
                            ForEach(snap.disks) { disk in
                                let clampedDiskPercent = min(max(Double(disk.usedPercent), 0), 100)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(disk.mountPoint)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        Spacer()
                                        Text("\(disk.usedPercent)% • \(DevOpsCloudStudioSheet.formatKilobytes(disk.usedKilobytes)) / \(DevOpsCloudStudioSheet.formatKilobytes(disk.totalKilobytes))")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    ProgressView(value: clampedDiskPercent, total: 100.0)
                                        .tint(disk.usedPercent >= 90 ? .red : (disk.usedPercent >= 75 ? .orange : .blue))
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    // Listening Ports
                    if !snap.listeningPorts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.tr("Cổng đang mở (\(snap.listeningPorts.count))", "Listening Ports (\(snap.listeningPorts.count))"), systemImage: "network")
                                .font(.system(size: 13, weight: .bold))
                            ForEach(snap.listeningPorts.prefix(40)) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.proto.uppercased())
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14))
                                        .foregroundColor(.accentColor)
                                        .cornerRadius(5)
                                    Text("\(entry.localAddress):\(entry.port)")
                                        .font(.system(size: 12, design: .monospaced))
                                    Spacer()
                                    if !entry.processName.isEmpty {
                                        Text(entry.processName)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    // Systemd & PM2 Services
                    if !snap.services.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.tr("Dịch vụ systemd & PM2 (\(snap.services.count))", "systemd & PM2 Services (\(snap.services.count))"), systemImage: "terminal.fill")
                                .font(.system(size: 13, weight: .bold))
                            ForEach(snap.services.prefix(50)) { svc in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(svc.manager.rawValue.uppercased())
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.16))
                                            .foregroundColor(.purple)
                                            .cornerRadius(5)
                                        Text(svc.name)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(svc.state) (\(svc.subState))")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(svc.isHealthy ? .green : .orange)
                                    }
                                    if !svc.description.isEmpty {
                                        Text(svc.description)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 8) {
                                        Button("Status") {
                                            runVPSServiceAction(manager: svc.manager, serviceName: svc.name, action: .status)
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .buttonStyle(.bordered)
                                        .disabled(!sshService.isConnected || isLoadingVPSOps)

                                        Button("Restart") {
                                            requestConfirmation(.vpsServiceAction(manager: svc.manager, name: svc.name, action: .restart))
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .buttonStyle(.bordered)
                                        .tint(.orange)
                                        .disabled(!sshService.isConnected || isLoadingVPSOps)

                                        Button("Stop") {
                                            requestConfirmation(.vpsServiceAction(manager: svc.manager, name: svc.name, action: .stop))
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .buttonStyle(.bordered)
                                        .tint(.red)
                                        .disabled(!sshService.isConnected || isLoadingVPSOps)
                                    }
                                }
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .cornerRadius(12)
                    }
                } else {
                    Text(L10n.tr(
                        "Nhấn Quét VPS để thu thập Disk, RAM, Cổng đang lắng nghe và trạng thái systemd/PM2.",
                        "Tap Snapshot to collect Disk, Memory, Listening Ports, and systemd/PM2 service status."
                    ))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }

                if !vpsServiceOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.tr("Kết quả Dịch vụ", "Service Output"))
                                .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            Button(L10n.tr("Xóa", "Clear")) { vpsServiceOutput = "" }
                                .font(.system(size: 11.5))
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(vpsServiceOutput)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }

                // SSL Certificate Expiry Checker
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Kiểm tra Hạn Chứng chỉ SSL/TLS", "SSL Certificate Expiry Checker"), systemImage: "lock.shield.fill")
                        .font(.system(size: 13.5, weight: .bold))
                    HStack(spacing: 8) {
                        TextField("example.com", text: $sslHostInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("443", text: $sslPortInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 66)
                        Button {
                            checkSSLCertificate()
                        } label: {
                            if isCheckingSSL {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Text(L10n.tr("Kiểm tra", "Check"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isCheckingSSL)
                    }

                    if let cert = sslCertStatus {
                        let badgeColor: Color = cert.isExpired ? .red : (cert.isExpiringSoon ? .orange : .green)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(cert.host)
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                Spacer()
                                Text(cert.isExpired
                                     ? L10n.tr("ĐÃ HẾT HẠN", "EXPIRED")
                                     : L10n.tr("Còn \(cert.daysRemaining) ngày", "\(cert.daysRemaining)d left"))
                                    .font(.system(size: 11, weight: .bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .foregroundColor(badgeColor)
                                    .background(badgeColor.opacity(0.16))
                                    .cornerRadius(6)
                            }
                            Text("Subject: \(cert.subject)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                            Text("Expires: \(cert.notAfterText)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func refreshVPSOpsSnapshot() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        vpsOpsRunID &+= 1
        let runID = vpsOpsRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingVPSOps = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(VPSOpsParser.snapshotCommand)
            guard runID == vpsOpsRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingVPSOps = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            vpsSnapshot = VPSOpsParser.parseSnapshot(output)
            actionNotice = L10n.tr("Đã cập nhật snapshot VPS Ops.", "VPS Ops snapshot updated.")
        }
    }

    private func runVPSServiceAction(
        manager: VPSServiceManagerKind,
        serviceName: String,
        action: VPSServiceAction
    ) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let cmd = VPSOpsParser.buildServiceActionCommand(
            manager: manager,
            serviceName: serviceName,
            action: action
        ) else {
            errorNotice = L10n.tr("Tên dịch vụ không hợp lệ.", "Invalid service name.")
            return
        }
        vpsOpsRunID &+= 1
        let runID = vpsOpsRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingVPSOps = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == vpsOpsRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingVPSOps = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            vpsServiceOutput = output.isEmpty ? "(Command finished with no output)" : output
            if action == .status {
                // `systemctl status` legitimately exits with code 3 for inactive/stopped units;
                // display details cleanly in Service Output without dumping multiline status into errorNotice.
                actionNotice = L10n.tr(
                    "Đã tải trạng thái \(serviceName) (xem Kết quả Dịch vụ bên dưới).",
                    "Loaded status for \(serviceName) (see Service Output below)."
                )
            } else if output.contains("[Process exited with code") {
                errorNotice = output
            } else {
                actionNotice = "\(manager.rawValue) \(action.rawValue) \(serviceName)"
                refreshVPSOpsSnapshot()
            }
        }
    }

    private func checkSSLCertificate() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        let host = sslHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(sslPortInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 443
        guard let cmd = VPSOpsParser.buildSSLCheckCommand(host: host, port: port) else {
            errorNotice = L10n.tr("Hostname hoặc cổng SSL không hợp lệ.", "Invalid SSL hostname or port.")
            return
        }

        sslRunID &+= 1
        let runID = sslRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isCheckingSSL = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == sslRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isCheckingSSL = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            if let parsed = VPSOpsParser.parseSSLCertOutput(output, host: host) {
                sslCertStatus = parsed
                actionNotice = L10n.tr(
                    "Chứng chỉ \(host): còn \(parsed.daysRemaining) ngày.",
                    "Certificate for \(host): \(parsed.daysRemaining) day(s) remaining."
                )
            } else {
                sslCertStatus = nil
                errorNotice = L10n.tr(
                    "Không đọc được chứng chỉ SSL từ \(host):\(port).",
                    "Could not parse SSL certificate from \(host):\(port)."
                )
            }
        }
    }

    // MARK: - TAB 2: Multi-DB Studio over SSH (#27)

    private var multiDBTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Connection Config
                VStack(alignment: .leading, spacing: 10) {
                    Picker("DB Engine", selection: $dbEngine) {
                        ForEach(DBEngineKind.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        TextField("127.0.0.1", text: $dbHost)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("Port", text: $dbPortText)
                            .font(.system(size: 12.5, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 78)
                    }

                    HStack(spacing: 8) {
                        TextField(
                            dbEngine == .redis ? L10n.tr("User (tùy chọn)", "User (optional)") : "Username",
                            text: $dbUsername
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                        TextField(
                            dbEngine == .redis ? "DB # (0)" : "Database",
                            text: $dbDatabase
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        SecureField(
                            dbHasStoredPassword
                                ? L10n.tr("Mật khẩu đã lưu trong Keychain", "Password saved in Keychain")
                                : L10n.tr("Mật khẩu DB (Keychain)", "DB Password (Keychain)"),
                            text: $dbPasswordInput
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textFieldStyle(.roundedBorder)

                        Button(L10n.tr("Lưu", "Save")) {
                            saveDBPasswordToKeychain()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.bordered)

                        if dbHasStoredPassword {
                            Button(role: .destructive) {
                                clearDBPasswordFromKeychain()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            runDBListTables()
                        } label: {
                            Label(
                                dbEngine == .redis
                                    ? L10n.tr("Quét Keys (SCAN)", "List Keys (SCAN)")
                                    : L10n.tr("Liệt kê Bảng", "List Tables"),
                                systemImage: "list.bullet.rectangle"
                            )
                            .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isRunningDB)

                        Spacer()

                        if isRunningDB {
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Query Editor
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(dbEngine == .redis ? L10n.tr("Lệnh Redis", "Redis Command") : L10n.tr("Trình soạn SQL", "SQL Query"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        if dbQueryIsMutating {
                            Text(L10n.tr("THAY ĐỔI DỮ LIỆU", "MUTATING"))
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundColor(.orange)
                                .background(Color.orange.opacity(0.16))
                                .cornerRadius(5)
                        }
                    }

                    TextEditor(text: $dbQueryText)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .frame(minHeight: 88, maxHeight: 140)
                        .padding(6)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)

                    HStack {
                        Spacer()
                        Button {
                            submitDBQuery()
                        } label: {
                            Label(L10n.tr("Thực thi", "Execute"), systemImage: "play.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isRunningDB)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Result Grid
                if let res = dbResult {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.tr("Kết quả (\(res.rowCount) dòng)", "Results (\(res.rowCount) rows)"))
                                .font(.system(size: 13, weight: .bold))
                            Spacer()
                            Button {
                                copyToClipboard(res.toTSV(), label: "TSV")
                            } label: {
                                Label("Copy TSV", systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }

                        if !res.columns.isEmpty {
                            let visibleRows = res.rows.prefix(200)
                            let columnWidths = DevOpsCloudStudioSheet.computeDBColumnWidths(
                                columns: res.columns,
                                rows: visibleRows
                            )
                            ScrollView(.horizontal, showsIndicators: true) {
                                VStack(alignment: .leading, spacing: 0) {
                                    HStack(spacing: 0) {
                                        ForEach(Array(res.columns.enumerated()), id: \.offset) { colIdx, col in
                                            Text(col)
                                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                                .lineLimit(1)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 6)
                                                .frame(width: columnWidths[colIdx], alignment: .leading)
                                        }
                                    }
                                    .background(Color.accentColor.opacity(0.14))

                                    ForEach(Array(visibleRows.enumerated()), id: \.offset) { rowIdx, row in
                                        HStack(spacing: 0) {
                                            ForEach(Array(res.columns.indices), id: \.self) { colIdx in
                                                let cell = colIdx < row.count ? row[colIdx] : ""
                                                Text(cell)
                                                    .font(.system(size: 11.5, design: .monospaced))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 5)
                                                    .frame(width: columnWidths[colIdx], alignment: .leading)
                                                    .lineLimit(2)
                                            }
                                        }
                                        .background(rowIdx % 2 == 0 ? Color.clear : Color(uiColor: .tertiarySystemBackground))
                                    }
                                }
                            }
                            .background(Color(uiColor: .systemBackground))
                            .cornerRadius(8)
                        } else {
                            Text(res.rawOutput.isEmpty ? "(Empty output)" : res.rawOutput)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }
            }
            .padding(12)
        }
    }

    private func applyDBEngineDefaults(_ engine: DBEngineKind) {
        dbPortText = "\(engine.defaultPort)"
        switch engine {
        case .postgres:
            if dbUsername.isEmpty || dbUsername == "root" { dbUsername = "postgres" }
            if dbDatabase.isEmpty || dbDatabase == "0" { dbDatabase = "postgres" }
            dbQueryText = "SELECT version();"
        case .mysql:
            if dbUsername.isEmpty || dbUsername == "postgres" { dbUsername = "root" }
            if dbDatabase == "postgres" || dbDatabase == "0" { dbDatabase = "" }
            dbQueryText = "SELECT VERSION();"
        case .redis:
            dbUsername = ""
            dbDatabase = "0"
            dbQueryText = "PING"
        }
    }

    private func loadDBPasswordFromKeychain(for engine: DBEngineKind) {
        let key = DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: engine)
        let stored = KeychainVault.loadString(forKey: key) ?? ""
        dbPasswordInput = stored
        dbHasStoredPassword = !stored.isEmpty
    }

    private func saveDBPasswordToKeychain() {
        let key = DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: dbEngine)
        if dbPasswordInput.isEmpty {
            KeychainVault.delete(forKey: key)
            dbHasStoredPassword = false
            actionNotice = L10n.tr("Đã xóa mật khẩu trống khỏi Keychain.", "Cleared empty password from Keychain.")
        } else {
            KeychainVault.saveString(dbPasswordInput, forKey: key)
            dbHasStoredPassword = true
            actionNotice = L10n.tr("Đã lưu mật khẩu \(dbEngine.displayName) vào Keychain.", "Saved \(dbEngine.displayName) password in Keychain.")
        }
    }

    private func clearDBPasswordFromKeychain() {
        let key = DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: dbEngine)
        KeychainVault.delete(forKey: key)
        dbPasswordInput = ""
        dbHasStoredPassword = false
        actionNotice = L10n.tr("Đã xóa mật khẩu \(dbEngine.displayName) khỏi Keychain.", "Deleted \(dbEngine.displayName) password from Keychain.")
    }

    private func currentDBConfig() -> DBConnectionConfig? {
        guard let port = Int(dbPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              NetCryptoUtilityCore.isValidPort(port) else {
            return nil
        }
        return DBConnectionConfig(
            engine: dbEngine,
            host: dbHost.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            database: dbDatabase.trimmingCharacters(in: .whitespacesAndNewlines),
            username: dbUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func effectiveDBPassword(for engine: DBEngineKind) -> String? {
        if engine == dbEngine && !dbPasswordInput.isEmpty {
            return dbPasswordInput
        }
        return KeychainVault.loadString(forKey: DevOpsCloudStudioSheet.dbPasswordKeychainKey(for: engine))
    }

    private func runDBListTables() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let config = currentDBConfig() else {
            errorNotice = L10n.tr("Cấu hình kết nối DB không hợp lệ.", "Invalid DB connection parameters.")
            return
        }
        let listQuery: String
        switch config.engine {
        case .postgres:
            listQuery = "SELECT table_schema, table_name, table_type FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY table_schema, table_name LIMIT 200;"
        case .mysql:
            listQuery = config.database.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "SHOW DATABASES;"
                : "SHOW FULL TABLES;"
        case .redis:
            listQuery = "SCAN 0 COUNT 100"
        }
        guard let built = MultiDBQueryCore.buildQueryCommandWithStdinPassword(
            config: config,
            query: listQuery,
            password: effectiveDBPassword(for: config.engine)
        ) else {
            errorNotice = L10n.tr("Cấu hình kết nối DB không hợp lệ.", "Invalid DB connection parameters.")
            return
        }
        executeBuiltDBCommand(built.command, stdinSecretLine: built.stdinSecretLine, engine: config.engine)
    }

    private func submitDBQuery() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let config = currentDBConfig() else {
            errorNotice = L10n.tr("Cổng hoặc thông tin DB không hợp lệ.", "Invalid DB host or port.")
            return
        }
        let query = dbQueryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MultiDBQueryCore.buildQueryCommandWithStdinPassword(
            config: config,
            query: query,
            password: effectiveDBPassword(for: config.engine)
        ) != nil else {
            errorNotice = L10n.tr("Truy vấn hoặc cấu hình DB không hợp lệ.", "Invalid DB query or connection parameters.")
            return
        }
        if MultiDBQueryCore.isMutatingQuery(query, engine: config.engine) {
            requestConfirmation(.dbMutatingQuery(config: config, query: query))
        } else {
            executeDBQueryNow(config: config, query: query)
        }
    }

    private func executeDBQueryNow(config: DBConnectionConfig, query: String) {
        guard let built = MultiDBQueryCore.buildQueryCommandWithStdinPassword(
            config: config,
            query: query,
            password: effectiveDBPassword(for: config.engine)
        ) else {
            errorNotice = L10n.tr("Không thể tạo lệnh DB an toàn.", "Could not construct safe DB command.")
            return
        }
        executeBuiltDBCommand(built.command, stdinSecretLine: built.stdinSecretLine, engine: config.engine)
    }

    private func executeBuiltDBCommand(
        _ command: String,
        stdinSecretLine: String?,
        engine: DBEngineKind
    ) {
        dbRunID &+= 1
        let runID = dbRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        let stdinData = stdinSecretLine.flatMap { $0.data(using: .utf8) } ?? Data()
        isRunningDB = true
        errorNotice = nil

        Task {
            let result = await sshService.executeCommandOnVPSWithStdin(
                command,
                stdinData: stdinData,
                in: nil,
                timeoutSeconds: 30
            )
            guard runID == dbRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isRunningDB = false
            let output = result.output
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            let parsed = MultiDBQueryCore.parseTabularOutput(output, engine: engine)
            dbResult = parsed
            if result.exitCode != 0 || output.contains("[Process exited with code") {
                errorNotice = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "[Process exited with code \(result.exitCode)]"
                    : output
            } else {
                actionNotice = L10n.tr(
                    "Hoàn tất \(engine.displayName): \(parsed.rowCount) dòng.",
                    "\(engine.displayName) returned \(parsed.rowCount) row(s)."
                )
            }
        }
    }

    // MARK: - TAB 3: Cloud Deploy Connectors (#28)

    private var cloudDeployTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Cloud Provider", selection: $cloudProvider) {
                        ForEach(CloudDeployProvider.allCases) { provider in
                            Text(provider == .cloudflarePages ? "Cloudflare" : provider.displayName).tag(provider)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("HTTPS API: \(cloudProvider.allowedAPIHost)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)

                    TextField(
                        cloudProvider == .render ? "Service ID (srv-...)" : "Project ID / Name",
                        text: $cloudProjectID
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .textFieldStyle(.roundedBorder)

                    if cloudProvider == .cloudflarePages || cloudProvider == .vercel {
                        TextField(
                            cloudProvider.requiresAccountID ? "Account ID (Required)" : "Team ID (Optional)",
                            text: $cloudAccountID
                        )
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)
                    }

                    SecureField(
                        L10n.tr("API Token (chỉ lưu Keychain)", "API Token (Keychain only)"),
                        text: $cloudTokenInput
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .textFieldStyle(.roundedBorder)

                    SecureField(
                        L10n.tr("Deploy Hook URL https://... (tùy chọn, Keychain)", "Deploy Hook URL https://... (optional, Keychain)"),
                        text: $cloudHookURLInput
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .textFieldStyle(.roundedBorder)

                    HStack(spacing: 8) {
                        Button {
                            saveCloudSecretsToKeychain()
                        } label: {
                            Label(L10n.tr("Lưu Keychain", "Save Secrets"), systemImage: "key.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)

                        if cloudHasStoredSecret {
                            Button(role: .destructive) {
                                clearCloudSecretsFromKeychain()
                            } label: {
                                Label(L10n.tr("Xóa Secret", "Clear Secret"), systemImage: "trash")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            fetchCloudDeployments()
                        } label: {
                            HStack(spacing: 5) {
                                if isRunningCloud {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Tải Deployments", "Fetch Deployments"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRunningCloud)

                        Button {
                            let token = cloudTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            let project = cloudProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
                            let account = cloudAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
                            let hook = cloudHookURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            let provider = cloudProvider
                            guard let spec = CloudDeployCore.buildTriggerDeployRequest(
                                provider: provider,
                                token: token,
                                projectID: project,
                                accountID: account.isEmpty ? nil : account,
                                deployHookURL: hook.isEmpty ? nil : hook
                            ) else {
                                errorNotice = L10n.tr(
                                    "Thiếu hoặc sai định dạng Token/Project ID hoặc Deploy Hook HTTPS.",
                                    "Missing or invalid Token/Project ID or public HTTPS Deploy Hook URL."
                                )
                                return
                            }
                            let expectedHost = spec.url.host?.lowercased() ?? provider.allowedAPIHost
                            requestConfirmation(.cloudTriggerDeploy(provider: provider, spec: spec, expectedHost: expectedHost))
                        } label: {
                            Label(L10n.tr("Trigger Deploy", "Trigger Deploy"), systemImage: "icloud.and.arrow.up")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningCloud)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Deployment Records
                if cloudDeployments.isEmpty {
                    Text(L10n.tr(
                        "Nhập Project ID và API Token để xem lịch sử triển khai hoặc kích hoạt bản build mới qua HTTPS.",
                        "Enter your Project ID and API Token to inspect deployment history or trigger a new deploy over HTTPS."
                    ))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                } else {
                    VStack(spacing: 10) {
                        ForEach(cloudDeployments) { record in
                            cloudDeploymentRow(record)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func cloudDeploymentRow(_ record: CloudDeploymentRecord) -> some View {
        let lowerStatus = record.status.lowercased()
        let statusColor: Color = (lowerStatus.contains("success") || lowerStatus == "ready" || lowerStatus == "live")
            ? .green
            : ((lowerStatus.contains("fail") || lowerStatus.contains("error") || lowerStatus.contains("cancel")) ? .red : .orange)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.status.uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundColor(statusColor)
                    .background(statusColor.opacity(0.16))
                    .cornerRadius(5)

                Text(record.environment)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)

                Spacer()

                Text(record.createdAtText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            if let msg = record.commitMessage, !msg.isEmpty {
                Text(msg)
                    .font(.system(size: 12.5))
                    .lineLimit(2)
            }

            HStack {
                Text(String(record.id.prefix(20)))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                if let urlStr = record.previewURL,
                   CloudDeployCore.isSafePublicHTTPSURL(urlStr),
                   let previewURL = URL(string: urlStr) {
                    Button {
                        guard !BiometricVaultService.shared.isLocked else { return }
                        UIApplication.shared.open(previewURL)
                    } label: {
                        Label(L10n.tr("Mở Preview", "Open Preview"), systemImage: "safari")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(vault.isLocked)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(12)
    }

    private func loadCloudSecretsFromKeychain(for provider: CloudDeployProvider) {
        let token = KeychainVault.loadString(forKey: DevOpsCloudStudioSheet.cloudTokenKeychainKey(for: provider)) ?? ""
        let hook = KeychainVault.loadString(forKey: DevOpsCloudStudioSheet.cloudHookKeychainKey(for: provider)) ?? ""
        cloudTokenInput = token
        cloudHookURLInput = hook
        cloudHasStoredSecret = !token.isEmpty || !hook.isEmpty
    }

    private func saveCloudSecretsToKeychain() {
        let token = cloudTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let hook = cloudHookURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenKey = DevOpsCloudStudioSheet.cloudTokenKeychainKey(for: cloudProvider)
        let hookKey = DevOpsCloudStudioSheet.cloudHookKeychainKey(for: cloudProvider)

        if !hook.isEmpty && !CloudDeployCore.isSafePublicHTTPSURL(hook) {
            errorNotice = L10n.tr(
                "Deploy Hook URL phải là HTTPS công khai hợp lệ (từ chối HTTP/localhost/mạng nội bộ).",
                "Deploy Hook URL must be a valid public HTTPS URL (HTTP/localhost/private hosts rejected)."
            )
            return
        }

        if token.isEmpty {
            KeychainVault.delete(forKey: tokenKey)
        } else {
            KeychainVault.saveString(token, forKey: tokenKey)
        }
        if hook.isEmpty {
            KeychainVault.delete(forKey: hookKey)
        } else {
            KeychainVault.saveString(hook, forKey: hookKey)
        }
        cloudHasStoredSecret = !token.isEmpty || !hook.isEmpty
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã lưu thông tin bảo mật \(cloudProvider.displayName) trong Keychain.",
            "Saved \(cloudProvider.displayName) secrets in Keychain."
        )
    }

    private func clearCloudSecretsFromKeychain() {
        KeychainVault.delete(forKey: DevOpsCloudStudioSheet.cloudTokenKeychainKey(for: cloudProvider))
        KeychainVault.delete(forKey: DevOpsCloudStudioSheet.cloudHookKeychainKey(for: cloudProvider))
        cloudTokenInput = ""
        cloudHookURLInput = ""
        cloudHasStoredSecret = false
        actionNotice = L10n.tr(
            "Đã xóa API Token & Deploy Hook khỏi Keychain.",
            "Cleared API Token & Deploy Hook from Keychain."
        )
    }

    private func performCloudAPIRequest(_ spec: CloudAPIRequestSpec, expectedHost: String) async throws -> (Int, Data) {
        guard CloudDeployCore.isSafePublicHTTPSURL(spec.url.absoluteString),
              let initialHost = spec.url.host,
              !initialHost.isEmpty else {
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "URL API không hợp lệ hoặc bị chặn bởi SSRF Guard.",
                        "API URL is invalid or blocked by SSRF Guard."
                    )
                ]
            )
        }
        let initialPort = spec.url.port ?? 443
        let resolvedPublic = await Task.detached(priority: .userInitiated) {
            CloudAPIRedirectSanitizer.resolveAndValidatePublicHost(initialHost, port: initialPort)
        }.value
        try Task.checkCancellation()
        guard resolvedPublic else {
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "Tên miền '\(initialHost)' phân giải về IP không công khai (bị chặn bởi SSRF DNS Guard).",
                        "Host '\(initialHost)' resolved to a non-public IP address (blocked by SSRF DNS Guard)."
                    )
                ]
            )
        }

        let maxResponseBytes = 2 * 1024 * 1024
        let sanitizer = CloudAPIRedirectSanitizer(allowedHost: expectedHost)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config, delegate: sanitizer, delegateQueue: nil)
        var completedNormally = false
        defer {
            if completedNormally {
                session.finishTasksAndInvalidate()
            } else {
                session.invalidateAndCancel()
            }
        }

        var request = URLRequest(url: spec.url)
        request.httpMethod = spec.method
        request.httpBody = spec.body
        for (headerKey, headerVal) in spec.headers {
            request.setValue(headerVal, forHTTPHeaderField: headerKey)
        }

        let (asyncBytes, response) = try await session.bytes(for: request)
        if let finalURL = response.url?.absoluteString,
           !CloudDeployCore.isSafePublicHTTPSURL(finalURL) {
            asyncBytes.task.cancel()
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "Chuyển hướng tới URL không hợp lệ (bị chặn bởi SSRF Guard).",
                        "Redirected to an unsafe URL (blocked by SSRF Guard)."
                    )
                ]
            )
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if response.expectedContentLength > Int64(maxResponseBytes) {
            asyncBytes.task.cancel()
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Response exceeds 2 MiB limit"]
            )
        }

        var data = Data()
        data.reserveCapacity(min(maxResponseBytes, 65_536))
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxResponseBytes {
                asyncBytes.task.cancel()
                throw NSError(
                    domain: "DevOpsCloudStudioSheet",
                    code: 413,
                    userInfo: [NSLocalizedDescriptionKey: "Response exceeds 2 MiB limit"]
                )
            }
            data.append(byte)
        }

        try Task.checkCancellation()
        let metricsVerified = await sanitizer.waitForMetricsIfNeeded()
        if !metricsVerified || sanitizer.didConnectToNonPublicIP {
            let blockedTarget = sanitizer.blockedPeerIP ?? initialHost
            throw NSError(
                domain: "DevOpsCloudStudioSheet",
                code: 403,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.tr(
                        "Đã chặn kết nối tới địa chỉ IP không công khai hoặc chưa xác minh (\(blockedTarget)).",
                        "Blocked connection to non-public or unverified peer IP (\(blockedTarget))."
                    )
                ]
            )
        }

        completedNormally = true
        return (statusCode, data)
    }

    private func fetchCloudDeployments() {
        let token = cloudTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = cloudProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = cloudAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = cloudProvider

        guard let spec = CloudDeployCore.buildListDeploymentsRequest(
            provider: provider,
            token: token,
            projectID: project,
            accountID: account.isEmpty ? nil : account
        ) else {
            errorNotice = L10n.tr(
                "Thiếu hoặc sai định dạng Token / Project ID\(provider.requiresAccountID ? " / Account ID" : "").",
                "Missing or invalid Token / Project ID\(provider.requiresAccountID ? " / Account ID" : "")."
            )
            return
        }

        cloudTask?.cancel()
        cloudTask = nil
        cloudRunID &+= 1
        let runID = cloudRunID
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isRunningCloud = true
        errorNotice = nil

        cloudTask = Task {
            do {
                let (status, data) = try await performCloudAPIRequest(spec, expectedHost: provider.allowedAPIHost)
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                guard (200...299).contains(status) else {
                    errorNotice = "HTTP \(status) — \(provider.displayName)"
                    return
                }
                let records = CloudDeployCore.parseDeployments(data, provider: provider)
                cloudDeployments = records
                actionNotice = L10n.tr(
                    "Đã tải \(records.count) bản deploy từ \(provider.displayName).",
                    "Loaded \(records.count) deployment(s) from \(provider.displayName)."
                )
            } catch {
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                errorNotice = error.localizedDescription
            }
        }
    }

    private func executeCloudTriggerDeploy(
        provider: CloudDeployProvider,
        spec: CloudAPIRequestSpec,
        expectedHost: String
    ) {
        cloudTask?.cancel()
        cloudTask = nil
        cloudRunID &+= 1
        let runID = cloudRunID
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isRunningCloud = true
        errorNotice = nil

        cloudTask = Task {
            do {
                let (status, _) = try await performCloudAPIRequest(spec, expectedHost: expectedHost)
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                if (200...299).contains(status) {
                    actionNotice = L10n.tr(
                        "Đã kích hoạt deploy \(provider.displayName) (HTTP \(status)).",
                        "Triggered \(provider.displayName) deploy (HTTP \(status))."
                    )
                } else {
                    errorNotice = "Deploy trigger failed: HTTP \(status)"
                }
            } catch {
                guard !Task.isCancelled, runID == cloudRunID, capturedRoot == workspace.rootURL.standardizedFileURL else { return }
                cloudTask = nil
                isRunningCloud = false
                errorNotice = error.localizedDescription
            }
        }
    }

    // MARK: - TAB 4: SFTP Dual-Pane & SSH ProxyJump (#29)

    private var sftpAndProxyJumpTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Pane A: Local Workspace Files (SecretGuard filtered)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(
                            L10n.tr("Workspace cục bộ (\(localWorkspaceFiles.count))", "Local Workspace (\(localWorkspaceFiles.count))"),
                            systemImage: "folder.fill"
                        )
                        .font(.system(size: 13, weight: .bold))
                        Spacer()
                        if excludedSecretCount > 0 {
                            Label("\(excludedSecretCount) hidden", systemImage: "lock.shield.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.orange)
                        }
                    }

                    if localWorkspaceFiles.isEmpty {
                        Text(L10n.tr("Chưa có tệp nào trong workspace.", "No workspace files found."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(localWorkspaceFiles, id: \.self) { relPath in
                                    HStack(spacing: 6) {
                                        Image(systemName: "doc.text")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                        Text(relPath)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        Button {
                                            copyToClipboard(relPath, label: "Path")
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                                .font(.system(size: 11))
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundColor(.secondary)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .frame(maxHeight: 140)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Pane B: Remote VPS SFTP Browser
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.tr("Trình duyệt VPS (ls -la)", "Remote VPS Browser"), systemImage: "server.rack")
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Button {
                            navigateSFTPParent()
                        } label: {
                            Label("..", systemImage: "arrow.turn.left.up")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isLoadingSFTP || sftpLoadedPath == "/")

                        Button {
                            listRemoteSFTPDirectory(at: sftpLoadedPath)
                        } label: {
                            if isLoadingSFTP {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isLoadingSFTP)
                    }

                    HStack(spacing: 8) {
                        TextField("/var/www", text: $sftpPathInput)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        Button(L10n.tr("Đi tới", "Go")) {
                            listRemoteSFTPDirectory(at: sftpPathInput)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isLoadingSFTP)
                    }

                    if sftpEntries.isEmpty {
                        Text(L10n.tr("Nhấn Đi tới hoặc Làm mới để liệt kê thư mục từ xa.", "Tap Go or Refresh to list the remote directory."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(sftpEntries.prefix(120)) { entry in
                                remoteSFTPRow(entry)
                            }
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Visual 3x3 chmod Editor
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Visual chmod", systemImage: "lock.shield.fill")
                            .font(.system(size: 13.5, weight: .bold))
                        Spacer()
                        Text("\(chmodPerms.octalString)  (\(chmodPerms.symbolicString))")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.accentColor)
                    }

                    TextField("/var/www/app/script.sh", text: $chmodTargetPath)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    VStack(spacing: 6) {
                        chmodMatrixRow(title: "Owner", r: $chmodPerms.ownerR, w: $chmodPerms.ownerW, x: $chmodPerms.ownerX)
                        chmodMatrixRow(title: "Group", r: $chmodPerms.groupR, w: $chmodPerms.groupW, x: $chmodPerms.groupX)
                        chmodMatrixRow(title: "Other", r: $chmodPerms.otherR, w: $chmodPerms.otherW, x: $chmodPerms.otherX)
                    }

                    HStack {
                        Spacer()
                        Button {
                            let target = SFTPDualPaneCore.normalizeRemotePath(chmodTargetPath)
                            guard SFTPDualPaneCore.buildChmodCommand(remotePath: target, octal: chmodPerms.octalString) != nil else {
                                errorNotice = L10n.tr(
                                    "Đường dẫn từ xa không hợp lệ (không thể chmod `/` hoặc chứa `..`).",
                                    "Invalid remote path (cannot chmod `/` or traverse `..`)."
                                )
                                return
                            }
                            requestConfirmation(.sftpChmod(remotePath: target, octal: chmodPerms.octalString))
                        } label: {
                            Label(L10n.tr("Áp dụng chmod \(chmodPerms.octalString)", "Apply chmod \(chmodPerms.octalString)"), systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isLoadingSFTP)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // SSH ProxyJump Config Generator
                VStack(alignment: .leading, spacing: 10) {
                    Label("SSH ProxyJump (~/.ssh/config)", systemImage: "link")
                        .font(.system(size: 13.5, weight: .bold))

                    HStack(spacing: 8) {
                        TextField("Alias", text: $pjAlias)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("Target User", text: $pjUser)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        TextField("Target Host", text: $pjHost)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("22", text: $pjPortText)
                            .font(.system(size: 12, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                    }

                    HStack(spacing: 8) {
                        TextField("Jump User", text: $pjJumpUser)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("Jump Host", text: $pjJumpHost)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("22", text: $pjJumpPortText)
                            .font(.system(size: 12, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                    }

                    TextField("IdentityFile (optional, e.g. ~/.ssh/id_ed25519)", text: $pjIdentityFile)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    if renderedProxyJumpConfig.isEmpty {
                        Text(L10n.tr(
                            "Kiểm tra lại thông số Host/User/Port (không chứa khoảng trắng, dấu ngoặc hoặc ký tự điều khiển).",
                            "Check Host/User/Port fields (no whitespace, quotes, or control characters allowed)."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(renderedProxyJumpConfig)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)

                        HStack {
                            Spacer()
                            Button {
                                copyToClipboard(renderedProxyJumpConfig, label: "SSH ProxyJump Config")
                            } label: {
                                Label(L10n.tr("Chép ~/.ssh/config", "Copy Config"), systemImage: "doc.on.doc")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func remoteSFTPRow(_ entry: SFTPEntry) -> some View {
        let base = SFTPDualPaneCore.normalizeRemotePath(sftpLoadedPath)
        let fullPath = base == "/" ? "/\(entry.name)" : "\(base)/\(entry.name)"

        return HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.isSymlink ? "link" : "doc.text"))
                .foregroundColor(entry.isDirectory ? .accentColor : .secondary)
                .font(.system(size: 13))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(entry.name)
                        .font(.system(size: 12, weight: entry.isDirectory ? .bold : .medium, design: .monospaced))
                        .lineLimit(1)
                    if let target = entry.linkTarget {
                        Text("-> \(target)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Text("\(entry.permissions)  \(DevOpsCloudStudioSheet.formatBytes(entry.sizeBytes))  \(entry.modifiedText)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 4)

            Button {
                chmodTargetPath = fullPath
                if let parsed = ChmodPermissions.fromPermissionString(entry.permissions) {
                    chmodPerms = parsed
                }
            } label: {
                Text("chmod")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

            if entry.isDirectory {
                Button {
                    listRemoteSFTPDirectory(at: fullPath)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(Color(uiColor: .tertiarySystemBackground))
        .cornerRadius(8)
    }

    private func chmodMatrixRow(title: String, r: Binding<Bool>, w: Binding<Bool>, x: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .frame(width: 54, alignment: .leading)
            chmodTogglePill(label: "R (4)", isOn: r)
            chmodTogglePill(label: "W (2)", isOn: w)
            chmodTogglePill(label: "X (1)", isOn: x)
            Spacer(minLength: 0)
        }
    }

    private func chmodTogglePill(label: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundColor(isOn.wrappedValue ? .white : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isOn.wrappedValue ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
                )
        }
        .buttonStyle(.plain)
    }

    private func navigateSFTPParent() {
        let current = SFTPDualPaneCore.normalizeRemotePath(sftpLoadedPath)
        guard current != "/" else { return }
        let parent = (current as NSString).deletingLastPathComponent
        let nextPath = parent.isEmpty ? "/" : parent
        listRemoteSFTPDirectory(at: nextPath)
    }

    private func listRemoteSFTPDirectory(at rawPath: String) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        let normalized = SFTPDualPaneCore.normalizeRemotePath(rawPath)
        guard let cmd = SFTPDualPaneCore.buildListDirectoryCommand(remotePath: normalized) else {
            errorNotice = L10n.tr("Đường dẫn thư mục VPS không hợp lệ.", "Invalid remote directory path.")
            return
        }
        sftpRunID &+= 1
        let runID = sftpRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingSFTP = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == sftpRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingSFTP = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) || output.contains("[Process exited with code") {
                errorNotice = output
                return
            }
            sftpLoadedPath = normalized
            sftpPathInput = normalized
            sftpEntries = SFTPDualPaneCore.parseLsLongOutput(output)
            actionNotice = L10n.tr(
                "Đã tải \(sftpEntries.count) mục trong \(normalized).",
                "Loaded \(sftpEntries.count) item(s) in \(normalized)."
            )
        }
    }

    private func executeSFTPChmod(remotePath: String, octal: String) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let cmd = SFTPDualPaneCore.buildChmodCommand(remotePath: remotePath, octal: octal) else {
            errorNotice = L10n.tr("Lệnh chmod không hợp lệ.", "Invalid chmod target or mode.")
            return
        }
        sftpRunID &+= 1
        let runID = sftpRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingSFTP = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == sftpRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingSFTP = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) || output.contains("[Process exited with code") {
                errorNotice = output
                return
            }
            actionNotice = L10n.tr("Đã áp dụng chmod \(octal) cho \(remotePath).", "Applied chmod \(octal) to \(remotePath).")
            listRemoteSFTPDirectory(at: sftpLoadedPath)
        }
    }

    private func refreshProxyJumpPreview() {
        guard let port = Int(pjPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let jumpPort = Int(pjJumpPortText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            renderedProxyJumpConfig = ""
            return
        }
        let trimmedIdentity = pjIdentityFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfg = SSHProxyJumpConfig(
            alias: pjAlias.trimmingCharacters(in: .whitespacesAndNewlines),
            host: pjHost.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            user: pjUser.trimmingCharacters(in: .whitespacesAndNewlines),
            jumpHost: pjJumpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            jumpPort: jumpPort,
            jumpUser: pjJumpUser.trimmingCharacters(in: .whitespacesAndNewlines),
            identityFile: trimmedIdentity.isEmpty ? nil : trimmedIdentity
        )
        renderedProxyJumpConfig = cfg.renderSSHConfigBlock() ?? ""
    }

    // MARK: - TAB 5: Net, JWT, Cron & Crypto Utility Belt (#30)

    private var netCryptoBeltTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 1. Live TCP Port Probe (Network.framework)
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Kiểm tra Cổng TCP Trực tiếp", "Live TCP Port Probe"), systemImage: "network")
                        .font(.system(size: 13.5, weight: .bold))

                    HStack(spacing: 8) {
                        TextField("1.1.1.1", text: $tcpHostInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("443", text: $tcpPortInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)

                        if isProbingTCP {
                            Button(role: .destructive) {
                                cancelTCPProbe()
                            } label: {
                                Text(L10n.tr("Hủy", "Cancel"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button {
                                startTCPProbe()
                            } label: {
                                Text("Probe")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }

                    if !tcpProbeResultText.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: tcpProbeIsReachable == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(tcpProbeIsReachable == true ? .green : .red)
                            Text(tcpProbeResultText)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 2. JWT Inspector
                VStack(alignment: .leading, spacing: 8) {
                    Label("JWT Inspector", systemImage: "key.fill")
                        .font(.system(size: 13.5, weight: .bold))

                    TextEditor(text: $jwtInput)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .frame(minHeight: 64, maxHeight: 96)
                        .padding(6)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)

                    HStack {
                        Button(L10n.tr("Giải mã JWT", "Decode JWT")) {
                            decodeCurrentJWT()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)

                        if let err = jwtError {
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundColor(.red)
                        }
                        Spacer()
                    }

                    if let parts = jwtDecoded {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if let alg = parts.alg {
                                    Text("alg: \(alg)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .cornerRadius(5)
                                }
                                if parts.exp != nil {
                                    Text(parts.isExpired ? "EXPIRED" : "VALID")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .foregroundColor(parts.isExpired ? .red : .green)
                                        .background((parts.isExpired ? Color.red : Color.green).opacity(0.16))
                                        .cornerRadius(5)
                                }
                                if let rem = parts.remainingSeconds {
                                    Text("\(rem)s")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }

                            Text("Header")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.secondary)
                            Text(parts.headerJSON)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)

                            HStack {
                                Text("Payload")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button {
                                    copyToClipboard(parts.payloadJSON, label: "JWT Payload")
                                } label: {
                                    Label(L10n.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                        .font(.system(size: 11))
                                }
                            }
                            Text(parts.payloadJSON)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 3. Cron Expression Humanizer
                VStack(alignment: .leading, spacing: 8) {
                    Label("Cron Humanizer (5-field)", systemImage: "clock.fill")
                        .font(.system(size: 13.5, weight: .bold))

                    TextField("*/15 * * * *", text: $cronInput)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(DevOpsCloudStudioSheet.cronPresets, id: \.self) { preset in
                                Button(preset) {
                                    cronInput = preset
                                }
                                .font(.system(size: 11, design: .monospaced))
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    Text(cronIsValid
                         ? cronExplanation
                         : L10n.tr("Biểu thức Cron 5 trường không hợp lệ.", "Invalid 5-field cron expression."))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(cronIsValid ? .primary : .red)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 4. Crypto & Encoding Transformer
                VStack(alignment: .leading, spacing: 8) {
                    Label("Base64 / URL / Hex / SHA-256 / UUID", systemImage: "wrench.and.screwdriver.fill")
                        .font(.system(size: 13.5, weight: .bold))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(TransformMode.allCases) { mode in
                                let active = cryptoMode == mode
                                Button(mode.rawValue) {
                                    cryptoMode = mode
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .foregroundColor(active ? .white : .primary)
                                .background(
                                    Capsule()
                                        .fill(active ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
                                )
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    TextField("Input text...", text: $cryptoInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    HStack {
                        Button(L10n.tr("Chuyển đổi", "Transform")) {
                            runCryptoTransform()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)

                        Spacer()

                        if !cryptoOutput.isEmpty {
                            Button {
                                copyToClipboard(cryptoOutput, label: cryptoMode.rawValue)
                            } label: {
                                Label(L10n.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if !cryptoOutput.isEmpty {
                        Text(cryptoOutput)
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .tertiarySystemBackground))
                            .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // 5. QR Code Generator (Cached in @State, NEVER generated inside body!)
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Tạo Mã QR", "QR Code Generator"), systemImage: "qrcode")
                        .font(.system(size: 13.5, weight: .bold))

                    HStack(spacing: 8) {
                        TextField("URL or payload...", text: $qrInputText)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        Button(L10n.tr("Tạo QR", "Generate")) {
                            generateCachedQRCode()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                    }

                    if let qrImage = generatedQRImage {
                        HStack {
                            Spacer()
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 170, height: 170)
                                .padding(10)
                                .background(Color.white)
                                .cornerRadius(12)
                            Spacer()
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func startTCPProbe() {
        let host = tcpHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NetCryptoUtilityCore.isValidTCPProbeHost(host),
              let portInt = Int(tcpPortInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              NetCryptoUtilityCore.isValidPort(portInt),
              let portU16 = UInt16(exactly: portInt) else {
            tcpProbeIsReachable = false
            tcpProbeResultText = L10n.tr("Host hoặc cổng TCP (1-65535) không hợp lệ.", "Invalid host or TCP port (1-65535).")
            return
        }

        cancelTCPProbe()
        tcpProbeRunID &+= 1
        let runID = tcpProbeRunID
        let capturedRoot = workspace.rootURL.standardizedFileURL
        let controller = TCPProbeController()
        activeTCPProbeController = controller
        isProbingTCP = true
        tcpProbeIsReachable = nil
        tcpProbeResultText = ""

        tcpProbeTask = Task {
            let outcome = await controller.probe(host: host, port: portU16, timeoutSeconds: 4.0)
            guard !Task.isCancelled, runID == tcpProbeRunID, capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            tcpProbeTask = nil
            activeTCPProbeController = nil
            isProbingTCP = false
            switch outcome {
            case .reachable(let latencyMs):
                tcpProbeIsReachable = true
                tcpProbeResultText = "OPEN \(host):\(portInt) (\(latencyMs) ms)"
            case .failed(let reason, let latencyMs):
                tcpProbeIsReachable = false
                tcpProbeResultText = "CLOSED/FAILED (\(latencyMs) ms): \(reason)"
            case .timedOut:
                tcpProbeIsReachable = false
                tcpProbeResultText = "TIMEOUT after 4.0s (\(host):\(portInt))"
            case .cancelled:
                tcpProbeIsReachable = nil
                tcpProbeResultText = L10n.tr("Đã hủy kiểm tra TCP.", "TCP probe cancelled.")
            }
        }
    }

    private func decodeCurrentJWT() {
        let trimmed = jwtInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            jwtDecoded = nil
            jwtError = L10n.tr("Vui lòng dán chuỗi JWT.", "Please paste a JWT token.")
            return
        }
        if let parts = NetCryptoUtilityCore.decodeJWT(trimmed) {
            jwtDecoded = parts
            jwtError = nil
        } else {
            jwtDecoded = nil
            jwtError = L10n.tr("Chuỗi JWT không hợp lệ.", "Invalid JWT structure or Base64URL JSON.")
        }
    }

    private func updateCronExplanation(_ expression: String) {
        if let explained = NetCryptoUtilityCore.explainCron(expression) {
            cronExplanation = explained
            cronIsValid = true
        } else {
            cronExplanation = ""
            cronIsValid = false
        }
    }

    private func runCryptoTransform() {
        switch cryptoMode {
        case .base64Encode:
            cryptoOutput = NetCryptoUtilityCore.base64Encode(cryptoInput)
        case .base64Decode:
            cryptoOutput = NetCryptoUtilityCore.base64Decode(cryptoInput) ?? "[Invalid Base64]"
        case .base64URLEncode:
            cryptoOutput = NetCryptoUtilityCore.base64URLEncode(cryptoInput)
        case .base64URLDecode:
            cryptoOutput = NetCryptoUtilityCore.base64URLDecode(cryptoInput) ?? "[Invalid Base64URL]"
        case .urlEncode:
            cryptoOutput = NetCryptoUtilityCore.urlPercentEncode(cryptoInput)
        case .urlDecode:
            cryptoOutput = NetCryptoUtilityCore.urlPercentDecode(cryptoInput) ?? "[Invalid URL Encoding]"
        case .hexEncode:
            cryptoOutput = NetCryptoUtilityCore.hexEncode(cryptoInput)
        case .hexDecode:
            cryptoOutput = NetCryptoUtilityCore.hexDecode(cryptoInput) ?? "[Invalid Hex]"
        case .sha256:
            cryptoOutput = NetCryptoUtilityCore.sha256Hex(cryptoInput)
        case .uuidv4:
            cryptoOutput = NetCryptoUtilityCore.generateUUIDv4()
        }
    }

    private func generateCachedQRCode() {
        let trimmed = qrInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            generatedQRImage = nil
            errorNotice = L10n.tr("Nhập nội dung để tạo mã QR.", "Enter text to generate a QR code.")
            return
        }
        generatedQRImage = LiveServerService.generateQRCodeImage(from: trimmed)
        errorNotice = nil
    }

    private static func computeDBColumnWidths(columns: [String], rows: ArraySlice<[String]>) -> [CGFloat] {
        var maxChars = columns.map { $0.count }
        for row in rows {
            for colIdx in 0..<min(row.count, maxChars.count) {
                let cell = row[colIdx]
                let firstLineLen = cell.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first?.count ?? cell.count
                maxChars[colIdx] = max(maxChars[colIdx], firstLineLen)
            }
        }
        return maxChars.map { chars in
            let estimated = CGFloat(chars) * 7.4 + 20.0
            return min(max(estimated, 96.0), 260.0)
        }
    }
}
