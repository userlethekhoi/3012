import Foundation

extension CoreRegressionTests {
    static func testLocalUnixTerminalCoreRegressions() {
        // 1. Exact 61 bundled POSIX commands matching commandDictionary.plist
        precondition(LocalUnixShellCore.bundledUnixCommands.count == 61)
        for cmd in ["sh", "ls", "grep", "sed", "awk", "find", "xargs", "tar", "gzip", "curl", "diff", "sort", "uniq", "wc", "cat", "head", "tail", "chmod", "du", "stat", "tee", "pbcopy", "pbpaste"] {
            precondition(LocalUnixShellCore.bundledUnixCommands.contains(cmd), "Missing expected unix command: \(cmd)")
        }

        // 2. Direct Unix commands route to ios_system
        precondition(LocalUnixShellCore.route(line: "ls -la") == .unixDirect("ls -la"))
        precondition(LocalUnixShellCore.route(line: "grep -rn \"a|b\" src/") == .unixDirect("grep -rn \"a|b\" src/"))
        precondition(LocalUnixShellCore.route(line: "awk '{print $1}' data.txt") == .unixDirect("awk '{print $1}' data.txt"))
        precondition(LocalUnixShellCore.route(line: "curl -sS http://127.0.0.1:5500") == .unixDirect("curl -sS http://127.0.0.1:5500"))
        precondition(LocalUnixShellCore.route(line: "sh -c 'echo ok'") == .unixDirect("sh -c 'echo ok'"))

        // 3. Pipelines, globs, subshells, control flow, and env prefixes route to POSIX sh
        precondition(LocalUnixShellCore.route(line: "find . -name '*.swift' | xargs wc -l | sort -nr") == .unixShellScript("find . -name '*.swift' | xargs wc -l | sort -nr"))
        precondition(LocalUnixShellCore.route(line: "for f in *.txt; do echo \"$f\"; done") == .unixShellScript("for f in *.txt; do echo \"$f\"; done"))
        precondition(LocalUnixShellCore.route(line: "if [ -f a.txt ]; then cat a.txt; fi") == .unixShellScript("if [ -f a.txt ]; then cat a.txt; fi"))
        precondition(LocalUnixShellCore.route(line: "FOO=1 env") == .unixShellScript("FOO=1 env"))
        precondition(LocalUnixShellCore.route(line: "ls *.swift") == .unixShellScript("ls *.swift"))
        precondition(LocalUnixShellCore.route(line: "cat missing.txt 2>&1") == .unixShellScript("cat missing.txt 2>&1"))
        precondition(LocalUnixShellCore.route(line: "env | grep TERM") == .unixShellScript("env | grep TERM"))

        // 4. 3012 IDE builtins remain preserved
        precondition(LocalUnixShellCore.route(line: "claude \"explain a | b > c\"") == .builtin("claude \"explain a | b > c\""))
        precondition(LocalUnixShellCore.route(line: "opencode \"fix bug\"") == .builtin("opencode \"fix bug\""))
        precondition(LocalUnixShellCore.route(line: "code main.swift") == .builtin("code main.swift"))
        precondition(LocalUnixShellCore.route(line: "open main.swift") == .builtin("open main.swift"))
        precondition(LocalUnixShellCore.route(line: "git status && git log") == .builtin("git status && git log"))
        precondition(LocalUnixShellCore.route(line: "mount Downloads") == .builtin("mount Downloads"))
        precondition(LocalUnixShellCore.route(line: "mounts") == .builtin("mounts"))
        precondition(LocalUnixShellCore.route(line: "unmount @Downloads") == .builtin("unmount @Downloads"))
        precondition(LocalUnixShellCore.route(line: "cd @Downloads") == .builtin("cd @Downloads"))
        precondition(LocalUnixShellCore.route(line: "cd src && ls -la") == .builtin("cd src && ls -la"))
        precondition(LocalUnixShellCore.route(line: "dir") == .builtin("dir"))
        precondition(LocalUnixShellCore.route(line: "which grep") == .builtin("which grep"))

        // 5. Explicit escape hatches
        precondition(LocalUnixShellCore.route(line: "builtin ls -la") == .builtin("ls -la"))
        precondition(LocalUnixShellCore.route(line: "unix") == .builtin("unix"))
        precondition(LocalUnixShellCore.route(line: "unix ls -la") == .unixDirect("ls -la"))
        precondition(LocalUnixShellCore.route(line: "unix ls -la | wc -l") == .unixShellScript("ls -la | wc -l"))

        // 6. Filesystem mutation heuristic (quote-aware)
        precondition(!LocalUnixShellCore.mayMutateFilesystem("ls -la"))
        precondition(!LocalUnixShellCore.mayMutateFilesystem("grep 'foo > bar' README.md"))
        precondition(!LocalUnixShellCore.mayMutateFilesystem("cat Sources/App.swift"))
        precondition(LocalUnixShellCore.mayMutateFilesystem("ls -la > out.txt"))
        precondition(LocalUnixShellCore.mayMutateFilesystem("rm -rf tmp"))
        precondition(LocalUnixShellCore.mayMutateFilesystem("sed -i '' 's/a/b/g' app.js"))
        precondition(LocalUnixShellCore.mayMutateFilesystem("tar -xf archive.tar"))

        // 7. POSIX single-quoting & wrapper
        precondition(LocalUnixShellCore.shellSingleQuote("hello") == "'hello'")
        precondition(LocalUnixShellCore.shellSingleQuote("it's $HOME") == "'it'\\''s $HOME'")
        precondition(LocalUnixShellCore.wrapForPOSIXShell("echo 'hi'") == "sh -c 'echo '\\''hi'\\'''")

        // 8. Mount alias sanitization & expansion
        let a1 = LocalUnixShellCore.sanitizeMountAlias("My Downloads (iCloud)!", existingAliases: [])
        precondition(a1 == "My-Downloads-iCloud")
        let a2 = LocalUnixShellCore.sanitizeMountAlias("My Downloads (iCloud)!", existingAliases: [a1])
        precondition(a2 == "My-Downloads-iCloud-2")
        let a3 = LocalUnixShellCore.sanitizeMountAlias("   ///   ", existingAliases: [])
        precondition(a3 == "Folder")

        let mount = LocalMountedFolderRecord(
            id: "m1",
            alias: "Downloads",
            displayName: "Downloads",
            lastKnownPath: "/private/var/mobile/File Provider Storage/Downloads",
            bookmarkData: Data()
        )
        let resolvedRoot = LocalUnixShellCore.resolveMountedAlias("@Downloads", mounts: [mount])
        precondition(resolvedRoot?.path == "/private/var/mobile/File Provider Storage/Downloads")
        let resolvedSub = LocalUnixShellCore.resolveMountedAlias("@downloads/data/test.json", mounts: [mount])
        precondition(resolvedSub?.path == "/private/var/mobile/File Provider Storage/Downloads/data/test.json")

        let expanded = LocalUnixShellCore.expandMountedAliases(
            in: "ls -la @Downloads/sub && echo user@gmail.com '@Downloads'",
            mounts: [mount]
        )
        precondition(expanded == "ls -la '/private/var/mobile/File Provider Storage/Downloads/sub' && echo user@gmail.com '@Downloads'")

        // 9. Lexical path containment prevents sibling-prefix bypass
        precondition(LocalUnixShellCore.isPath("/tmp/work", insideRoot: "/tmp/work", allowRoot: true))
        precondition(!LocalUnixShellCore.isPath("/tmp/work", insideRoot: "/tmp/work", allowRoot: false))
        precondition(LocalUnixShellCore.isPath("/tmp/work/a/b.txt", insideRoot: "/tmp/work", allowRoot: false))
        precondition(!LocalUnixShellCore.isPath("/tmp/work2/a.txt", insideRoot: "/tmp/work", allowRoot: true))
        precondition(!LocalUnixShellCore.isPath("/tmp/work/../work2/a.txt", insideRoot: "/tmp/work", allowRoot: true))
    }
}
