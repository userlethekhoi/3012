import Foundation
import Combine

@MainActor
public final class ProjectAgentService: ObservableObject {
    let vpsAgent = VPSAgentService()
    @Published private(set) var memory = ProjectMemory()
    @Published private(set) var checkpoints: [ProjectCheckpointSummary] = []
    @Published private(set) var lastTest: AgentSSHTestResult?
    @Published private(set) var isApplying = false
    @Published private(set) var isRunningTest = false
    @Published private(set) var testStatus = ""
    @Published var errorMessage: String?
    private var root: URL?
    private var repository: ProjectAgentRepository?
    private var activation = UUID()
    private var loading: Task<(ProjectMemory, [ProjectCheckpointSummary]), Error>?

    func activate(_ url: URL) async {
        if root == url, repository != nil {
            if let loading { await finishLoading(loading, request: activation) }
            return
        }
        let request = UUID()
        activation = request
        root = url
        memory = ProjectMemory()
        checkpoints = []
        lastTest = nil
        errorMessage = nil
        let store = ProjectAgentRepository(root: url, directory: WorkspaceManager.metaDirectory(for: url).appendingPathComponent("agent"))
        repository = store
        let task = Task {
            let value = try await store.memory()
            let list = try await store.checkpoints()
            return (value, list)
        }
        loading = task
        await finishLoading(task, request: request)
    }

    private func finishLoading(_ task: Task<(ProjectMemory, [ProjectCheckpointSummary]), Error>, request: UUID) async {
        do {
            let (value, list) = try await task.value
            guard activation == request else { return }
            memory = value
            checkpoints = list
            loading = nil
            if list.contains(where: { $0.state == .prepared || $0.state == .recoveryRequired }) {
                errorMessage = L10n.tr("Checkpoint chưa hoàn tất. Mở /checkpoints để khôi phục.", "An interrupted checkpoint needs recovery. Open /checkpoints to restore it.")
            }
        } catch {
            if activation == request { loading = nil; errorMessage = error.localizedDescription }
        }
    }

    func saveMemory(_ draft: ProjectMemory, project: URL) async {
        guard root == project, let repository else { return }
        let request = activation
        do {
            let saved = try await repository.updateNotes(draft)
            if activation == request { memory = saved; errorMessage = nil }
        } catch { if activation == request { errorMessage = error.localizedDescription } }
    }

    func record(_ kind: String, _ detail: String, project: URL) async {
        guard root == project, let repository else { return }
        let request = activation
        do {
            let value = try await repository.recordEvent(kind, detail)
            if activation == request { memory = value }
        } catch { if activation == request { errorMessage = error.localizedDescription } }
    }

    func apply(_ edits: [AgentProposedEdit], messageID: UUID, workspace: WorkspaceManager, ai: AIAgentService) async {
        guard !isApplying, !workspace.isApplyingAgentCheckpoint, !edits.isEmpty else { return }
        let requestedRoot = workspace.rootURL
        await activate(requestedRoot)
        guard workspace.rootURL == requestedRoot, root == requestedRoot,
              !isApplying, !workspace.isApplyingAgentCheckpoint,
              let repository, let root, await workspace.saveAllTabsAsync(),
              workspace.rootURL == requestedRoot, self.root == requestedRoot,
              !isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let canonical = WorkspaceManager.canonicalPath(root)
        guard edits.allSatisfy({ $0.workspacePath == nil || $0.workspacePath == canonical }) else {
            errorMessage = L10n.tr("Đề xuất thuộc project khác", "This proposal belongs to another project.")
            return
        }
        isApplying = true
        workspace.isApplyingAgentCheckpoint = true
        defer { isApplying = false; workspace.endAgentCheckpoint() }
        do {
            let changes = edits.map { ProjectFileChange(path: $0.relativePath, before: $0.previousContent, after: $0.newContent) }
            let checkpoint = try await repository.apply(changes: changes, label: "AI • \(edits.count) files", messageID: messageID, editIDs: edits.map(\.id))
            if WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(requestedRoot) {
                workspace.finishCheckpointMutation(checkpoint.changes, restoring: false)
            }
            for edit in edits { ai.markEditState(messageID: messageID, editID: edit.id, newState: .applied) }
            if self.root == root {
                checkpoints = try await repository.checkpoints()
                await record("checkpoint", "Applied \(checkpoint.id.uuidString): " + edits.map(\.relativePath).joined(separator: ", "), project: root)
                errorMessage = nil
            }
        } catch {
            if WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(requestedRoot) {
                workspace.reloadOpenTabsFromDisk()
                workspace.reloadTree()
            }
            if self.root == root {
                errorMessage = error.localizedDescription
                checkpoints = (try? await repository.checkpoints()) ?? checkpoints
            }
        }
    }

