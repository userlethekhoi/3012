import Foundation
import Combine

struct VPSAgentJob: Codable, Identifiable {
    var id: UUID
    var projectPath: String
    var hostID: UUID
    var host: String
    var username: String
    var port: Int
    var directory: String
    var goal: String
    var created: Date
    var applied = false
}
struct VPSAgentTest: Codable {
    var command: String
    var exitCode: Int
    var output: String
}
struct VPSAgentStatus: Codable {
    var state: String
    var detail: String
    var events: [String]
    var tests: [VPSAgentTest]
    var updated: Double
    var resultReady: Bool?
    var testPassed: Bool?
}
struct VPSAgentResult: Codable {
    var changes: [ProjectFileChange]
    var summary: String
    var tests: [VPSAgentTest]
}

/// SSH owns authentication and host-key validation. No API credential is persisted on iOS here.
@MainActor
final class VPSAgentService: ObservableObject {
    @Published private(set) var job: VPSAgentJob?
    @Published private(set) var status: VPSAgentStatus?
    @Published private(set) var result: VPSAgentResult?
    @Published private(set) var busy = false
    @Published var errorMessage: String?
    private var root: URL?
    private var pendingActivationRoot: URL?

    private static let blockedProtectedSegments: Set<String> = [".git", ".3012meta", ".3012", ".3012vault"]

    private static func isBlockedVPSChangePath(_ path: String) -> Bool {
        if AgentContextSecretGuard.isSensitivePath(path) || AgentContextSecretGuard.hasProtectedSegment(path) {
            return true
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        for segment in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            var clean = segment.lowercased()
            while clean.hasSuffix(".") || clean.hasSuffix(" ") {
                clean.removeLast()
            }
            if blockedProtectedSegments.contains(clean) {
                return true
            }
        }
        return false
    }

    private func finishBusyOperation() {
        busy = false
        if let pending = pendingActivationRoot {
            pendingActivationRoot = nil
            activate(pending)
        }
    }

