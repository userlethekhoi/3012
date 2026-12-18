import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

import WorkspaceKit

extension SwiftTermTerminalContainer.Coordinator {
    // MARK: - Command Chaining (&&, ;) & Output Redirection (>, >>)
    @MainActor
    func dispatchEnteredLine(_ rawLine: String, in tv: TerminalView) async {
        if let existingCWD = localCWD, !isWithinWorkspace(existingCWD, allowRoot: true) {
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

        let segments = TerminalCommandParser.splitChainedCommands(rawLine)
        for seg in segments {
            let (coreCommand, redirTarget, appendMode) = TerminalCommandParser.extractRedirection(seg)
            let cleanSeg = coreCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanSeg.isEmpty else { continue }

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
                guard isWithinWorkspace(destURL, allowRoot: false),
                      !TerminalFileStore.isSymbolicLinkPath(destURL.path) else {
                    tv.feed(text: "\u{001B}[31mredirect: refusing to write outside Workspace or symlink '\(targetName)'\u{001B}[0m\r\n")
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
                parent.workspace.reloadTree()
                parent.workspace.reloadTabFromDisk(at: destURL)
            }
        }
    }
}
