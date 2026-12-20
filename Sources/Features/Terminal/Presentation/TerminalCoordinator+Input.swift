import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

extension SwiftTermTerminalContainer.Coordinator {
    // MARK: - Local Interactive Line Discipline
    @MainActor
    func handleLocalShellBytes(_ bytes: [UInt8], in tv: TerminalView) {
        if unixEngine.isRunningCommand {
            handleRunningUnixCommandBytes(bytes, in: tv)
            return
        }
        for b in bytes {
            if isCollectingEscape {
                escapeBuffer.append(b)
                if escapeBuffer.count == 2 {
                    if b == 0x5B || b == 0x4F { // CSI '[' or SS3 'O'
                        continue
                    }
                    // Alt+key or standalone ESC sequence
                    isCollectingEscape = false
                    escapeBuffer.removeAll()
                    continue
                }
                let second = escapeBuffer[1]
                if second == 0x5B {
                    // CSI sequence ends at 0x40...0x7E
                    if (b >= 0x40 && b <= 0x7E) || escapeBuffer.count >= 24 {
                        let seq = escapeBuffer
                        isCollectingEscape = false
                        escapeBuffer.removeAll()
                        if seq == [0x1B, 0x5B, 0x41] { // Up arrow
                            guard !commandHistory.isEmpty else { continue }
                            historyCursor = max(0, historyCursor - 1)
                            replaceCurrentInput(with: commandHistory[historyCursor], in: tv)
                        } else if seq == [0x1B, 0x5B, 0x42] { // Down arrow
                            guard !commandHistory.isEmpty else { continue }
                            historyCursor = min(commandHistory.count, historyCursor + 1)
                            let nextCmd = historyCursor < commandHistory.count ? commandHistory[historyCursor] : ""
                            replaceCurrentInput(with: nextCmd, in: tv)
                        }
                    }
                    continue
                } else if second == 0x4F {
                    let seq = escapeBuffer
                    isCollectingEscape = false
                    escapeBuffer.removeAll()
                    if seq == [0x1B, 0x4F, 0x41] {
                        guard !commandHistory.isEmpty else { continue }
                        historyCursor = max(0, historyCursor - 1)
                        replaceCurrentInput(with: commandHistory[historyCursor], in: tv)
                    } else if seq == [0x1B, 0x4F, 0x42] {
                        guard !commandHistory.isEmpty else { continue }
                        historyCursor = min(commandHistory.count, historyCursor + 1)
                        let nextCmd = historyCursor < commandHistory.count ? commandHistory[historyCursor] : ""
                        replaceCurrentInput(with: nextCmd, in: tv)
                    }
                    continue
                }
            }

            if b == 0x1B { // ESC
                lastWasCR = false
                utf8Accumulator.removeAll()
                isCollectingEscape = true
                escapeBuffer = [0x1B]
                continue
            }
            if b == 0x03 { // Ctrl+C
                lastWasCR = false
                utf8Accumulator.removeAll()
                localLineBuffer = ""
                interactiveStdinBuffer = ""
                pendingCommands.removeAll()
                drainRunID &+= 1
                unixEngine.interruptRunningCommand()
                activeCommandTask?.cancel()
                activeCommandTask = nil
                isExecutingAsyncCommand = false
                isDrainingCommands = false
                if let repl = activeREPL {
                    activeREPL = nil
                    tv.feed(text: "^C\r\nLeft \(repl) interactive CLI.\r\n")
                } else {
                    tv.feed(text: "^C\r\n")
                }
                printLocalPrompt()
                continue
            }
            if b == 0x04 { // Ctrl+D
                lastWasCR = false
                if let repl = activeREPL {
                    activeREPL = nil
                    localLineBuffer = ""
                    tv.feed(text: "\r\nExited \(repl) REPL.\r\n")
                    printLocalPrompt()
                }
                continue
            }
            if b == 0x0C { // Ctrl+L
                lastWasCR = false
                tv.feed(text: "\u{001B}[2J\u{001B}[H")
                printLocalPrompt()
                tv.feed(text: localLineBuffer)
                continue
            }
            if b == 0x09 { // Tab completion
                lastWasCR = false
                handleTabCompletion(in: tv)
                continue
            }

            if b == 13 || b == 10 { // Enter (\r or \n; coalesce \r\n)
                if b == 10 && lastWasCR {
                    lastWasCR = false
                    continue
                }
                lastWasCR = (b == 13)
                utf8Accumulator.removeAll()
                tv.feed(text: "\r\n")
                let cmd = localLineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                localLineBuffer = ""
                guard !cmd.isEmpty else {
                    if !isDrainingCommands && pendingCommands.isEmpty {
                        printLocalPrompt()
                    }
                    continue
                }
                commandHistory.append(cmd)
                historyCursor = commandHistory.count
                enqueueLocalCommand(cmd, in: tv)
            } else if b == 127 || b == 8 { // Backspace
                lastWasCR = false
                utf8Accumulator.removeAll()
                if !localLineBuffer.isEmpty {
                    localLineBuffer.removeLast()
                    tv.feed(text: "\u{08} \u{08}")
                }
            } else if b >= 32 {
                lastWasCR = false
                if b < 0x80 && utf8Accumulator.isEmpty {
                    let ch = String(UnicodeScalar(b))
                    localLineBuffer.append(ch)
                    tv.feed(text: ch)
                } else {
                    utf8Accumulator.append(b)
                    if let decoded = String(bytes: utf8Accumulator, encoding: .utf8) {
                        utf8Accumulator.removeAll()
                        localLineBuffer.append(decoded)
                        tv.feed(text: decoded)
                    } else if utf8Accumulator.count >= 4 {
                        utf8Accumulator.removeAll()
                    }
                }
            }
        }
    }