    func restore(_ id: UUID, workspace: WorkspaceManager, ai: AIAgentService) async {
        guard !isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let requestedRoot = workspace.rootURL
        await activate(requestedRoot)
        guard workspace.rootURL == requestedRoot, root == requestedRoot,
              !isApplying, !workspace.isApplyingAgentCheckpoint,
              let repository, let root, await workspace.saveAllTabsAsync(),
              workspace.rootURL == requestedRoot, self.root == requestedRoot,
              !isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        isApplying = true
        workspace.isApplyingAgentCheckpoint = true
        defer { isApplying = false; workspace.endAgentCheckpoint() }
        do {
            let checkpoint = try await repository.restore(id)
            if WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(requestedRoot) {
                workspace.finishCheckpointMutation(checkpoint.changes, restoring: true)
            }
            if let messageID = checkpoint.messageID {
                for editID in checkpoint.editIDs { ai.markEditState(messageID: messageID, editID: editID, newState: .pending) }
            }
            if self.root == root {
                checkpoints = try await repository.checkpoints()
                await record("restore", "Restored checkpoint \(id.uuidString)", project: root)
                errorMessage = nil
            }
        } catch {
            if WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(requestedRoot) {
                workspace.reloadOpenTabsFromDisk()
                workspace.reloadTree()
            }
            if self.root == root { errorMessage = error.localizedDescription }
        }
    }

    private func captureTestSnapshot(workspace: WorkspaceManager, root: URL, destination: URL) async throws -> [String] {
        guard !workspace.isApplyingAgentCheckpoint else { throw ProjectAgentFailure.conflict("Project is being updated") }
        workspace.isApplyingAgentCheckpoint = true
        defer { workspace.endAgentCheckpoint() }
        return try await Task.detached(priority: .utility) { try AgentTestSnapshot.create(root: root, destination: destination) }.value
    }

    func applyVPSChanges(_ changes: [ProjectFileChange], label: String, workspace: WorkspaceManager) async throws {
        guard !isApplying, !isRunningTest, !workspace.isApplyingAgentCheckpoint else {
            throw ProjectAgentFailure.conflict("Another project operation is running")
        }
        let project = workspace.rootURL
        await activate(project)
        guard root == project, workspace.rootURL == project,
              !isApplying, !isRunningTest, !workspace.isApplyingAgentCheckpoint,
              let repository, await workspace.saveAllTabsAsync(),
              root == project, workspace.rootURL == project,
              !isApplying, !isRunningTest, !workspace.isApplyingAgentCheckpoint else {
            throw ProjectAgentFailure.conflict("Project changed or could not be saved")
        }
        guard !changes.isEmpty else { return }
        isApplying = true
        workspace.isApplyingAgentCheckpoint = true
        defer { isApplying = false; workspace.endAgentCheckpoint() }
        do {
            let checkpoint = try await repository.apply(changes: changes, label: label, messageID: nil, editIDs: [])
            if WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(project) {
                workspace.finishCheckpointMutation(checkpoint.changes, restoring: false)
            }
            if root == project { checkpoints = try await repository.checkpoints() }
        } catch {
            if WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(project) {
                workspace.reloadOpenTabsFromDisk()
                workspace.reloadTree()
            }
            if self.root == project {
                self.checkpoints = (try? await repository.checkpoints()) ?? self.checkpoints
            }
            throw error
        }
    }

