import Combine

/// Own the graph once per app. Feature views observe only the objects they display.
@MainActor
final class AppServices: ObservableObject {
    let onDeviceAgent = OnDeviceAgentService()
    let workspace = WorkspaceManager()
    let liveServer = LiveServerService()
    let runner = CodeRunnerService()
    let aiService = AIAgentService()
    let projectAgent = ProjectAgentService()
    let gitService = GitService()
    let sshService = SSHWorkspaceService()
    let extStore = ExtensionStoreService()
    let intelligence = CodeIntelligenceService()
    let timelineService = FileTimelineAndArchiveService.shared
    let theosService = TheosBuildService()
    let xtoolService = XtoolBuildService()
    let daemonService = LocalDaemonService()
    let pcSyncService = PCSyncService()
}
