import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

import WorkspaceKit

extension SwiftTermTerminalContainer.Coordinator {
    // MARK: - Command Chaining (&&, ;) & Output Redirection (>, >>) + Native POSIX Shell Routing
    @MainActor
    func dispatchEnteredLine(_ rawLine: String, in tv: TerminalView) async {
        if let existingCWD = localCWD, !isAllowedLocalPath(existingCWD, allowRoot: true) {
            localCWD = parent.workspace.rootURL
        }
        let cwd = localCWD ?? parent.workspace.rootURL

        if let repl = activeREPL {
            let low = rawLine.lowercased()
            if low == "exit" || low == "quit" || low == "/exit" || low == "/quit" {
                activeREPL = nil
                tv.feed(text: "Left \(repl) interactive mode.\r\n")
                return
            }
            await parent.aiService.runTerminalAgentCLI(
                cliName: repl,
                rawArgs: rawLine,
                cwd: cwd,
                workspace: parent.workspace,
                lastConsoleOutput: parent.runner.consoleOutput
            ) { [weak tv] chunk in
                tv?.feed(text: chunk.replacingOccurrences(of: "\n", with: "\r\n"))
            }
            return
        }

        let route = LocalUnixShellCore.route(line: rawLine)
        let effectiveBuiltinLine: String
        switch route {
        case .unixDirect(let unixCmd) where LocalUnixTerminalEngine.isRuntimeAvailable:
            await runLocalUnixCommand(unixCmd, asPOSIXShellScript: false, in: tv)
            return
        case .unixShellScript(let script) where LocalUnixTerminalEngine.isRuntimeAvailable:
            await runLocalUnixCommand(script, asPOSIXShellScript: true, in: tv)
            return
        case .unixDirect(let fallbackLine), .unixShellScript(let fallbackLine), .builtin(let fallbackLine):
            effectiveBuiltinLine = fallbackLine
        }

        let segments = TerminalCommandParser.splitChainedCommands(effectiveBuiltinLine)
        for seg in segments {
            let (coreCommand, redirTarget, appendMode) = TerminalCommandParser.extractRedirection(seg)
            let cleanSeg = coreCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanSeg.isEmpty else { continue }

            // If a chained builtin line contains a Unix segment (e.g. `cd src && ls -la`),
            // route that Unix segment directly to ios_system when available.
            if redirTarget == nil && LocalUnixTerminalEngine.isRuntimeAvailable {
                switch LocalUnixShellCore.route(line: cleanSeg) {
                case .unixDirect(let unixCmd):
                    await runLocalUnixCommand(unixCmd, asPOSIXShellScript: false, in: tv)
                    continue
                case .unixShellScript(let script):
                    await runLocalUnixCommand(script, asPOSIXShellScript: true, in: tv)
                    continue
                case .builtin:
                    break
                }
            }

            var captured = ""
            await executeSingleCommand(cleanSeg, in: tv) { [weak tv] text in
                if redirTarget != nil {
                    captured += text
                } else {
                    tv?.feed(text: text.replacingOccurrences(of: "\n", with: "\r\n"))
                }
            }

            if let targetName = redirTarget {
                let activeCWD = localCWD ?? parent.workspace.rootURL
                let destURL = resolvePath(targetName, cwd: activeCWD)
                guard isAllowedLocalPath(destURL, allowRoot: false),
                      !TerminalFileStore.isSymbolicLinkPath(destURL.path) else {
                    tv.feed(text: "\u{001B}[31mredirect: refusing to write outside allowed directories or symlink '\(targetName)'\u{001B}[0m\r\n")
                    continue
                }
                let plainText = TerminalCommandParser.stripANSIEscapes(captured).replacingOccurrences(of: "\r\n", with: "\n")
                try? FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if appendMode && FileManager.default.fileExists(atPath: destURL.path) {
                    switch TerminalFileStore.readBoundedUTF8File(at: destURL) {
                    case .text(let existing):
                        try? (existing + plainText).write(to: destURL, atomically: true, encoding: .utf8)
                    case .tooLarge:
                        tv.feed(text: "\u{001B}[31mredirect: '\(targetName)' exceeds 2 MiB limit\u{001B}[0m\r\n")
                        continue
                    case .unreadable:
                        tv.feed(text: "\u{001B}[31mredirect: cannot append to unreadable file '\(targetName)'\u{001B}[0m\r\n")
                        continue
                    }
                } else {
                    try? plainText.write(to: destURL, atomically: true, encoding: .utf8)
                }
                if isWithinWorkspace(destURL, allowRoot: true) {
                    parent.workspace.reloadTree()
                    parent.workspace.reloadTabFromDisk(at: destURL)
                }
            }
        }
    }

    @MainActor
    func runLocalUnixCommand(
        _ rawCommand: String,
        asPOSIXShellScript: Bool,
        in tv: TerminalView
    ) async {
        let cwd = localCWD ?? parent.workspace.rootURL
        let mayMutate = LocalUnixShellCore.mayMutateFilesystem(rawCommand)
        if mayMutate && isWithinWorkspace(cwd, allowRoot: true) {
            let manager = parent.workspace
            guard await manager.awaitBaseline(manager.projectEpoch), parent.workspace === manager else { return }
        }

        let expandedCommand = LocalUnixShellCore.expandMountedAliases(
            in: rawCommand,
            mounts: mountedFolderStore.records,
            resolvedPaths: mountedFolderStore.resolvedURLMap()
        )
        let allowedPaths = mountedFolderStore.allowedRootPaths(workspaceRoot: parent.workspace.rootURL)
        interactiveStdinBuffer = ""

        let result = await unixEngine.execute(
            command: expandedCommand,
            asPOSIXShellScript: asPOSIXShellScript,
            workspaceRoot: parent.workspace.rootURL,
            cwd: cwd,
            allowedPaths: allowedPaths,
            env: sessionEnv
        ) { chunk in
            let normalized = chunk.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r\n")
            DispatchQueue.main.async { [weak tv] in
                tv?.feed(text: normalized)
            }
        }

        // Barrier ensures all FIFO-queued output chunks reach SwiftTerm before the next prompt renders.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                cont.resume()
            }
        }

        interactiveStdinBuffer = ""
        if let updated = result.updatedCWD, isAllowedLocalPath(updated, allowRoot: true) {
            localCWD = updated
        }
        if mayMutate {
            parent.workspace.reloadTree()
            parent.workspace.reloadOpenTabsFromDisk()
        }
    }
}
