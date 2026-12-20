import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

extension SwiftTermTerminalContainer.Coordinator {
    // MARK: - xtool Subcommand Handler
    @MainActor
    func handleXtoolCommand(
        args: [String],
        cwd: URL,
        emit: @escaping @MainActor (String) -> Void
    ) async {
        let service = parent.xtoolService ?? XtoolBuildService()
        let sub = args.first?.lowercased() ?? "help"
        let tail = Array(args.dropFirst())

        switch sub {
        case "new", "init", "create":
            let name = tail.first(where: { !$0.hasPrefix("-") }) ?? "App3012"
            let flags = tail.filter { $0.hasPrefix("-") }
            let bundleArg = tail.dropFirst().first(where: { !$0.hasPrefix("-") }) ?? "com.dev.\(name.lowercased())"
            let kind: XtoolTemplateKind = flags.contains("--widget")
                ? .swiftUIWidgetExtension
                : (flags.contains("--modmenu") ? .modMenuHostApp : .swiftUIApp)
            if let entry = service.scaffoldTemplate(kind: kind, appName: name, bundleID: bundleArg, in: parent.workspace) {
                emit("\u{001B}[32m[xtool new]\u{001B}[0m Created \(kind.title) -> \(parent.workspace.relativePath(for: entry))\n")
            } else {
                emit("\u{001B}[31m[xtool new]\u{001B}[0m Failed to generate template.\n")
            }

        case "sync":
            let root = parent.workspace.rootURL
            guard await parent.workspace.saveAllTabsAsync(), parent.workspace.rootURL == root else { return }
            let msg = service.syncXtoolManifests(
                in: parent.workspace,
                isEnglish: parent.preferences.appLanguage != .vietnamese
            )
            emit("\u{001B}[36m[xtool sync]\u{001B}[0m \(msg)\n")

        case "inject":
            guard tail.count >= 2 else {
                emit("Usage: xtool inject <App.ipa> <Tweak.dylib>\n")
                return
            }
            let ipaURL = resolvePath(tail[0], cwd: cwd)
            let dylibURL = resolvePath(tail[1], cwd: cwd)
            guard isWithinWorkspace(ipaURL, allowRoot: false), isWithinWorkspace(dylibURL, allowRoot: false) else {
                emit("\u{001B}[31m[xtool inject]\u{001B}[0m Refusing path outside Workspace.\n")
                return
            }
            emit("Injecting \(dylibURL.lastPathComponent) -> \(ipaURL.lastPathComponent)...\n")
            if let out = await service.injectDylibIntoIPA(
                ipaURL: ipaURL,
                dylibURL: dylibURL,
                workspaceRoot: parent.workspace.rootURL,
                options: XtoolInjectionOptions(),
                runner: parent.runner
            ) {
                parent.workspace.reloadTree()
                emit("\u{001B}[32m[xtool inject]\u{001B}[0m Packaged at packages/\(out.lastPathComponent)\n")
            } else {
                emit("\u{001B}[31m[xtool inject]\u{001B}[0m \(service.buildStatusText)\n")
            }

        case "status":
            let info = service.inspectWorkspace(parent.workspace.rootURL)
            emit("xtool.yml: \(info.hasXtoolYML ? "YES" : "NO") | Package.swift: \(info.hasPackageSwift ? "YES" : "NO")\n")
            emit("Product  : \(info.productName.isEmpty ? "(unset)" : info.productName)\n")
            emit("BundleID : \(info.bundleID.isEmpty ? "(unset)" : info.bundleID)\n")

        case "build", "dev", "ds", "install":
            let root = parent.workspace.rootURL
            guard await parent.workspace.saveAllTabsAsync(), parent.workspace.rootURL == root else { return }
            let ws = parent.workspace
            if !parent.sshService.isConnected && service.buildMode == .privateSSHVPS {
                service.buildMode = .offlineGitHubActions
            }
            service.startBuild(
                workspaceRoot: ws.rootURL,
                sshService: parent.sshService,
                runner: parent.runner,
                onWorkspaceChanged: { ws.reloadTree() }
            )
            emit("\u{001B}[36m[xtool \(sub)]\u{001B}[0m Dispatched in mode '\(service.buildMode.rawValue)'. Check Output / xtool Studio for logs.\n")

        default:
            emit("""
            3012 xtool Integration CLI:
              xtool new <Name> [bundleID] [--widget | --modmenu]   Create SwiftUI / Widget / Host project
              xtool sync                                           Sync Package.swift <-> xtool.yml
              xtool inject <App.ipa> <Mod.dylib>                   Patch 64-bit Mach-O & export IPA
              xtool status                                         Inspect xtool.yml & Package.swift
              xtool build | dev                                    Build via SSH VPS or export Actions .zip
            \n
            """)
        }
    }
}