    private func journal(_ root: URL) -> URL {
        WorkspaceManager.metaDirectory(for: root).appendingPathComponent("vps-agent-job.json")
    }
    func activate(_ project: URL) {
        if busy {
            pendingActivationRoot = project
            return
        }
        pendingActivationRoot = nil
        guard root != project else { return }
        root = project
        status = nil; result = nil; errorMessage = nil
        job = nil
        if FileManager.default.fileExists(atPath: journal(project).path) {
            do { job = try JSONDecoder().decode(VPSAgentJob.self, from: Data(contentsOf: journal(project))) }
            catch { errorMessage = "Cannot load VPS task journal: \(error.localizedDescription)" }
        }
    }
    private func persist(_ value: VPSAgentJob, project: URL) throws {
        let path = journal(project)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: path, options: .atomic)
    }
    private func matches(_ value: VPSAgentJob, _ ssh: SSHWorkspaceService) -> Bool {
        guard value.directory.hasPrefix("/"), !value.directory.contains("\n"), !value.directory.contains("/../"),
              value.directory.range(of: #"/\.cache/3012-agent/job\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else { return false }
        guard let profile = ssh.connectedProfile else { return false }
        return profile.id == value.hostID && profile.host == value.host && profile.username == value.username && profile.port == value.port
    }
    private func checked(_ command: String, ssh: SSHWorkspaceService, epoch: UInt64) async throws -> String {
        guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
        let execution = try await ssh.executeAgentCommand(command)
        guard execution.exitCode == 0 else { throw ProjectAgentFailure.recovery(String(execution.output.prefix(1000))) }
        guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
        return execution.output
    }

    func start(goal: String, testCommand: String, steps: Int, workspace: WorkspaceManager,
               ssh: SSHWorkspaceService, ai: AIAgentService) async {
        guard !busy, !workspace.isApplyingAgentCheckpoint, let host = ssh.connectedProfile, ssh.isConnected else { return }
        activate(workspace.rootURL)
        guard job == nil else { errorMessage = "Review or remove the previous task before starting another."; return }
        guard let profile = ai.activeProfile, profile.format == .openAICompatible,
              !profile.resolvedModelID.isEmpty,
              let endpoint = AIURLBuilder.chatCompletionsURL(base: profile.baseURL), endpoint.scheme == "https",
              endpoint.user == nil, endpoint.password == nil, endpoint.query == nil,
              !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !testCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              goal.utf8.count <= 12000, testCommand.utf8.count <= 8000 else {
            errorMessage = "Choose an OpenAI-compatible HTTPS provider and model, then enter a goal and approved test command. Other provider formats are not supported by the VPS worker yet."
            return
        }
        let key = ai.apiKey(for: profile)
        guard !key.isEmpty || !profile.requiresAPIKey else { errorMessage = "Provider API key is missing."; return }
        let project = workspace.rootURL
        let epoch = ssh.connectionEpoch
        guard await workspace.saveAllTabsAsync(),
              workspace.rootURL == project,
              ssh.connectionEpoch == epoch else { return }
        busy = true; errorMessage = nil
        defer { finishBusyOperation() }
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("vps-agent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: snapshot) }
        var directory: String?
        var launched = false
        do {
            guard let workerURL = Bundle.main.url(forResource: "agent_worker", withExtension: "py") else {
                throw ProjectAgentFailure.recovery("Bundled VPS worker is missing")
            }
            workspace.isApplyingAgentCheckpoint = true
            let files: [String]
            do {
                files = try await Task.detached(priority: .utility) { try AgentTestSnapshot.create(root: project, destination: snapshot) }.value
            } catch { workspace.endAgentCheckpoint(); throw error }
            workspace.endAgentCheckpoint()
            guard workspace.rootURL == project, !files.isEmpty else { throw ProjectAgentFailure.recovery("Project changed or snapshot is empty") }
            let path = try await checked("umask 077; command -v python3 >/dev/null && command -v nohup >/dev/null && mkdir -p -- \"$HOME/.cache/3012-agent\" && chmod 700 -- \"$HOME/.cache/3012-agent\" && mktemp -d \"$HOME/.cache/3012-agent/job.XXXXXXXXXX\"", ssh: ssh, epoch: epoch).trimmingCharacters(in: .whitespacesAndNewlines)
            guard path.hasPrefix("/"), !path.contains("\n"), path.range(of: #"/\.cache/3012-agent/job\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else { throw ProjectAgentFailure.recovery("Invalid private job directory") }
            directory = path
            _ = try await checked("mkdir -- " + AgentTestScript.quote(path + "/source"), ssh: ssh, epoch: epoch)
            var uploadedViaTar = false
            if files.count > 3 {
                status = VPSAgentStatus(state: "uploading", detail: "Packing & uploading \(files.count) files (tar)…", events: [], tests: [], updated: Date().timeIntervalSince1970)
                if let tarData = try? await Task.detached(priority: .utility, operation: {
                    try SnapshotTarArchive.build(root: snapshot, files: files)
                }).value {
                    guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let remoteTar = path + "/source.tar"
                    try await ssh.uploadDataViaSFTP(data: tarData, remotePath: remoteTar)
                    guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let extract = try await ssh.executeAgentCommand(SnapshotTarArchive.remoteExtractCommand(tarPath: remoteTar, destDir: path + "/source"))
                    if extract.exitCode == 0 {
                        uploadedViaTar = true
                    }
                }
            }
            if !uploadedViaTar {
                for (index, relative) in files.enumerated() {
                    errorMessage = nil
                    status = VPSAgentStatus(state: "uploading", detail: "Uploading \(index + 1)/\(files.count): \(relative)", events: [], tests: [], updated: Date().timeIntervalSince1970)
                    let parent = (relative as NSString).deletingLastPathComponent
                    if !parent.isEmpty { _ = try await checked("mkdir -p -- " + AgentTestScript.quote(path + "/source/" + parent), ssh: ssh, epoch: epoch) }
                    let source = try ProjectFileAccess.target(relative, root: snapshot)
                    let data = try await Task.detached(priority: .utility) { try Data(contentsOf: source) }.value
                    guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    try await ssh.uploadDataViaSFTP(data: data, remotePath: path + "/source/" + relative)
                    if let mode = try FileManager.default.attributesOfItem(atPath: source.path)[.posixPermissions] as? NSNumber, mode.intValue & 0o100 != 0 {
                        _ = try await checked("chmod u+x -- " + AgentTestScript.quote(path + "/source/" + relative), ssh: ssh, epoch: epoch)
                    }
                }
            }
            guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            try await ssh.uploadDataViaSFTP(data: Data(contentsOf: workerURL), remotePath: path + "/agent_worker.py")
            let config: [String: Any] = ["endpoint": endpoint.absoluteString, "apiKey": key, "model": profile.resolvedModelID,
                                          "goal": goal, "testCommand": testCommand, "maxSteps": min(24, max(4, steps))]
            let value = VPSAgentJob(id: UUID(), projectPath: WorkspaceManager.canonicalPath(project), hostID: host.id,
                                    host: host.host, username: host.username, port: host.port, directory: path, goal: String(goal.prefix(1000)), created: Date())
            let queued = VPSAgentStatus(state: "queued", detail: "Waiting for worker launch", events: [], tests: [], updated: Date().timeIntervalSince1970)
            guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            try await ssh.uploadDataViaSFTP(data: JSONEncoder().encode(queued), remotePath: path + "/status.json")
            // Persist before sending credentials or launching: recovery always knows their remote owner.
            try persist(value, project: project)
            job = value
            launched = true // preserve this journal even if upload/launch acknowledgement is lost
            guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            try await ssh.uploadDataViaSFTP(data: JSONSerialization.data(withJSONObject: config), remotePath: path + "/config.json")
            _ = try await checked("chmod 600 -- " + AgentTestScript.quote(path + "/config.json"), ssh: ssh, epoch: epoch)
            _ = try await checked("nohup python3 " + AgentTestScript.quote(path + "/agent_worker.py") + " " + AgentTestScript.quote(path) + " </dev/null >/dev/null 2>&1 &", ssh: ssh, epoch: epoch)
            status = VPSAgentStatus(state: "queued", detail: "Submitted to VPS. Refresh to follow progress; the worker continues independently of the phone.", events: [], tests: [], updated: Date().timeIntervalSince1970)
        } catch {
            errorMessage = error.localizedDescription
            if let directory, !launched, ssh.connectionEpoch == epoch {
                _ = try? await ssh.executeAgentCommand("rm -rf -- " + AgentTestScript.quote(directory))
            }
        }
    }

    func retrySubmission(ssh: SSHWorkspaceService) async {
        guard !busy, let job, matches(job, ssh) else { return }
        busy = true; defer { finishBusyOperation() }
        do {
            _ = try await checked("nohup python3 " + AgentTestScript.quote(job.directory + "/agent_worker.py") + " " + AgentTestScript.quote(job.directory) + " </dev/null >/dev/null 2>&1 &", ssh: ssh, epoch: ssh.connectionEpoch)
            errorMessage = "Submission retried under a per-job lock. Refresh for actual state. Finished tasks are never restarted."
        } catch { errorMessage = error.localizedDescription }
    }

    func refresh(ssh: SSHWorkspaceService) async {
        guard !busy, let job, matches(job, ssh) else { errorMessage = "Connect to the same SSH host/profile to resume this task."; return }
        busy = true; defer { finishBusyOperation() }
        let epoch = ssh.connectionEpoch
        do {
            // This command only inspects lifecycle under the worker's lock; it never restarts a task.
            _ = try await checked("python3 " + AgentTestScript.quote(job.directory + "/agent_worker.py") + " " + AgentTestScript.quote(job.directory) + " --status", ssh: ssh, epoch: epoch)
            let data = try await ssh.downloadDataViaSFTP(remotePath: job.directory + "/status.json", maxBytes: 600_000)
            let value = try JSONDecoder().decode(VPSAgentStatus.self, from: data)
            guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            status = value; errorMessage = nil
            if value.resultReady == true {
                let data = try await ssh.downloadDataViaSFTP(remotePath: job.directory + "/result.json", maxBytes: 16 * 1024 * 1024)
                guard ssh.connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                result = try JSONDecoder().decode(VPSAgentResult.self, from: data)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func cancel(ssh: SSHWorkspaceService) async {
        guard !busy, let job, matches(job, ssh) else { return }
        busy = true; defer { finishBusyOperation() }
        do {
            _ = try await checked("umask 077; touch -- " + AgentTestScript.quote(job.directory + "/cancel"), ssh: ssh, epoch: ssh.connectionEpoch)
            errorMessage = "Cancellation requested. Refresh to confirm the worker stopped (an API request may take up to 60 seconds)."
        } catch { errorMessage = error.localizedDescription }
    }

    func apply(workspace: WorkspaceManager, projectAgent: ProjectAgentService) async {
        guard !busy, let job, !job.applied, let result, let project = root,
              workspace.rootURL == project, job.projectPath == WorkspaceManager.canonicalPath(project) else { return }
        busy = true; defer { finishBusyOperation() }
        do {
            for change in result.changes {
                guard !Self.isBlockedVPSChangePath(change.path) else {
                    throw ProjectAgentFailure.invalidPath(change.path)
                }
            }
            try await projectAgent.applyVPSChanges(result.changes, label: "VPS Agent • \(job.id.uuidString.prefix(8))", workspace: workspace)
            var updated = job; updated.applied = true
            try persist(updated, project: project)
            self.job = updated
            await projectAgent.record("VPS Agent", "Task \(job.id): \(result.summary.prefix(1500)); final test exit \(result.tests.last?.exitCode.description ?? "unknown")", project: project)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func remove(ssh: SSHWorkspaceService) async {
        guard !busy, let job, let root, matches(job, ssh), let state = status?.state,
              ["completed", "needsReview", "cancelled", "failed", "interrupted"].contains(state) else { return }
        busy = true; defer { finishBusyOperation() }
        do {
            _ = try await checked("python3 " + AgentTestScript.quote(job.directory + "/agent_worker.py") + " " + AgentTestScript.quote(job.directory) + " --can-remove && rm -rf -- " + AgentTestScript.quote(job.directory), ssh: ssh, epoch: ssh.connectionEpoch)
            try FileManager.default.removeItem(at: journal(root))
            self.job = nil; status = nil; result = nil; errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    /// Removes only the local iOS job record so a rebooted/orphaned VPS never permanently blocks new tasks.
    func forceClearLocalJob() {
        guard !busy else { return }
        if let root {
            try? FileManager.default.removeItem(at: journal(root))
        }
        job = nil
        status = nil
        result = nil
        errorMessage = nil
    }
}
