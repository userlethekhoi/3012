import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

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

    @Published public internal(set) var isBuilding: Bool = false
    @Published public internal(set) var buildStatusText: String = "Sẵn sàng build .deb / .dylib"
    @Published public var buildLog: String = ""
    @Published public internal(set) var downloadedArtifacts: [TheosArtifactItem] = []
    @Published public internal(set) var serverHealthSummary: String? = nil
    @Published public internal(set) var lastRemoteBuildDir: String? = nil

    public var onOpenTerminalForLiveMake: (() -> Void)?
    public var onBeforeRemoteMake: (() -> Void)?

    final class DirectMakeCompletionGate: @unchecked Sendable {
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

    final class BuildLifecycleBox: @unchecked Sendable {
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

    let lifecycleBox = BuildLifecycleBox()
    var buildGeneration: Int = 0
    var directMakeGeneration: UInt64 = 0
    weak var activeDirectMakeSSHService: SSHWorkspaceService?
    var activeJobID: String?
    var activeBuildBaseURL: URL?
    let deviceID: String
    nonisolated static let maxCommunityUploadBytes = 20 * 1024 * 1024
    nonisolated static let maxArtifactDownloadBytes: Int64 = 100 * 1024 * 1024
    nonisolated static let maxCommunityProjectBytes: Int64 = 300 * 1024 * 1024
    nonisolated static let maxCommunityProjectFiles = 4000
    nonisolated static let casChunkSize = 8 * 1024 * 1024
    nonisolated static let casMaxBatchBytes = 15 * 1024 * 1024
    nonisolated static let emptyFileSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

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
}
