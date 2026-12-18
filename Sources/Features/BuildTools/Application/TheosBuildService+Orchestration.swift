import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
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
}
