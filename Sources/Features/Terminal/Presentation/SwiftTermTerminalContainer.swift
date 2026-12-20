import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

public struct SwiftTermTerminalContainer: UIViewRepresentable {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var daemonService: LocalDaemonService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var gitService: GitService
    var xtoolService: XtoolBuildService? = nil
    var theosService: TheosBuildService? = nil
    var onOpenSSHQuickSheet: (() -> Void)? = nil

    public init(
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        daemonService: LocalDaemonService,
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        aiService: AIAgentService,
        gitService: GitService,
        xtoolService: XtoolBuildService? = nil,
        theosService: TheosBuildService? = nil,
        onOpenSSHQuickSheet: (() -> Void)? = nil
    ) {
        self.sshService = sshService
        self.runner = runner
        self.daemonService = daemonService
        self.workspace = workspace
        self.preferences = preferences
        self.aiService = aiService
        self.gitService = gitService
        self.xtoolService = xtoolService
        self.theosService = theosService
        self.onOpenSSHQuickSheet = onOpenSSHQuickSheet
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> UIView {
        let wrapper = UIView()
        wrapper.backgroundColor = UIColor(hexString: preferences.activePalette.editorBackground)

        // Compact Special Terminal Key Bar (Esc, Tab, Ctrl+C, Arrows + Quick CLI Pills)
        let keyBar = context.coordinator.makeTerminalShortcutBar()
        keyBar.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(keyBar)

        let termView = TerminalView(frame: .zero)
        termView.translatesAutoresizingMaskIntoConstraints = false
        termView.terminalDelegate = context.coordinator
        applyTheme(to: termView)
        wrapper.addSubview(termView)

        NSLayoutConstraint.activate([
            keyBar.topAnchor.constraint(equalTo: wrapper.topAnchor),
            keyBar.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            keyBar.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            keyBar.heightAnchor.constraint(equalToConstant: 32),

            termView.topAnchor.constraint(equalTo: keyBar.bottomAnchor),
            termView.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            termView.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            termView.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])

        context.coordinator.terminalView = termView
        context.coordinator.bindStreams()
        return wrapper
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        if let termView = context.coordinator.terminalView {
            applyTheme(to: termView)
        }
        context.coordinator.syncConnectionModeIfChanged()
    }

    public static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    private func applyTheme(to termView: TerminalView) {
        let palette = preferences.activePalette
        termView.nativeBackgroundColor = UIColor(hexString: palette.editorBackground)
        termView.nativeForegroundColor = UIColor(hexString: palette.foreground)
        termView.caretColor = UIColor(hexString: palette.accent)
        let fSize = max(11, min(preferences.fontSize - 1, 20))
        termView.font = UIFont.monospacedSystemFont(ofSize: fSize, weight: .regular)
    }

    public final class Coordinator: NSObject, TerminalViewDelegate {
        @MainActor private static weak var activePTYOwner: Coordinator?
        @MainActor private static weak var activePTYService: SSHWorkspaceService?
        @MainActor private static weak var activeDaemonOutputOwner: Coordinator?
        @MainActor private static weak var activeDaemonService: LocalDaemonService?

        var parent: SwiftTermTerminalContainer
        weak var terminalView: TerminalView?
        private var wasConnectedSSH: Bool = false
        var localLineBuffer: String = ""
        var commandHistory: [String] = []
        var historyCursor: Int = 0
        var localCWD: URL?
        var lastSyncedWorkspaceRoot: URL?
        var activeREPL: String? = nil
        var isExecutingAsyncCommand: Bool = false
        var utf8Accumulator: [UInt8] = []
        var escapeBuffer: [UInt8] = []
        var isCollectingEscape: Bool = false
        var lastWasCR: Bool = false
        var pendingCommands: [String] = []
        var isDrainingCommands: Bool = false
        var drainRunID: UInt64 = 0
        var activeCommandTask: Task<Void, Never>? = nil
        let unixEngine = LocalUnixTerminalEngine()
        @MainActor lazy var mountedFolderStore = LocalMountedFolderStore()
        var interactiveStdinBuffer: String = ""
        var sessionEnv: [String: String] = [
            "OS": "iOS_NonJB_Sandbox",
            "SHELL": LocalUnixTerminalEngine.isRuntimeAvailable ? "/bin/sh (ios_system)" : "3012-Workstation-Shell",
            "TERM": "xterm-256color",
            "HOME": "Documents/Workspace",
            "PATH": "/usr/local/bin:/usr/bin:/bin"
        ]

        init(parent: SwiftTermTerminalContainer) {
            self.parent = parent
        }

        @MainActor
        func bindStreams() {
            wasConnectedSSH = parent.sshService.isConnected
            lastSyncedWorkspaceRoot = parent.workspace.rootURL.standardizedFileURL
            localCWD = parent.workspace.rootURL
            syncLocalUnixEnvironment()
            Self.activePTYOwner = self
            Self.activePTYService = parent.sshService
            parent.sshService.onPTYOutput = { [weak self] bytes in
                guard let self, let tv = self.terminalView else { return }
                tv.feed(byteArray: bytes[...])
            }
            Self.activeDaemonOutputOwner = self
            Self.activeDaemonService = parent.daemonService
            parent.daemonService.onTerminalOutput = { [weak self] text in
                guard let self, let tv = self.terminalView, !self.parent.sshService.isConnected else { return }
                tv.feed(text: "\r\n\u{001B}[38;5;114m\(text)\u{001B}[0m")
            }

            if parent.sshService.isConnected {
                feedWelcomeBanner(remote: true)
                if !parent.sshService.ptyScrollbackBuffer.isEmpty {
                    terminalView?.feed(byteArray: parent.sshService.ptyScrollbackBuffer[...])
                }
            } else {
                feedWelcomeBanner(remote: false)
                printLocalPrompt()
            }
        }

        @MainActor
        func teardown() {
            drainRunID &+= 1
            pendingCommands.removeAll()
            unixEngine.interruptRunningCommand()
            activeCommandTask?.cancel()
            activeCommandTask = nil
            interactiveStdinBuffer = ""
            mountedFolderStore.releaseAllSecurityScopedAccess()
            isDrainingCommands = false
            isExecutingAsyncCommand = false
            terminalView?.terminalDelegate = nil
            terminalView = nil
            if Self.activePTYOwner === self && Self.activePTYService === parent.sshService {
                parent.sshService.onPTYOutput = nil
                Self.activePTYOwner = nil
                Self.activePTYService = nil
            }
            if Self.activeDaemonOutputOwner === self && Self.activeDaemonService === parent.daemonService {
                parent.daemonService.onTerminalOutput = nil
                Self.activeDaemonOutputOwner = nil
                Self.activeDaemonService = nil
            }
        }

        @MainActor
        func syncConnectionModeIfChanged() {
            let nowSSH = parent.sshService.isConnected
            if nowSSH != wasConnectedSSH {
                wasConnectedSSH = nowSSH
                if nowSSH {
                    terminalView?.feed(text: "\r\n\u{001B}[1;32m[SSH] Connected to Remote PTY (\(parent.sshService.connectedProfile?.host ?? "VPS"))\u{001B}[0m\r\n")
                } else {
                    terminalView?.feed(text: "\r\n\u{001B}[1;33m[LOCAL] Switched back to 3012 Full Workstation Shell\u{001B}[0m\r\n")
                    printLocalPrompt()
                }
            }

            let currentRoot = parent.workspace.rootURL.standardizedFileURL
            if lastSyncedWorkspaceRoot?.standardizedFileURL != currentRoot {
                lastSyncedWorkspaceRoot = currentRoot
                localCWD = parent.workspace.rootURL
                drainRunID &+= 1
                pendingCommands.removeAll()
                unixEngine.interruptRunningCommand()
                activeCommandTask?.cancel()
                activeCommandTask = nil
                interactiveStdinBuffer = ""
                isDrainingCommands = false
                isExecutingAsyncCommand = false
                activeREPL = nil
                syncLocalUnixEnvironment()
                if !nowSSH {
                    terminalView?.feed(text: "\r\n\u{001B}[1;36m[WORKSPACE]\u{001B}[0m Switched directory -> \u{001B}[1;33m\(parent.workspace.rootURL.lastPathComponent)\u{001B}[0m\r\n")
                    printLocalPrompt()
                }
            }
        }

        @MainActor
        private func feedWelcomeBanner(remote: Bool) {
            guard let tv = terminalView else { return }
            if remote {
                tv.feed(text: "\u{001B}[1;36m3012 Xterm-256Color Terminal — Remote SSH PTY Active\u{001B}[0m\r\n")
            } else {
                let keepTag = parent.daemonService.isKeepAliveActive
                    ? "\u{001B}[1;32mKeep-Alive ON\u{001B}[0m"
                    : "\u{001B}[33mKeep-Alive OFF\u{001B}[0m"
                let unixTag = LocalUnixTerminalEngine.isRuntimeAvailable
                    ? "\u{001B}[1;32mPOSIX ios_system (61 cmds + sh)\u{001B}[0m"
                    : "\u{001B}[33mFallback Builtin Shell\u{001B}[0m"
                tv.feed(text: "\u{001B}[1;36m3012 Local Unix Terminal v4.0\u{001B}[0m (\(unixTag) • \(keepTag))\r\n")
                tv.feed(text: "Real pipes \u{001B}[36m|\u{001B}[0m, \u{001B}[36msh\u{001B}[0m, \u{001B}[36mgrep/sed/awk/find/tar/curl\u{001B}[0m, \u{001B}[1;32mmount\u{001B}[0m (Files.app), \u{001B}[1;35mclaude\u{001B}[0m/\u{001B}[1;35mopencode\u{001B}[0m, \u{001B}[36mcode\u{001B}[0m, \u{001B}[36mgit\u{001B}[0m. Type \u{001B}[1;33mhelp\u{001B}[0m or \u{001B}[1;33munix\u{001B}[0m.\r\n")
            }
        }

        @MainActor
        func syncLocalUnixEnvironment() {
            let cwd = localCWD ?? parent.workspace.rootURL
            let allowed = mountedFolderStore.allowedRootPaths(workspaceRoot: parent.workspace.rootURL)
            unixEngine.syncSessionEnvironment(
                workspaceRoot: parent.workspace.rootURL,
                cwd: cwd,
                allowedPaths: allowed,
                env: sessionEnv
            )
        }

        @MainActor
        func printLocalPrompt() {
            if let existingCWD = localCWD, !isAllowedLocalPath(existingCWD, allowRoot: true) {
                localCWD = parent.workspace.rootURL
            }
            let cwd = localCWD ?? parent.workspace.rootURL
            let dirName: String
            let dirColor: String
            if let mount = mountedFolderStore.containingMount(for: cwd, allowRoot: true),
               let mountRoot = mountedFolderStore.resolvedURL(for: mount.id) {
                let canonCWD = WorkspaceManager.canonicalPath(cwd)
                let canonMount = WorkspaceManager.canonicalPath(mountRoot)
                dirName = (canonCWD == canonMount) ? "@\(mount.alias)" : "@\(mount.alias)/\(cwd.lastPathComponent)"
                dirColor = "\u{001B}[1;36m"
            } else {
                dirName = (WorkspaceManager.canonicalPath(cwd) == WorkspaceManager.canonicalPath(parent.workspace.rootURL))
                    ? "Workspace"
                    : cwd.lastPathComponent
                dirColor = "\u{001B}[1;34m"
            }
            if let repl = activeREPL {
                terminalView?.feed(text: "\u{001B}[1;35m\(repl)\u{001B}[0m:\(dirColor)\(dirName)\u{001B}[0m> ")
            } else {
                terminalView?.feed(text: "\u{001B}[1;32m3012\u{001B}[0m:\(dirColor)\(dirName)\u{001B}[0m$ ")
            }
        }

        func makeTerminalShortcutBar() -> UIView {
            let bar = UIScrollView()
            bar.backgroundColor = UIColor.black.withAlphaComponent(0.28)
            bar.showsHorizontalScrollIndicator = false

            let stack = UIStackView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .horizontal
            stack.spacing = 5
            stack.alignment = .center
            bar.addSubview(stack)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: bar.contentLayoutGuide.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(equalTo: bar.contentLayoutGuide.trailingAnchor, constant: -8),
                stack.topAnchor.constraint(equalTo: bar.contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: bar.contentLayoutGuide.bottomAnchor),
                stack.heightAnchor.constraint(equalTo: bar.frameLayoutGuide.heightAnchor)
            ])

            let keys: [(label: String?, sfSymbol: String?, seq: [UInt8])] = [
                ("ESC", nil, [0x1B]),
                ("TAB", "arrow.right.to.line", [0x09]),
                ("CTRL+C", nil, [0x03]),
                ("CTRL+D", nil, [0x04]),
                ("CTRL+L", nil, [0x0C]),
                (nil, "arrow.up", [0x1B, 0x5B, 0x41]),
                (nil, "arrow.down", [0x1B, 0x5B, 0x42]),
                (nil, "arrow.left", [0x1B, 0x5B, 0x44]),
                (nil, "arrow.right", [0x1B, 0x5B, 0x43]),
                ("-", nil, Array("-".utf8)),
                ("/", nil, Array("/".utf8)),
                ("|", nil, Array(" | ".utf8)),
                (">", nil, Array(">".utf8)),
                ("&&", nil, Array(" && ".utf8)),
                ("mount", nil, Array("mount\r".utf8)),
                ("ls -la", nil, Array("ls -la\r".utf8)),
                ("sh", nil, Array("sh -c '".utf8)),
                ("make", nil, Array("make\r".utf8)),
                ("make pkg", nil, Array("make -j2 package FINALPACKAGE=1\r".utf8)),
                ("claude", nil, Array("claude ".utf8)),
                ("opencode", nil, Array("opencode ".utf8)),
                ("xtool", nil, Array("xtool ".utf8)),
                ("code", nil, Array("code ".utf8)),
                ("dir", nil, Array("dir\r".utf8))
            ]

            for item in keys {
                let isCLI = (item.label == "claude" || item.label == "opencode")
                let isMake = (item.label == "make" || item.label == "make pkg")
                var config = UIButton.Configuration.filled()
                config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
                config.cornerStyle = .fixed
                config.background.cornerRadius = 5
                config.baseBackgroundColor = isMake
                    ? UIColor.systemGreen.withAlphaComponent(0.24)
                    : (isCLI ? UIColor.systemPurple.withAlphaComponent(0.25) : UIColor.white.withAlphaComponent(0.14))
                config.baseForegroundColor = isMake ? UIColor.systemGreen : (isCLI ? UIColor.systemPurple : .white)
                if let sf = item.sfSymbol {
                    config.image = UIImage(
                        systemName: sf,
                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                    )
                } else if let label = item.label {
                    config.title = label
                    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                        var outgoing = incoming
                        outgoing.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
                        return outgoing
                    }
                }
                let btn = UIButton(configuration: config)
                let seq = item.seq
                btn.addAction(UIAction { [weak self] _ in
                    guard let self, let tv = self.terminalView else { return }
                    self.send(source: tv, data: seq[...])
                }, for: .touchUpInside)
                stack.addArrangedSubview(btn)
            }

            return bar
        }
    }
}