    @MainActor
    private func enqueueLocalCommand(_ cmd: String, in tv: TerminalView) {
        pendingCommands.append(cmd)
        guard !isDrainingCommands else { return }
        drainRunID &+= 1
        let myRunID = drainRunID
        isDrainingCommands = true
        isExecutingAsyncCommand = true

        activeCommandTask = Task { @MainActor [weak self, weak tv] () -> Void in
            guard let self, let tv else { return }
            defer {
                if self.drainRunID == myRunID {
                    self.isDrainingCommands = false
                    self.isExecutingAsyncCommand = false
                    self.activeCommandTask = nil
                    self.printLocalPrompt()
                }
            }
            while !Task.isCancelled && self.drainRunID == myRunID && !self.pendingCommands.isEmpty {
                let nextCmd = self.pendingCommands.removeFirst()
                await self.dispatchEnteredLine(nextCmd, in: tv)
            }
        }
    }

    private func replaceCurrentInput(with replacement: String, in tv: TerminalView) {
        let erase = String(repeating: "\u{08} \u{08}", count: localLineBuffer.count)
        tv.feed(text: erase + replacement)
        localLineBuffer = replacement
    }

    @MainActor
    private func handleRunningUnixCommandBytes(_ bytes: [UInt8], in tv: TerminalView) {
        for b in bytes {
            if b == 0x03 { // Ctrl+C -> SIGINT active ios_system command
                lastWasCR = false
                utf8Accumulator.removeAll()
                interactiveStdinBuffer = ""
                pendingCommands.removeAll()
                tv.feed(text: "^C\r\n")
                unixEngine.interruptRunningCommand()
                continue
            }
            if b == 0x04 { // Ctrl+D -> flush buffered line and send EOF
                lastWasCR = false
                utf8Accumulator.removeAll()
                if !interactiveStdinBuffer.isEmpty {
                    let payload = Array(interactiveStdinBuffer.utf8)
                    interactiveStdinBuffer = ""
                    unixEngine.sendStdin(payload)
                }
                tv.feed(text: "^D\r\n")
                unixEngine.sendEOF()
                continue
            }
            if b == 13 || b == 10 { // Enter
                if b == 10 && lastWasCR {
                    lastWasCR = false
                    continue
                }
                lastWasCR = (b == 13)
                utf8Accumulator.removeAll()
                tv.feed(text: "\r\n")
                let line = interactiveStdinBuffer + "\n"
                interactiveStdinBuffer = ""
                unixEngine.sendStdin(Array(line.utf8))
            } else if b == 127 || b == 8 { // Backspace
                lastWasCR = false
                utf8Accumulator.removeAll()
                if !interactiveStdinBuffer.isEmpty {
                    interactiveStdinBuffer.removeLast()
                    tv.feed(text: "\u{08} \u{08}")
                }
            } else if b >= 32 {
                lastWasCR = false
                if b < 0x80 && utf8Accumulator.isEmpty {
                    let ch = String(UnicodeScalar(b))
                    interactiveStdinBuffer.append(ch)
                    tv.feed(text: ch)
                } else {
                    utf8Accumulator.append(b)
                    if let decoded = String(bytes: utf8Accumulator, encoding: .utf8) {
                        utf8Accumulator.removeAll()
                        interactiveStdinBuffer.append(decoded)
                        tv.feed(text: decoded)
                    } else if utf8Accumulator.count >= 4 {
                        utf8Accumulator.removeAll()
                    }
                }
            }
        }
    }

    @MainActor
    private func handleTabCompletion(in tv: TerminalView) {
        if let existingCWD = localCWD, !isAllowedLocalPath(existingCWD, allowRoot: true) {
            localCWD = parent.workspace.rootURL
        }
        let cwd = localCWD ?? parent.workspace.rootURL
        let parts = localLineBuffer.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let token = parts.last ?? ""

        var candidates: [String] = []
        if token.hasPrefix("@") {
            let prefix = String(token.dropFirst()).lowercased()
            for mount in mountedFolderStore.records {
                if prefix.isEmpty || mount.alias.lowercased().hasPrefix(prefix) {
                    candidates.append("@\(mount.alias)")
                }
            }
        } else if parts.count <= 1 {
            candidates.append(contentsOf: LocalUnixShellCore.completionCommands.filter {
                token.isEmpty || $0.lowercased().hasPrefix(token.lowercased())
            })
        }

        let items: [URL]
        if !token.hasPrefix("@") && isAllowedLocalPath(cwd, allowRoot: true) {
            items = (try? FileManager.default.contentsOfDirectory(at: cwd, includingPropertiesForKeys: nil, options: [])) ?? []
        } else {
            items = []
        }
        for u in items {
            let name = u.lastPathComponent
            if token.isEmpty || name.lowercased().hasPrefix(token.lowercased()) {
                candidates.append(name)
            }
        }

        guard let match = candidates.first else { return }
        let suffix = String(match.dropFirst(token.count))
        if !suffix.isEmpty {
            localLineBuffer.append(suffix)
            tv.feed(text: suffix)
        }
    }
}
