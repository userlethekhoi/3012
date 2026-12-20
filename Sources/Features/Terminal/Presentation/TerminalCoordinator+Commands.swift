import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

import WorkspaceKit

extension SwiftTermTerminalContainer.Coordinator {
    // MARK: - Full Workstation Command Execution Engine
    @MainActor
    func executeSingleCommand(
        _ raw: String,
        in tv: TerminalView,
        emit: @escaping @MainActor (String) -> Void
    ) async {
        if let existingCWD = localCWD, !isAllowedLocalPath(existingCWD, allowRoot: true) {
            localCWD = parent.workspace.rootURL
        }
        let cwd = localCWD ?? parent.workspace.rootURL
        let runInBackground = raw.hasSuffix("&") && !raw.hasSuffix("&&")
        let cleanedRaw = runInBackground ? String(raw.dropLast()).trimmingCharacters(in: .whitespaces) : raw
        let tokens = TerminalCommandParser.tokenizeArgs(cleanedRaw)
        guard let firstToken = tokens.first else { return }

        let cmd = firstToken.lowercased()
        if ["touch", "new-item", "rm", "del", "erase", "rmdir", "rd", "remove-item",
            "cp", "copy", "xcopy", "mv", "move", "ren", "rename"].contains(cmd) {
            let manager = parent.workspace
            guard await manager.awaitBaseline(manager.projectEpoch), parent.workspace === manager else { return }
        }
        let args = Array(tokens.dropFirst())
        let rawArgString: String = {
            guard let range = cleanedRaw.range(of: firstToken) else { return "" }
            return String(cleanedRaw[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }()
        let fm = FileManager.default

        switch cmd {
        case "help", "/?", "man":
            let unixStatus = LocalUnixTerminalEngine.isRuntimeAvailable ? "ACTIVE (61 POSIX commands + sh)" : "Fallback"
            emit("""
            \u{001B}[1;36m3012 Local Unix Terminal v4.0 — Real POSIX ios_system + IDE CLI\u{001B}[0m
            \u{001B}[32mUnix Engine:\u{001B}[0m \(unixStatus)

            \u{001B}[1;32mReal Unix Shell & Pipelines (ios_system):\u{001B}[0m
              sh -c '<script>'        Full POSIX shell (pipes |, loops, subshells, 2>&1)
              ls / cp / mv / rm / mkdir / rmdir / touch / chmod / du / stat / ln / readlink
              cat / head / tail / wc / grep / egrep / sed / awk / diff / sort / uniq / tr / ed
              find / xargs / tee / tar / gzip / gunzip / md5 / cksum / curl / pbcopy / pbpaste
              unix                    List all registered POSIX commands
              which <cmd>             Check whether a command runs in ios_system or 3012 builtin
              builtin <cmd>           Force a command through the 3012 built-in handler

            \u{001B}[1;36mMounted External Folders (Files.app / iCloud / USB-C — Security-Scoped):\u{001B}[0m
              mount [alias]           Pick & mount an external folder (e.g. @Downloads)
              mounts                  List Workspace and all mounted folders
              unmount <alias>         Release and unmount a mounted folder
              cd @<alias>             Jump into a mounted folder (also usable in ls/grep/cp/tar)

            \u{001B}[1;35mAI Coding CLI (Full Read/Write Workspace Access):\u{001B}[0m
              claude "<prompt>"       Run Claude Code CLI directly on project files
              opencode "<prompt>"     Run OpenCode CLI directly on project files
              claude / opencode       Enter interactive AI CLI mode (REPL)
              claude auth <API_KEY>   Save key to iOS Keychain (or use 'models', 'model <id>')

            \u{001B}[1;32mOpen & Edit Files in 3012 IDE:\u{001B}[0m
              code <file>             Open (or create & open) file in 3012 Code Editor
              open / notepad <file>   Aliases for 'code <file>' (code . refreshes tree)
              files / realpath        Show iOS Files.app path and mounted folder paths

            \u{001B}[1;33mCompilers, xtool, Git, Archive, Network & Local JS Daemons:\u{001B}[0m
              gcc / g++ / clang / swift / python / node / run <file>
              xtool [new|sync|inject|build|dev|help]  iOS SwiftPM builder & .dylib injector
              npm [init|start|run]    Manage package.json & run scripts locally
              git [status|init|add|commit|log|diff|branch|clone <url>]
              zip <out.zip> <src>     | unzip <file.zip> [dest]
              wget / ping <host> | ipconfig | systeminfo | env | export | unset | ssh
              bot new [token] | bg <file> | ps / tasklist | logs <pid> | kill / taskkill <pid> | keepalive [on|off]
            \n
            """)

        case "unix":
            let cmds = unixEngine.registeredCommands()
            let state = LocalUnixTerminalEngine.isRuntimeAvailable ? "\u{001B}[1;32mACTIVE\u{001B}[0m" : "\u{001B}[33mUNAVAILABLE (non-iOS build)\u{001B}[0m"
            emit("\u{001B}[1;36m[LOCAL UNIX ENGINE — ios_system v3.0.6]\u{001B}[0m Status: \(state) (\(cmds.count) commands)\n")
            emit("Frameworks: ios_system, files, shell, text, tar, awk, curl_ios (BSD-3-Clause)\n")
            emit("Commands:\n  " + cmds.joined(separator: "  ") + "\n")
            emit("Tip: Pipes (|), globs (*), redirects (>, >>, 2>&1), and sh scripts run natively.\n")

        case "which":
            guard let target = args.first?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty else {
                emit("usage: which <command>\n")
                return
            }
            let lower = target.lowercased()
            let inUnix = LocalUnixShellCore.bundledUnixCommands.contains(lower)
            let inIDE = LocalUnixShellCore.ideBuiltinCommands.contains(lower)
            if inUnix && !inIDE {
                emit("\(target): ios_system POSIX binary (/usr/bin/\(lower))\n")
            } else if inUnix && inIDE {
                emit("\(target): 3012 synced builtin + ios_system POSIX binary\n")
            } else if inIDE {
                emit("\(target): 3012 IDE builtin\n")
            } else {
                emit("\u{001B}[31m\(target): not found\u{001B}[0m\n")
            }

        case "mount":
            let customAlias = args.first(where: { !$0.hasPrefix("-") })
            emit("\u{001B}[36m[MOUNT]\u{001B}[0m Opening Files.app folder picker...\n")
            if let mounted = await mountedFolderStore.presentFolderPickerAndMount(customAlias: customAlias) {
                syncLocalUnixEnvironment()
                emit("\u{001B}[1;32m[MOUNTED]\u{001B}[0m @\(mounted.alias) -> \(mounted.lastKnownPath)\n")
                emit("Use: cd @\(mounted.alias)  |  ls -la @\(mounted.alias)  |  unmount @\(mounted.alias)\n")
            } else {
                emit("\u{001B}[33m[MOUNT]\u{001B}[0m Cancelled or could not create security-scoped bookmark.\n")
            }

        case "mounts":
            emit("\u{001B}[1;36m[MOUNTED FOLDERS]\u{001B}[0m\n")
            emit("  ~ (Workspace)  -> \(parent.workspace.rootURL.path)\n")
            if mountedFolderStore.records.isEmpty {
                emit("  (no external folders mounted — run 'mount' to attach a Files.app / iCloud / USB folder)\n")
            } else {
                for rec in mountedFolderStore.records {
                    let activePath = mountedFolderStore.resolvedURL(for: rec.id)?.path ?? rec.lastKnownPath
                    emit("  \u{001B}[1;32m@\(rec.alias)\u{001B}[0m  -> \(activePath)\n")
                }
            }

        case "unmount", "umount":
            guard let target = args.first else {
                emit("usage: unmount <@alias>\n")
                return
            }
            if let removed = mountedFolderStore.unmount(aliasOrPath: target) {
                if let existing = localCWD, !isAllowedLocalPath(existing, allowRoot: true) {
                    localCWD = parent.workspace.rootURL
                }
                syncLocalUnixEnvironment()
                emit("\u{001B}[33m[UNMOUNTED]\u{001B}[0m @\(removed.alias) (\(removed.displayName))\n")
            } else {
                emit("\u{001B}[31munmount: no mounted folder matching '\(target)'\u{001B}[0m\n")
            }

        // MARK: AI Coding CLI
        case "claude", "opencode", "ai", "agent":
            let cliLabel = (cmd == "ai" || cmd == "agent") ? "claude" : cmd
            if rawArgString.isEmpty {
                activeREPL = cliLabel
                emit("\u{001B}[1;35m[\(cliLabel.uppercased()) INTERACTIVE CLI]\u{001B}[0m Full Workspace Read/Write ready at \(workspaceRelativeLabel(cwd)).\n")
                emit("Type any coding task, 'models', 'auth <API_KEY>', or 'exit' to return.\n")
            } else {
                await parent.aiService.runTerminalAgentCLI(
                    cliName: cliLabel,
                    rawArgs: rawArgString,
                    cwd: cwd,
                    workspace: parent.workspace,
                    lastConsoleOutput: parent.runner.consoleOutput,
                    onPrint: emit
                )
            }

        // MARK: Open in Editor
        case "code", "open", "edit", "notepad", "nano", "vim":
            let targetName = args.first ?? "."
            if targetName == "." {
                parent.workspace.reloadTree()
                guard await parent.workspace.waitForTree() else { return }
                let count = parent.workspace.flattenFiles(in: parent.workspace.fileTree).count
                emit("\u{001B}[32m[WORKSPACE]\u{001B}[0m Refreshed Workspace (\(count) files). Path: On My iPhone > 3012 > Workspace\n")
                return
            }
            let targetURL = resolvePath(targetName, cwd: cwd)
            guard isAllowedLocalPath(targetURL, allowRoot: false) else {
                emit("\u{001B}[31m\(cmd): refusing path outside Workspace or mounted folders '\(targetName)'\u{001B}[0m\n")
                return
            }
            if !fm.fileExists(atPath: targetURL.path) {
                try? fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let starter = CodeLanguage.detect(from: targetURL).starterTemplate
                try? starter.write(to: targetURL, atomically: true, encoding: .utf8)
                emit("\u{001B}[36m[NEW]\u{001B}[0m Created \(workspaceRelativeLabel(targetURL))\n")
            }
            if isWithinWorkspace(targetURL, allowRoot: true) {
                parent.workspace.reloadTree()
            }
            parent.workspace.openFile(at: targetURL)
            emit("\u{001B}[1;32m[OPENED]\u{001B}[0m \(workspaceRelativeLabel(targetURL)) in 3012 Code Editor.\n")

        // MARK: Screen & Directory Info
        case "clear", "cls":
            tv.feed(text: "\u{001B}[2J\u{001B}[H")

        case "pwd":
            emit(cwd.path + "\n")

        case "files", "realpath":
            let rel = parent.workspace.relativePath(for: cwd)
            let label = (WorkspaceManager.canonicalPath(cwd) == WorkspaceManager.canonicalPath(parent.workspace.rootURL)) ? "" : "/\(rel)"
            emit("Files.app : On My iPhone > 3012 > Workspace\(label)\n")
            emit("Sandbox   : \(cwd.path)\n")
            emit("Rights    : Read / Write / Create / Delete / Execute JS & Bots (Full App Container)\n")

        case "dir":
            let targetDir = args.first.map { resolvePath($0, cwd: cwd) } ?? cwd
            guard isAllowedLocalPath(targetDir, allowRoot: true) else {
                emit("\u{001B}[31mdir: refusing path outside Workspace or mounted folders\u{001B}[0m\n")
                return
            }
            let items = (try? fm.contentsOfDirectory(
                at: targetDir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: []
            )) ?? []
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd  HH:mm"
            emit(" Directory of On My iPhone\\3012\\\(workspaceRelativeLabel(targetDir))\n\n")
            var fileCount = 0
            var dirCount = 0
            var totalBytes = 0
            for u in items.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
                let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? false
                let size = vals?.fileSize ?? 0
                let dateStr = vals?.contentModificationDate.map { fmt.string(from: $0) } ?? "2026-11-13  00:00"
                if isDir {
                    dirCount += 1
                    emit("\(dateStr)    <DIR>          \(u.lastPathComponent)\n")
                } else {
                    fileCount += 1
                    totalBytes += size
                    let sizeCol = "\(size)".padding(toLength: 14, withPad: " ", startingAt: 0)
                    emit("\(dateStr)    \(sizeCol) \(u.lastPathComponent)\n")
                }
            }
            emit("               \(fileCount) File(s)    \(totalBytes) bytes\n")
            emit("               \(dirCount) Dir(s)\n")

        case "ls":
            let showHidden = args.contains(where: { $0.contains("a") })
            let longList = args.contains(where: { $0.contains("l") })
            let pathArg = args.first(where: { !$0.hasPrefix("-") })
            let dir = pathArg.map { resolvePath($0, cwd: cwd) } ?? cwd
            guard isWithinWorkspace(dir, allowRoot: true) else {
                emit("\u{001B}[31mls: refusing path outside Workspace\u{001B}[0m\n")
                return
            }
            let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: opts)) ?? []
            let sorted = urls.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() })
            if longList {
                for u in sorted {
                    let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    let isDir = vals?.isDirectory ?? false
                    let perm = isDir ? "drwxr-xr-x" : "-rw-r--r--"
                    let sz = "\(vals?.fileSize ?? 0)".padding(toLength: 8, withPad: " ", startingAt: 0)
                    let displayName = isDir ? "\u{001B}[1;34m\(u.lastPathComponent)/\u{001B}[0m" : u.lastPathComponent
                    emit("\(perm)  \(sz)  \(displayName)\n")
                }
            } else {
                for u in sorted {
                    let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir {
                        emit("\u{001B}[1;34m\(u.lastPathComponent)/\u{001B}[0m  ")
                    } else {
                        emit("\(u.lastPathComponent)  ")
                    }
                }
                emit("\n")
            }

        case "tree":
            let targetDir = args.first.map { resolvePath($0, cwd: cwd) } ?? cwd
            guard isAllowedLocalPath(targetDir, allowRoot: true) else {
                emit("\u{001B}[31mtree: refusing path outside Workspace or mounted folders\u{001B}[0m\n")
                return
            }
            emit("\(targetDir.lastPathComponent)/\n")
            emit(renderDirectoryTree(at: targetDir, prefix: ""))

        case "cd", "chdir", "set-location":
            if rawArgString.isEmpty && cmd == "cd" {
                emit(cwd.path + "\n")
                return
            }
            let targetArg = rawArgString.isEmpty ? "~" : TerminalCommandParser.stripQuotes(rawArgString)
            if targetArg == "~" || targetArg == "/" || targetArg == "\\" {
                localCWD = parent.workspace.rootURL
                syncLocalUnixEnvironment()
            } else {
                let next = resolvePath(targetArg, cwd: cwd)
                guard isAllowedLocalPath(next, allowRoot: true) else {
                    emit("\u{001B}[31mcd: refusing path outside Workspace or mounted folders '\(targetArg)' (use 'mount' to add a Files.app folder)\u{001B}[0m\n")
                    return
                }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: next.path, isDirectory: &isDir), isDir.boolValue {
                    localCWD = next
                    syncLocalUnixEnvironment()
                } else {
                    emit("\u{001B}[31mcd: no such directory: \(targetArg)\u{001B}[0m\n")
                }
            }

        case "cat", "type", "get-content":
            guard let first = args.first else { emit("usage: \(cmd) <file>\n"); return }
            let target = resolvePath(first, cwd: cwd)
            guard isWithinWorkspace(target, allowRoot: false) else {
                emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(first)'\u{001B}[0m\n")
                return
            }
            switch TerminalFileStore.readBoundedUTF8File(at: target) {
            case .text(let content):
                emit(content + (content.hasSuffix("\n") ? "" : "\n"))
            case .tooLarge(let bytes):
                emit("\u{001B}[31m\(cmd): '\(first)' exceeds 2 MiB read limit (\(bytes) bytes)\u{001B}[0m\n")
            case .unreadable:
                emit("\u{001B}[31m\(cmd): \(first): No such readable UTF-8 file\u{001B}[0m\n")
            }

        case "head", "tail":
            var lineLimit = 15
            var fileArg: String?
            for a in args {
                if a.hasPrefix("-n"), let n = Int(a.dropFirst(2)) { lineLimit = max(1, n) }
                else if a.hasPrefix("-"), let n = Int(a.dropFirst(1)) { lineLimit = max(1, n) }
                else { fileArg = a }
            }
            guard let f = fileArg else { emit("usage: \(cmd) [-n15] <file>\n"); return }
            let target = resolvePath(f, cwd: cwd)
            guard isWithinWorkspace(target, allowRoot: false) else {
                emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(f)'\u{001B}[0m\n")
                return
            }
            switch TerminalFileStore.readBoundedUTF8File(at: target) {
            case .text(let content):
                let lines = content.components(separatedBy: .newlines)
                let slice = (cmd == "head") ? Array(lines.prefix(lineLimit)) : Array(lines.suffix(lineLimit))
                emit(slice.joined(separator: "\n") + "\n")
            case .tooLarge(let bytes):
                emit("\u{001B}[31m\(cmd): '\(f)' exceeds 2 MiB read limit (\(bytes) bytes)\u{001B}[0m\n")
            case .unreadable:
                emit("\u{001B}[31m\(cmd): \(f): No such readable UTF-8 file\u{001B}[0m\n")
            }

        case "wc":
            guard let first = args.first else { emit("usage: wc <file>\n"); return }
            let target = resolvePath(first, cwd: cwd)
            guard isWithinWorkspace(target, allowRoot: false) else {
                emit("\u{001B}[31mwc: refusing path outside Workspace '\(first)'\u{001B}[0m\n")
                return
            }
            switch TerminalFileStore.readBoundedUTF8File(at: target) {
            case .text(let content):
                let lines = content.components(separatedBy: .newlines).count
                let words = content.split(whereSeparator: { $0.isWhitespace }).count
                let bytes = content.utf8.count
                emit("  \(lines)  \(words)  \(bytes) \(first)\n")
            case .tooLarge(let bytes):
                emit("\u{001B}[31mwc: '\(first)' exceeds 2 MiB read limit (\(bytes) bytes)\u{001B}[0m\n")
            case .unreadable:
                emit("\u{001B}[31mwc: \(first): No such readable UTF-8 file\u{001B}[0m\n")
            }

        case "stat", "attrib":
            guard let first = args.first else { emit("usage: \(cmd) <path>\n"); return }
            let target = resolvePath(first, cwd: cwd)
            guard isWithinWorkspace(target, allowRoot: true) else {
                emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(first)'\u{001B}[0m\n")
                return
            }
            guard fm.fileExists(atPath: target.path) else {
                emit("\u{001B}[31m\(cmd): cannot stat '\(first)': No such file or directory\u{001B}[0m\n")
                return
            }
            let attrs = try? fm.attributesOfItem(atPath: target.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let mod = (attrs?[.modificationDate] as? Date).map { "\($0)" } ?? "-"
            emit("  File: \(target.lastPathComponent)\n  Path: \(target.path)\n  Size: \(size) bytes\n  Mod : \(mod)\n  Perm: Read/Write (3012 Sandbox Full Access)\n")

        case "mkdir", "md":
            guard !args.isEmpty else { emit("usage: \(cmd) <dir>\n"); return }
            for d in args where !d.hasPrefix("-") {
                let target = resolvePath(d, cwd: cwd)
                guard isWithinWorkspace(target, allowRoot: false) else {
                    emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(d)'\u{001B}[0m\n")
                    continue
                }
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            }
            parent.workspace.reloadTree()

        case "touch", "new-item":
            guard !args.isEmpty else { emit("usage: \(cmd) <file>\n"); return }
            for f in args where !f.hasPrefix("-") {
                let target = resolvePath(f, cwd: cwd)
                guard isWithinWorkspace(target, allowRoot: false),
                      !TerminalFileStore.isSymbolicLinkPath(target.path) else {
                    emit("\u{001B}[31m\(cmd): refusing path outside Workspace or symlink '\(f)'\u{001B}[0m\n")
                    continue
                }
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: target.path) {
                    try? "".write(to: target, atomically: true, encoding: .utf8)
                }
            }
            parent.workspace.reloadTree()
            parent.workspace.reloadOpenTabsFromDisk()

        case "rm", "del", "erase", "rmdir", "rd", "remove-item":
            let paths = args.filter { !$0.hasPrefix("-") && !($0.hasPrefix("/") && $0.count <= 3) }
            guard !paths.isEmpty else { emit("usage: \(cmd) <target>\n"); return }
            for p in paths {
                let trimmedP = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedP == "." || trimmedP == ".." || trimmedP == "/" || trimmedP == "~" {
                    emit("\u{001B}[31m\(cmd): refusing to remove protected path '\(p)'\u{001B}[0m\n")
                    continue
                }
                let target = resolvePath(trimmedP, cwd: cwd)
                guard isWithinWorkspace(target, allowRoot: false) else {
                    emit("\u{001B}[31m\(cmd): refusing to remove path outside Workspace '\(p)'\u{001B}[0m\n")
                    continue
                }
                if fm.fileExists(atPath: target.path) {
                    if !parent.workspace.deleteItem(at: target) {
                        emit("\u{001B}[31m\(cmd): failed to remove '\(p)'\u{001B}[0m\n")
                    }
                } else {
                    emit("\u{001B}[31m\(cmd): cannot remove '\(p)': No such file or directory\u{001B}[0m\n")
                }
            }
            parent.workspace.reloadOpenTabsFromDisk()

        case "cp", "copy", "xcopy", "mv", "move", "ren", "rename":
            let paths = args.filter { !$0.hasPrefix("-") && !($0.hasPrefix("/") && $0.count <= 3) }
            guard paths.count >= 2 else { emit("usage: \(cmd) <source> <dest>\n"); return }
            let src = resolvePath(paths[0], cwd: cwd)
            var dst = resolvePath(paths[1], cwd: cwd)
            let isCopy = (cmd == "cp" || cmd == "copy" || cmd == "xcopy")
            let initialSameParent = WorkspaceManager.canonicalPath(src.deletingLastPathComponent())
                == WorkspaceManager.canonicalPath(dst.deletingLastPathComponent())
            let initialCaseOnlyAlias = !isCopy
                && initialSameParent
                && src.lastPathComponent != dst.lastPathComponent
                && src.lastPathComponent.lowercased() == dst.lastPathComponent.lowercased()
                && TerminalFileStore.isSameFilesystemItem(src.path, dst.path)
            if !initialCaseOnlyAlias,
               !TerminalFileStore.isSymbolicLinkPath(dst.path),
               TerminalFileStore.isDirectoryPathNoFollow(dst.path) {
                dst = dst.appendingPathComponent(src.lastPathComponent)
            }
            guard isWithinWorkspace(src, allowRoot: false),
                  isWithinWorkspace(dst, allowRoot: false),
                  !TerminalFileStore.isSymbolicLinkPath(src.path),
                  !TerminalFileStore.isSymbolicLinkPath(dst.path),
                  !TerminalFileStore.isSymbolicLinkPath(dst.deletingLastPathComponent().path) else {
                emit("\u{001B}[31m\(cmd): refusing operation outside Workspace or across symbolic links\u{001B}[0m\n")
                return
            }
            guard fm.fileExists(atPath: src.path) else {
                emit("\u{001B}[31m\(cmd): cannot stat '\(paths[0])': No such file or directory\u{001B}[0m\n")
                return
            }
            let srcCanon = WorkspaceManager.canonicalPath(src)
            let dstCanon = WorkspaceManager.canonicalPath(dst)
            let sameParent = WorkspaceManager.canonicalPath(src.deletingLastPathComponent())
                == WorkspaceManager.canonicalPath(dst.deletingLastPathComponent())
            let dstExists = fm.fileExists(atPath: dst.path)
            let isCaseOnlyRename = !isCopy
                && sameParent
                && src.lastPathComponent != dst.lastPathComponent
                && src.lastPathComponent.lowercased() == dst.lastPathComponent.lowercased()
                && (!dstExists || TerminalFileStore.isSameFilesystemItem(src.path, dst.path))
            guard isCaseOnlyRename || srcCanon != dstCanon else {
                emit("\u{001B}[31m\(cmd): source and destination are identical\u{001B}[0m\n")
                return
            }
            let srcPrefix = srcCanon.hasSuffix("/") ? srcCanon : (srcCanon + "/")
            guard isCaseOnlyRename || !dstCanon.hasPrefix(srcPrefix) else {
                emit("\u{001B}[31m\(cmd): cannot copy or move a directory into itself\u{001B}[0m\n")
                return
            }
            if !isCopy {
                if sameParent && (isCaseOnlyRename || !dstExists) {
                    let renamed = parent.workspace.renameItem(at: src, to: dst.lastPathComponent)
                    if !renamed {
                        emit("\u{001B}[31m\(cmd): failed to rename '\(paths[0])' to '\(paths[1])'\u{001B}[0m\n")
                    }
                    return
                }
                let moveRoot = parent.workspace.rootURL
                guard await parent.workspace.saveAllTabsAsync(), parent.workspace.rootURL == moveRoot else {
                    emit("\u{001B}[31m\(cmd): failed to save open tabs before moving\u{001B}[0m\n")
                    return
                }
                let prevActiveID = parent.workspace.activeTabID
                let wasActiveMoved = parent.workspace.activeTab.map {
                    WorkspaceManager.canonicalPath($0.fileURL) == srcCanon
                } ?? false
                let hadOpenTabAtSrc = parent.workspace.openTabs.contains {
                    WorkspaceManager.canonicalPath($0.fileURL) == srcCanon
                }
                do {
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: dst.path) {
                        guard !TerminalFileStore.isSymbolicLinkPath(dst.path) else {
                            emit("\u{001B}[31m\(cmd): refusing to overwrite symbolic link\u{001B}[0m\n")
                            return
                        }
                        try fm.removeItem(at: dst)
                    }
                    try fm.moveItem(at: src, to: dst)
                    parent.workspace.reloadTree()
                    parent.workspace.reloadOpenTabsFromDisk()
                    parent.workspace.reloadTabFromDisk(at: dst)
                    if hadOpenTabAtSrc && !TerminalFileStore.isDirectoryPathNoFollow(dst.path) {
                        parent.workspace.openFile(at: dst)
                        if !wasActiveMoved,
                           let prevActiveID,
                           parent.workspace.openTabs.contains(where: { $0.id == prevActiveID }) {
                            parent.workspace.activeTabID = prevActiveID
                        }
                    }
                } catch {
                    emit("\u{001B}[31m\(cmd): \(error.localizedDescription)\u{001B}[0m\n")
                }
            } else {
                do {
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: dst.path) {
                        guard !TerminalFileStore.isSymbolicLinkPath(dst.path) else {
                            emit("\u{001B}[31m\(cmd): refusing to overwrite symbolic link\u{001B}[0m\n")
                            return
                        }
                        try fm.removeItem(at: dst)
                    }
                    try fm.copyItem(at: src, to: dst)
                    parent.workspace.reloadTree()
                    parent.workspace.reloadTabFromDisk(at: dst)
                    if TerminalFileStore.isDirectoryPathNoFollow(dst.path) {
                        parent.workspace.reloadOpenTabsFromDisk()
                    }
                } catch {
                    emit("\u{001B}[31m\(cmd): \(error.localizedDescription)\u{001B}[0m\n")
                }
            }

        case "grep", "findstr", "select-string":
            let clean = args.filter { !$0.hasPrefix("-") && !$0.hasPrefix("/") }
            guard let query = clean.first else { emit("usage: \(cmd) <query> [file]\n"); return }
            if clean.count >= 2 {
                let fileURL = resolvePath(clean[1], cwd: cwd)
                guard isWithinWorkspace(fileURL, allowRoot: false) else {
                    emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(clean[1])'\u{001B}[0m\n")
                    return
                }
                switch TerminalFileStore.readBoundedUTF8File(at: fileURL) {
                case .text(let content):
                    for (idx, line) in content.components(separatedBy: .newlines).enumerated() where line.localizedCaseInsensitiveContains(query) {
                        emit("\(clean[1]):\(idx + 1): \(line)\n")
                    }
                case .tooLarge(let bytes):
                    emit("\u{001B}[31m\(cmd): '\(clean[1])' exceeds 2 MiB read limit (\(bytes) bytes)\u{001B}[0m\n")
                case .unreadable:
                    emit("\u{001B}[31m\(cmd): \(clean[1]): No such readable UTF-8 file\u{001B}[0m\n")
                }
            } else {
                let results = await parent.workspace.searchFiles(query)
                for hit in results.prefix(30) {
                    emit("\u{001B}[36m\(parent.workspace.relativePath(for: hit.url)):\(hit.line)\u{001B}[0m: \(hit.preview)\n")
                }
            }

        case "find", "where", "which":
            guard let q = args.last(where: { !$0.hasPrefix("-") }) else { emit("usage: \(cmd) <name>\n"); return }
            let builtins = ["claude", "opencode", "code", "open", "dir", "ls", "cd", "cls", "clear", "git", "gh", "gcc", "g++", "clang", "python", "node", "swift", "npm", "zip", "unzip", "wget", "curl", "ping"]
            if (cmd == "which" || cmd == "where") && builtins.contains(q.lowercased()) {
                emit("/usr/local/bin/\(q.lowercased()) (3012 Workstation Built-in)\n")
            } else {
                guard await parent.workspace.waitForTree() else { return }
                let allFiles = parent.workspace.flattenFiles(in: parent.workspace.fileTree)
                let hits = allFiles.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(q) }
                for h in hits.prefix(30) {
                    emit("./\(parent.workspace.relativePath(for: h))\n")
                }
            }

        case "echo", "write-output":
            let expanded = rawArgString.replacingOccurrences(of: "$PATH", with: sessionEnv["PATH"] ?? "")
                .replacingOccurrences(of: "%CD%", with: cwd.path)
            emit(TerminalCommandParser.stripQuotes(expanded) + "\n")

        // MARK: Compilers & Runtimes (Foreground + Local Background Jobs)
        case "bg", "node", "js":
            let targetName = args.first ?? ""
            guard !targetName.isEmpty else { emit("usage: \(cmd) <file.js> [&] | \(cmd) -e \"<code>\"\n"); return }
            if (cmd == "node" || cmd == "js") && (targetName == "-e" || targetName == "--eval") {
                let inlineCode = args.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !inlineCode.isEmpty else {
                    emit("\u{001B}[31m\(cmd): missing JavaScript expression after \(targetName)\u{001B}[0m\n")
                    return
                }
                let job = parent.daemonService.startInlineCommand(name: "inline.js", jsCode: inlineCode, workspaceRoot: parent.workspace.rootURL)
                emit("\u{001B}[1;32m[DAEMON]\u{001B}[0m Inline JS started as PID \(job.pid)\n")
                return
            }
            let fileURL = resolvePath(targetName, cwd: cwd)
            if !isWithinWorkspace(fileURL, allowRoot: false) {
                emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(targetName)'\u{001B}[0m\n")
                return
            }
            guard fm.fileExists(atPath: fileURL.path) else {
                emit("\u{001B}[31m\(cmd): cannot find file '\(targetName)'\u{001B}[0m\n")
                return
            }
            let jsContent: String
            switch TerminalFileStore.readBoundedUTF8File(at: fileURL) {
            case .text(let content):
                jsContent = content
            case .tooLarge(let bytes):
                emit("\u{001B}[31m\(cmd): '\(targetName)' exceeds 2 MiB read limit (\(bytes) bytes)\u{001B}[0m\n")
                return
            case .unreadable:
                emit("\u{001B}[31m\(cmd): cannot read UTF-8 JavaScript file '\(targetName)'\u{001B}[0m\n")
                return
            }
            if runInBackground || cmd == "bg" {
                let job = parent.daemonService.startJob(fileURL: fileURL, workspaceRoot: parent.workspace.rootURL)
                emit("\u{001B}[1;32m[DAEMON]\u{001B}[0m PID \(job.pid) started on-device (\(job.name)); iOS may suspend background execution. Use VPS Agent for durable jobs.\n")
            } else if jsContent.contains("TelegramBot") || jsContent.contains("setInterval(") || jsContent.contains("startPolling") {
                let job = parent.daemonService.startJob(fileURL: fileURL, workspaceRoot: parent.workspace.rootURL)
                emit("\u{001B}[1;32m[DAEMON]\u{001B}[0m Long-running JS/Bot PID \(job.pid) started on-device; use VPS Agent for durable background jobs.\n")
            } else {
                await parent.runner.runCode(code: jsContent, language: .javascript, fileName: fileURL.lastPathComponent, sshService: parent.sshService, projectRoot: parent.workspace.rootURL, entryPath: parent.workspace.relativePath(for: fileURL))
                emit(parent.runner.consoleOutput.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n")
            }

        case "python", "python3", "py", "gcc", "g++", "clang", "swift", "go", "rustc", "javac", "php", "ruby", "lua", "run":
            if ["python", "python3", "py"].contains(cmd), args.first == "-m" || args.first == "-c" {
                emit("[Runtime Error] Local terminal routes Python files to a runner; it is not an installed CPython shell. Use the SSH terminal for python -m/-c/pip, or put the code in a .py file and Run it.\n")
                return
            }
            if args.contains("--version") || args.contains("-v") || args.contains("-V") {
                emit("\(cmd) (3012 Zero-Config Toolchain + On-Device Sandbox Runtime)\n")
                return
            }
            guard let fileArg = args.first(where: { !$0.hasPrefix("-") && !$0.hasSuffix(".out") && !$0.hasSuffix(".exe") }) else {
                emit("usage: \(cmd) <source_file>\n")
                return
            }
            let fileURL = resolvePath(fileArg, cwd: cwd)
            guard isWithinWorkspace(fileURL, allowRoot: false) else {
                emit("\u{001B}[31m\(cmd): refusing path outside Workspace '\(fileArg)'\u{001B}[0m\n")
                return
            }
            let content: String
            switch TerminalFileStore.readBoundedUTF8File(at: fileURL) {
            case .text(let loaded):
                content = loaded
            case .tooLarge(let bytes):
                emit("\u{001B}[31m\(cmd): '\(fileArg)' exceeds 2 MiB read limit (\(bytes) bytes)\u{001B}[0m\n")
                return
            case .unreadable:
                emit("\u{001B}[31m\(cmd): cannot open '\(fileArg)': No such readable UTF-8 file\u{001B}[0m\n")
                return
            }
            let isPython = (cmd == "python" || cmd == "python3" || cmd == "py")
            if isPython && runInBackground {
                emit("[Runtime Error] Python background jobs require a real Python runtime on VPS. Use Project Agent with an approved command; on-device JavaScriptCore cannot execute Python.\n")
                return
            }
            let lang: CodeLanguage = {
                switch cmd {
                case "gcc": return .c
                case "g++": return .cpp
                case "clang": return fileURL.pathExtension.lowercased() == "c" ? .c : .cpp
                case "swift": return .swift
                case "go": return .go
                case "rustc": return .rust
                case "javac": return .java
                case "php": return .php
                case "ruby": return .ruby
                case "lua": return .lua
                case "python", "python3", "py": return .python
                default: return CodeLanguage.detect(from: fileURL, contentSample: content)
                }
            }()
            emit("\u{001B}[36m[EXEC]\u{001B}[0m Compiling & running \(fileURL.lastPathComponent) (\(lang.rawValue))...\n")
            await parent.runner.runCode(code: content, language: lang, fileName: fileURL.lastPathComponent, sshService: parent.sshService, projectRoot: parent.workspace.rootURL, entryPath: parent.workspace.relativePath(for: fileURL))
            emit(parent.runner.consoleOutput.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n")

        case "npm":
            let sub = args.first?.lowercased() ?? ""
            if sub == "init" {
                let pkgURL = cwd.appendingPathComponent("package.json")
                guard isWithinWorkspace(pkgURL, allowRoot: false),
                      !TerminalFileStore.isSymbolicLinkPath(pkgURL.path) else {
                    emit("\u{001B}[31mnpm init: refusing to write outside Workspace or symlink\u{001B}[0m\n")
                    return
                }
                let pkgObject: [String: Any] = [
                    "name": cwd.lastPathComponent.lowercased(),
                    "version": "1.0.0",
                    "main": "app.js",
                    "scripts": [
                        "start": "node app.js"
                    ]
                ]
                do {
                    let data = try JSONSerialization.data(
                        withJSONObject: pkgObject,
                        options: [.prettyPrinted, .sortedKeys]
                    )
                    try data.write(to: pkgURL, options: .atomic)
                    parent.workspace.reloadTree()
                    parent.workspace.reloadTabFromDisk(at: pkgURL)
                    emit("Wrote \(parent.workspace.relativePath(for: pkgURL))\n")
                } catch {
                    emit("\u{001B}[31mnpm init: \(error.localizedDescription)\u{001B}[0m\n")
                }
            } else if sub == "start" || sub == "run" {
                let pkgURL = cwd.appendingPathComponent("package.json")
                guard isWithinWorkspace(pkgURL, allowRoot: false) else {
                    emit("\u{001B}[31mnpm \(sub): refusing path outside Workspace\u{001B}[0m\n")
                    return
                }
                var targetScript = "app.js"
                if let data = TerminalFileStore.readBoundedData(at: pkgURL),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let scripts = json["scripts"] as? [String: String],
                       let scriptName = (sub == "start") ? "start" : args.dropFirst().first,
                       let cmdLine = scripts[scriptName] {
                        let fileToken = cmdLine.split(separator: " ").last.map(String.init) ?? targetScript
                        targetScript = fileToken
                    } else if let mainField = json["main"] as? String {
                        targetScript = mainField
                    }
                }
                let fileURL = resolvePath(targetScript, cwd: cwd)
                guard isWithinWorkspace(fileURL, allowRoot: false) else {
                    emit("\u{001B}[31mnpm ERR!\u{001B}[0m Refusing entry script outside Workspace: \(targetScript)\n")
                    return
                }
                if fm.fileExists(atPath: fileURL.path) {
                    let job = parent.daemonService.startJob(fileURL: fileURL, workspaceRoot: parent.workspace.rootURL)
                    emit("\u{001B}[1;32m[NPM]\u{001B}[0m Launched \(targetScript) as PID \(job.pid) on-device.\n")
                } else {
                    emit("\u{001B}[31mnpm ERR!\u{001B}[0m Missing entry script: \(targetScript)\n")
                }
            } else {
                emit("3012 npm compatibility wrapper v1.0 — try 'npm init -y', 'npm start', or 'npm run <script>'\n")
            }

        // MARK: Git CLI
        case "git":
            await handleGitCommand(args: args, cwd: cwd, emit: emit)

        // MARK: GitHub CLI (gh)
        case "gh":
            await handleGitHubCLICommand(args: args, cwd: cwd, emit: emit)

        // MARK: Zip & Unzip
        case "zip":
            guard args.count >= 2 else { emit("usage: zip <archive.zip> <file_or_folder>\n"); return }
            let archiveName = args[0].hasSuffix(".zip") ? args[0] : "\(args[0]).zip"
            let zipURL = resolvePath(archiveName, cwd: cwd)
            let sourceURL = resolvePath(args[1], cwd: cwd)
            let workspaceRoot = parent.workspace.rootURL
            guard isWithinWorkspace(zipURL, allowRoot: false),
                  isWithinWorkspace(sourceURL, allowRoot: true),
                  !TerminalFileStore.isSymbolicLinkPath(zipURL.path),
                  !TerminalFileStore.isSymbolicLinkPath(sourceURL.path) else {
                emit("\u{001B}[31mzip: refusing path outside Workspace or symbolic link\u{001B}[0m\n")
                return
            }
            do {
                let summary = try await Task.detached(priority: .userInitiated) { () throws -> TerminalFileStore.StagedZipSummary in
                    try TerminalFileStore.stageAndZipSafely(
                        sourceURL: sourceURL,
                        targetZipURL: zipURL,
                        workspaceRoot: workspaceRoot
                    )
                }.value
                guard !Task.isCancelled,
                      parent.workspace.rootURL.standardizedFileURL == workspaceRoot.standardizedFileURL else {
                    return
                }
                parent.workspace.reloadTree()
                if summary.skippedSensitive > 0 || summary.skippedSymlinks > 0 {
                    emit("\u{001B}[33m[ZIP]\u{001B}[0m Excluded \(summary.skippedSensitive) sensitive file(s) and \(summary.skippedSymlinks) symlink(s).\n")
                }
                emit("\u{001B}[32m[ZIP]\u{001B}[0m Created \(zipURL.lastPathComponent) (\(summary.copiedFiles) file(s))\n")
            } catch {
                emit("\u{001B}[31mzip error:\u{001B}[0m \(error.localizedDescription)\n")
            }

        case "unzip":
            guard let zipArg = args.first else { emit("usage: unzip <archive.zip> [dest_folder]\n"); return }
            let zipURL = resolvePath(zipArg, cwd: cwd)
            let destURL = args.count >= 2 ? resolvePath(args[1], cwd: cwd) : cwd
            let workspaceRoot = parent.workspace.rootURL
            guard isWithinWorkspace(zipURL, allowRoot: false),
                  isWithinWorkspace(destURL, allowRoot: true),
                  !TerminalFileStore.isSymbolicLinkPath(zipURL.path),
                  !TerminalFileStore.isSymbolicLinkPath(destURL.path) else {
                emit("\u{001B}[31munzip: refusing path outside Workspace or symbolic link\u{001B}[0m\n")
                return
            }
            do {
                try await Task.detached(priority: .userInitiated) { () throws -> Void in
                    try SafeZipExtractor.extract(
                        from: zipURL,
                        to: destURL,
                        maxEntries: 5_000,
                        maxTotalUncompressedBytes: 250 * 1024 * 1024,
                        maxSingleFileBytes: 50 * 1024 * 1024
                    )
                }.value
                guard !Task.isCancelled,
                      parent.workspace.rootURL.standardizedFileURL == workspaceRoot.standardizedFileURL else {
                    return
                }
                parent.workspace.reloadTree()
                parent.workspace.reloadOpenTabsFromDisk()
                emit("\u{001B}[32m[UNZIP]\u{001B}[0m Extracted \(zipURL.lastPathComponent) into \(workspaceRelativeLabel(destURL))\n")
            } catch {
                emit("\u{001B}[31munzip error:\u{001B}[0m \(error.localizedDescription)\n")
            }

        // MARK: Bot Daemon Commands
        case "bot":
            let subCmd = args.first?.lowercased() ?? ""
            if subCmd == "new" {
                let token = args.count > 1 ? args[1] : ""
                let botURL = parent.daemonService.scaffoldTelegramBot(botToken: token, in: parent.workspace, startImmediately: true)
                let keepStatus = parent.daemonService.isKeepAliveActive ? "ON" : "OFF (run 'keepalive on' to enable)"
                emit("\u{001B}[1;32m[BOT]\u{001B}[0m Created & launched \(botURL.lastPathComponent) on-device (Keep-Alive: \(keepStatus)).\n")
            } else {
                emit("usage: bot new [TELEGRAM_BOT_TOKEN]\n")
            }

        case "ps", "jobs", "tasklist", "get-process":
            let jobs = parent.daemonService.jobs
            if jobs.isEmpty {
                emit("No background jobs running on device.\n")
            } else {
                emit("PID    STATE     UPTIME     SCRIPT\n")
                for job in jobs {
                    let pidCol = "\(job.pid)".padding(toLength: 6, withPad: " ", startingAt: 0)
                    let stCol = (job.isRunning ? "RUNNING" : "STOPPED").padding(toLength: 9, withPad: " ", startingAt: 0)
                    let upCol = job.uptimeFormatted.padding(toLength: 9, withPad: " ", startingAt: 0)
                    emit("\(pidCol) \(stCol) \(upCol)  \(job.scriptPath)\n")
                }
            }

        case "logs":
            guard let pidStr = args.first, let pid = Int(pidStr) else {
                emit("usage: logs <pid>\n"); return
            }
            if let job = parent.daemonService.jobs.first(where: { $0.pid == pid }) {
                let recent = job.logs.suffix(40)
                emit(recent.isEmpty ? "(no logs)\n" : recent.joined(separator: "\n") + "\n")
            } else {
                emit("\u{001B}[31mlogs: unknown PID \(pid)\u{001B}[0m\n")
            }

        case "kill", "taskkill", "stop-process":
            let cleanTarget = args.last(where: { !$0.hasPrefix("-") && !$0.hasPrefix("/") }) ?? ""
            if cleanTarget.lowercased() == "all" {
                parent.daemonService.stopAllJobs()
                emit("Stopped all on-device background jobs.\n")
            } else if let pid = Int(cleanTarget) {
                parent.daemonService.stopJob(pid: pid)
                emit("Stopped PID \(pid).\n")
            } else {
                emit("usage: \(cmd) <pid|all>\n")
            }

        case "keepalive":
            let toggleArg = args.first?.lowercased() ?? ""
            switch toggleArg {
            case "on", "1", "true": parent.daemonService.keepTerminalAliveInBackground = true
            case "off", "0", "false": parent.daemonService.keepTerminalAliveInBackground = false
            default: break
            }
            let st = parent.daemonService.isKeepAliveActive ? "ACTIVE (best-effort iOS audio session)" : "OFF"
            emit("On-Device Keep-Alive: \(st) | Battery: \(parent.daemonService.batteryPercentage)%\n")

        // MARK: Network & System Info
        case "wget", "curl":
            let saveToFile = (cmd == "wget") || args.contains("-O") || args.contains("-o") || args.contains("--output")
            var explicitOutName: String? = nil
            var outNameArgIndex: Int? = nil
            if let oIdx = args.firstIndex(where: { $0 == "-o" || $0 == "--output" }), oIdx + 1 < args.count {
                explicitOutName = args[oIdx + 1]
                outNameArgIndex = oIdx + 1
            } else if let oIdx = args.firstIndex(of: "-O"), oIdx + 1 < args.count {
                let candidate = args[oIdx + 1]
                if !candidate.hasPrefix("-") && !candidate.contains("://") {
                    explicitOutName = candidate
                    outNameArgIndex = oIdx + 1
                }
            }
            let urlArg: String = {
                if let explicit = args.first(where: { $0.contains("://") }) {
                    return explicit
                }
                for (idx, token) in args.enumerated().reversed() {
                    if idx == outNameArgIndex || token.hasPrefix("-") { continue }
                    return token
                }
                return ""
            }()
            guard !urlArg.isEmpty else { emit("usage: \(cmd) <https://...>\n"); return }
            let fullURL = urlArg.contains("://") ? urlArg : "https://\(urlArg)"
            guard let url = URL(string: fullURL),
                  TerminalHTTPClient.isAllowedTerminalHTTPURL(fullURL) else {
                emit("\u{001B}[31m\(cmd): blocked or invalid URL '\(urlArg)' (only public https URLs allowed)\u{001B}[0m\n")
                return
            }

            if saveToFile {
                let rawLast = url.lastPathComponent
                let fallbackName = (rawLast.isEmpty || rawLast == "/" || rawLast == "." || rawLast == "..") ? "downloaded.txt" : rawLast
                let outName = explicitOutName ?? fallbackName
                let destURL = resolvePath(outName, cwd: cwd)
                let workspaceRoot = parent.workspace.rootURL
                guard isWithinWorkspace(destURL, allowRoot: false),
                      !TerminalFileStore.isSymbolicLinkPath(destURL.path) else {
                    emit("\u{001B}[31m\(cmd): refusing to write outside Workspace or symlink '\(outName)'\u{001B}[0m\n")
                    return
                }
                emit("Downloading \(fullURL) -> \(outName)...\n")
                do {
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 30
                    let (data, _) = try await TerminalHTTPClient.streamBoundedDownload(for: req, maxBytes: 10 * 1024 * 1024)
                    guard !Task.isCancelled,
                          parent.workspace.rootURL.standardizedFileURL == workspaceRoot.standardizedFileURL else {
                        return
                    }
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: destURL, options: .atomic)
                    parent.workspace.reloadTree()
                    parent.workspace.reloadTabFromDisk(at: destURL)
                    emit("\u{001B}[32m[SAVED]\u{001B}[0m \(outName) (\(data.count) bytes)\n")
                } catch {
                    emit("\u{001B}[31m\(cmd): \(error.localizedDescription)\u{001B}[0m\n")
                }
            } else {
                emit("Fetching \(fullURL)...\n")
                do {
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 30
                    let (data, resp) = try await TerminalHTTPClient.streamBoundedDownload(for: req, maxBytes: 1_048_576)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                    let body = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
                    emit("HTTP \(code) (\(data.count) bytes)\n\(body.prefix(4000))\n")
                } catch {
                    emit("\u{001B}[31m\(cmd): \(error.localizedDescription)\u{001B}[0m\n")
                }
            }

        case "ping":
            guard let hostArg = args.last(where: { !$0.hasPrefix("-") }) else { emit("usage: ping <host_or_url>\n"); return }
            let targetURLStr = hostArg.contains("://") ? hostArg : "https://\(hostArg)"
            guard let url = URL(string: targetURLStr),
                  TerminalHTTPClient.isAllowedTerminalHTTPURL(targetURLStr) else {
                emit("\u{001B}[31mping: blocked or invalid target '\(hostArg)' (only public https hosts allowed)\u{001B}[0m\n")
                return
            }
            emit("Pinging \(hostArg) via HTTPS probe (4 packets)...\n")
            for seq in 1...4 {
                if Task.isCancelled { break }
                var req = URLRequest(url: url, timeoutInterval: 6)
                req.httpMethod = "HEAD"
                let t0 = Date()
                do {
                    let (_, resp) = try await TerminalHTTPClient.streamBoundedDownload(for: req, maxBytes: 4096)
                    if let finalURL = resp.url?.absoluteString, !TerminalHTTPClient.isAllowedTerminalHTTPURL(finalURL) {
                        emit("Blocked redirect (seq=\(seq)): non-public target\n")
                        continue
                    }
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                    emit("Reply from \(hostArg): seq=\(seq) status=\(code) time=\(ms)ms\n")
                } catch {
                    if Task.isCancelled { break }
                    emit("Request timed out (seq=\(seq)): \(error.localizedDescription)\n")
                }
            }

        case "ipconfig", "ifconfig":
            let net = parent.daemonService.networkOnline ? "Connected" : "Offline"
            let ssh = parent.sshService.isConnected ? (parent.sshService.connectedProfile?.host ?? "Connected") : "Disconnected"
            emit("""
            3012 Network Adapter Status:
              Internet / Wi-Fi / 5G : \(net)
              Local Live Server     : http://127.0.0.1:5500 (loopback)
              Remote SSH PTY        : \(ssh)
              Background Keep-Alive : \(parent.daemonService.isKeepAliveActive ? "ACTIVE (best-effort)" : "OFF")
            \n
            """)

        case "systeminfo", "uname", "ver":
            let sysVer = UIDevice.current.systemVersion
            let model = UIDevice.current.model
            let unixRuntimeDesc = LocalUnixTerminalEngine.isRuntimeAvailable
                ? "ios_system v3.0.6 POSIX (61 commands + sh, BSD-3-Clause)"
                : "3012 Builtin Fallback Shell"
            emit("""
            Host OS      : iOS \(sysVer) (\(model) • Non-Jailbreak Secure Container)
            Shell Engine : 3012 Local Unix Terminal v4.0
            Unix Runtime : \(unixRuntimeDesc)
            Workspace    : On My iPhone > 3012 > Workspace
            Sandbox Path : \(parent.workspace.rootURL.path)
            Mounts       : \(mountedFolderStore.records.count) mounted external folder(s)
            Battery      : \(parent.daemonService.batteryPercentage)% (\(parent.daemonService.isCharging ? "Charging" : "Battery"))
            Active Jobs  : \(parent.daemonService.runningJobsCount) running
            \n
            """)

        case "whoami", "hostname":
            emit(cmd == "whoami" ? "3012-mobile-dev (Full Workspace Rights)\n" : "iphone-3012.local\n")

        case "date", "time":
            emit("\(Date())\n")

        case "uptime":
            emit("Keep-Alive: \(parent.daemonService.isKeepAliveActive ? "ON" : "OFF") | Running daemons: \(parent.daemonService.runningJobsCount)\n")

        case "set", "env", "export":
            if rawArgString.isEmpty {
                for (k, v) in sessionEnv.sorted(by: { $0.key < $1.key }) {
                    emit("\(k)=\(v)\n")
                }
            } else if rawArgString.contains("=") {
                let kv = rawArgString.split(separator: "=", maxSplits: 1).map(String.init)
                let key = kv[0].trimmingCharacters(in: .whitespaces)
                let val = TerminalCommandParser.stripQuotes(kv.count > 1 ? kv[1] : "")
                sessionEnv[key] = val
                syncLocalUnixEnvironment()
                emit("Set \(key)=\(val)\n")
            } else {
                let key = rawArgString.trimmingCharacters(in: .whitespaces)
                emit("\(key)=\(sessionEnv[key] ?? "")\n")
            }

        case "unset":
            let key = rawArgString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { emit("usage: unset <KEY>\n"); return }
            sessionEnv.removeValue(forKey: key)
            unixEngine.unsetEnvironmentVariable(key)
            syncLocalUnixEnvironment()
            emit("Unset \(key)\n")

        case "ssh":
            let sub = args.first?.lowercased() ?? ""
            if sub == "disconnect" || sub == "off" {
                await parent.sshService.disconnect()
                emit("\u{001B}[33m[SSH] Disconnected.\u{001B}[0m\n")
            } else if !sub.isEmpty,
                      let matched = parent.sshService.savedProfiles.first(where: {
                          $0.host.caseInsensitiveCompare(args[0]) == .orderedSame
                          || $0.label.caseInsensitiveCompare(args[0]) == .orderedSame
                          || "\($0.username)@\($0.host)".caseInsensitiveCompare(args[0]) == .orderedSame
                      }) {
                emit("\u{001B}[36m[SSH]\u{001B}[0m Connecting to \(matched.username)@\(matched.host):\(matched.port)...\n")
                await parent.sshService.connect(to: matched)
                parent.sshService.refreshActiveMountedStatus(for: parent.workspace.rootURL)
            } else {
                emit("\u{001B}[36m[SSH]\u{001B}[0m Usage: ssh <host_or_label> | ssh disconnect\n")
                emit("Opening Linux VPS SSH connector...\n")
                parent.onOpenSSHQuickSheet?()
            }

        case "make":
            emit("\u{001B}[33m[make]\u{001B}[0m Local iOS sandbox shell does not run Linux make directly.\n")
            emit("Attach a Linux VPS via SSH to run `make` directly on your server without re-uploading zips.\n")
            parent.onOpenSSHQuickSheet?()

        case "xtool":
            await handleXtoolCommand(args: args, cwd: cwd, emit: emit)

        default:
            parent.runner.executeLocalShellCommand(raw, workspaceRoot: cwd) { [weak self] in
                self?.parent.workspace.reloadTree()
                self?.parent.workspace.reloadOpenTabsFromDisk()
            }
            if let last = parent.runner.shellHistory.last {
                emit(last + "\n")
            }
        }
    }
}