    /// Commands are explicitly approved in the chat/sheet before this method is called.
    func runTest(command: String, workspace: WorkspaceManager, ssh: SSHWorkspaceService) async -> AgentSSHTestResult? {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isRunningTest, !isApplying, !command.isEmpty, command.utf8.count <= 8000 else { return nil }
        let requestedRoot = workspace.rootURL
        await activate(requestedRoot)
        guard workspace.rootURL == requestedRoot, root == requestedRoot,
              !isRunningTest, !isApplying, !workspace.isApplyingAgentCheckpoint else { return nil }
        guard ssh.isConnected else { errorMessage = L10n.tr("Kết nối VPS SSH trước", "Connect to a VPS over SSH first."); return nil }
        guard await workspace.saveAllTabsAsync(),
              workspace.rootURL == requestedRoot, root == requestedRoot,
              !isRunningTest, !isApplying, !workspace.isApplyingAgentCheckpoint else { return nil }
        let project = workspace.rootURL
        let request = activation
        let connection = ssh.connectionEpoch
        isRunningTest = true
        testStatus = "Preparing saved source snapshot…"
        lastTest = nil
        errorMessage = nil
        defer { isRunningTest = false; testStatus = "" }
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("3012-agent-" + UUID().uuidString)
        var remote: String?
        defer { try? FileManager.default.removeItem(at: snapshot) }
        do {
            let files = try await captureTestSnapshot(workspace: workspace, root: project, destination: snapshot)
            guard !files.isEmpty else { throw ProjectAgentFailure.limit("No test source files") }
            guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            let created = try await ssh.executeAgentCommand("umask 077; mktemp -d /tmp/3012-agent.XXXXXXXXXX")
            let directory = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard created.exitCode == 0, directory.range(of: #"^/tmp/3012-agent\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
                throw ProjectAgentFailure.recovery("Could not create a private test directory on VPS")
            }
            remote = directory
            var uploadedViaTar = false
            if files.count > 3 {
                testStatus = "Packing & uploading \(files.count) files (tar)…"
                if let tarData = try? await Task.detached(priority: .utility, operation: {
                    try SnapshotTarArchive.build(root: snapshot, files: files)
                }).value {
                    guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let remoteTar = directory + "/.3012-snapshot.tar"
                    try await ssh.uploadDataViaSFTP(data: tarData, remotePath: remoteTar)
                    guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let extracted = try await ssh.executeAgentCommand(SnapshotTarArchive.remoteExtractCommand(tarPath: remoteTar, destDir: directory))
                    if extracted.exitCode == 0 {
                        uploadedViaTar = true
                    } else {
                        guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                        _ = try? await ssh.executeAgentCommand("rm -f -- " + AgentTestScript.quote(remoteTar))
                    }
                }
            }
            if !uploadedViaTar {
                for (index, path) in files.enumerated() {
                    testStatus = "Uploading \(index + 1)/\(files.count): \(path)"
                    guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let parent = (path as NSString).deletingLastPathComponent
                    if !parent.isEmpty {
                        let made = try await ssh.executeAgentCommand("mkdir -p -- " + AgentTestScript.quote(directory + "/" + parent))
                        guard made.exitCode == 0 else { throw ProjectAgentFailure.recovery(made.output) }
                    }
                    let source = try ProjectFileAccess.target(path, root: snapshot)
                    let data = try await Task.detached(priority: .utility) { try Data(contentsOf: source) }.value
                    guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    try await ssh.uploadDataViaSFTP(data: data, remotePath: directory + "/" + path)
                    let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
                    if let permissions = attributes[.posixPermissions] as? NSNumber, permissions.intValue & 0o100 != 0 {
                        let changed = try await ssh.executeAgentCommand("chmod u+x -- " + AgentTestScript.quote(directory + "/" + path))
                        guard changed.exitCode == 0 else { throw ProjectAgentFailure.recovery(changed.output) }
                    }
                }
            }
            guard ssh.connectionEpoch == connection else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            let marker = "__3012_TEST_" + UUID().uuidString + ":"
            testStatus = "Running approved command (180s deadline)…"
            let execution = try await ssh.executeAgentCommand(AgentTestScript.command(directory: directory, command: command, marker: marker))
            guard execution.exitCode == 0 else { throw ProjectAgentFailure.recovery(execution.output) }
            let (code, output) = try AgentTestScript.parse(execution.output, marker: marker)
            let result = AgentSSHTestResult(command: command, exitCode: code, output: output, remoteDirectory: directory)
            if activation == request {
                lastTest = result
                let evidence = "Exit code: \(code)\nCommand: \(command.prefix(400))\nSnapshot: \(directory)\n" + String(output.suffix(1600))
                await record("SSH test", evidence, project: project)
            }
            // Only the exact mktemp-owned directory is removed, never a mounted project.
            if ssh.connectionEpoch == connection { _ = try? await ssh.executeAgentCommand("rm -rf -- " + AgentTestScript.quote(directory)) }
            return activation == request ? result : nil
        } catch {
            if let remote, ssh.connectionEpoch == connection { _ = try? await ssh.executeAgentCommand("rm -rf -- " + AgentTestScript.quote(remote)) }
            if activation == request {
                errorMessage = error.localizedDescription
                await record("SSH test incomplete", error.localizedDescription, project: project)
            }
            return nil
        }
    }
}
