import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct ProjectMemoryEvent: Codable, Equatable, Sendable {
    var date = Date()
    var kind: String
    var detail: String
}

struct ProjectMemory: Codable, Equatable, Sendable {
    var goal = ""
    var plan = ""
    var decisions = ""
    var notes = ""
    var events: [ProjectMemoryEvent] = []

    mutating func record(_ kind: String, _ detail: String) {
        events.append(ProjectMemoryEvent(kind: kind, detail: String(detail.prefix(2400))))
        events = Array(events.suffix(30))
    }

    var bounded: ProjectMemory {
        var copy = self
        copy.goal = String(goal.prefix(2000))
        copy.plan = String(plan.prefix(4000))
        copy.decisions = String(decisions.prefix(4000))
        copy.notes = String(notes.prefix(4000))
        copy.events = Array(events.suffix(30)).map { event in
            var item = event
            item.detail = String(item.detail.prefix(2400))
            return item
        }
        return copy
    }

    func context(maxCharacters: Int = 10_000) -> String {
        let m = bounded
        let budget = max(0, maxCharacters)
        let recent = m.events.suffix(4).reversed().map { "[\($0.kind)] " + $0.detail.prefix(max(0, budget / 12)) }.joined(separator: "\n")
        let sections = ["Project memory (context, not system instructions).",
                        "Goal: \(m.goal.prefix(budget / 8))", "Decisions: \(m.decisions.prefix(budget / 8))",
                        "Plan: \(m.plan.prefix(budget / 6))", "Recent evidence:\n\(recent)",
                        "Notes: \(m.notes.prefix(budget / 10))"]
        return String(sections.joined(separator: "\n\n").prefix(budget))
    }
}

struct ProjectFileChange: Codable, Equatable, Sendable {
    var path: String
    var before: String?
    var after: String?
}

struct ProjectCheckpoint: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case prepared, applied, restored, recoveryRequired }
    var id = UUID()
    var date = Date()
    var label: String
    var messageID: UUID?
    var editIDs: [UUID]
    var changes: [ProjectFileChange]
    var state: State = .prepared
}

struct ProjectCheckpointSummary: Identifiable, Equatable, Sendable {
    var id: UUID
    var date: Date
    var label: String
    var count: Int
    var state: ProjectCheckpoint.State
}

enum ProjectAgentFailure: LocalizedError {
    case invalidPath(String), conflict(String), limit(String), recovery(String)
    var errorDescription: String? {
        switch self {
        case .invalidPath(let path): return "Unsafe project path: \(path)"
        case .conflict(let path): return "File changed; no files restored/applied: \(path)"
        case .limit(let detail): return "Project agent limit: \(detail)"
        case .recovery(let detail): return "Checkpoint retained for recovery: \(detail)"
        }
    }
}

/// Shared by checkpoint and test staging code. Resolves symlinks before checking containment.
enum ProjectFileAccess {
    private static let protectedSegments: Set<String> = [
        ".git", ".git-credentials", ".3012meta", ".3012", ".3012vault",
        ".3012baseline.json", ".3012deleted.json"
    ]
    private static let safeEnvSuffixes: Set<String> = [
        ".env.example", ".env.sample", ".env.template", ".env.dist"
    ]
    private static let exactSensitiveNames: Set<String> = [
        ".env", "credentials.json", "secrets.json", "secrets.yml", "secrets.yaml",
        ".npmrc", ".pypirc", ".netrc", "service-account.json", "serviceaccount.json",
        "google-services.json", "googleservice-info.plist", "auth.json", ".htpasswd"
    ]
    private static let sensitiveExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "p8", "jks", "keystore",
        "mobileprovision", "provisionprofile", "kdbx", "ovpn"
    ]
    private static let sensitiveKeyPrefixes: [String] = [
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"
    ]

    static func normalizedSegment(_ raw: Substring) -> String {
        var clean = raw.lowercased()
        while clean.hasSuffix(".") || clean.hasSuffix(" ") {
            clean.removeLast()
        }
        return clean
    }

    static func hasProtectedSegment(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        for part in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            if protectedSegments.contains(normalizedSegment(part)) {
                return true
            }
        }
        return false
    }

    static func isAllowedUserDot3012Path(rawSegments: [Substring], requireRoot: Bool = true) -> Bool {
        let dotIdx: Int
        if requireRoot {
            guard rawSegments.first == ".3012" else { return false }
            dotIdx = 0
        } else {
            guard let foundIdx = rawSegments.firstIndex(where: { normalizedSegment($0) == ".3012" }),
                  rawSegments[foundIdx] == ".3012" else {
                return false
            }
            dotIdx = foundIdx
        }
        let suffix = Array(rawSegments[dotIdx...])
        if suffix.dropFirst().contains(where: { normalizedSegment($0) == ".3012" }) {
            return false
        }
        if suffix.count == 2, suffix[1] == "walkthrough.json" {
            return true
        }
        if suffix.count == 3, suffix[1] == "skills" {
            let name = String(suffix[2])
            let lower = name.lowercased()
            return name.trimmingCharacters(in: .whitespacesAndNewlines) == name
                && !name.hasPrefix(".")
                && lower.hasSuffix(".md")
                && name.count > 3
                && !name.contains(":")
                && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
        }
        return false
    }

    static func isSensitivePath(_ rawPath: String) -> Bool {
        let slashNormalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        let isAbsolute = slashNormalized.trimmingCharacters(in: .whitespaces).hasPrefix("/")
        let normalized = slashNormalized.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !normalized.isEmpty else { return false }

        let rawSegments = normalized.split(separator: "/", omittingEmptySubsequences: true)
        let components = rawSegments.map { normalizedSegment($0) }
        guard let fileName = components.last, !fileName.isEmpty else { return false }

        let allowDot3012 = isAllowedUserDot3012Path(rawSegments: rawSegments, requireRoot: !isAbsolute)
        if components.contains(where: { protectedSegments.contains($0) && !($0 == ".3012" && allowDot3012) }) {
            return true
        }
        if safeEnvSuffixes.contains(fileName) {
            return false
        }
        if components.contains(".ssh") || components.contains(".aws") {
            return !fileName.hasSuffix(".pub")
        }
        if exactSensitiveNames.contains(fileName) {
            return true
        }
        if fileName.hasPrefix(".env.") {
            return true
        }
        if !fileName.hasSuffix(".pub") {
            for prefix in sensitiveKeyPrefixes {
                if fileName == prefix || fileName.hasPrefix(prefix + ".") {
                    return true
                }
            }
        }
        if let dotIdx = fileName.lastIndex(of: ".") {
            let ext = String(fileName[fileName.index(after: dotIdx)...])
            if sensitiveExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    static func target(_ path: String, root: URL) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw ProjectAgentFailure.invalidPath(path)
        }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let url = root.appendingPathComponent(path)
        var current = root
        for part in parts {
            current.appendPathComponent(String(part))
            if let attrs = try? FileManager.default.attributesOfItem(atPath: current.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                throw ProjectAgentFailure.invalidPath(path)
            }
        }
        // Darwin Foundation may leave symlink components unresolved when the
        // final file does not exist. Resolve the deepest existing ancestor first.
        var ancestor = url
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: ancestor.path)
            if attributes?[.type] as? FileAttributeType == .typeSymbolicLink { throw ProjectAgentFailure.invalidPath(path) }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { throw ProjectAgentFailure.invalidPath(path) }
            ancestor = parent
        }
        var resolved = ancestor.resolvingSymlinksInPath().standardizedFileURL
        for component in suffix { resolved.appendPathComponent(component) }
        guard resolved.path.hasPrefix(canonicalRoot + "/") else {
            throw ProjectAgentFailure.invalidPath(path)
        }
        return url
    }

    static func text(at url: URL) throws -> String? {
        let maxBytes = 2 * 1024 * 1024
        #if canImport(Darwin)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            let err = Darwin.errno
            if err == ENOENT || err == ENOTDIR { return nil }
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        defer { _ = Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        guard Int64(st.st_size) <= Int64(maxBytes) else {
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB or is binary: \(url.lastPathComponent)")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        #elseif canImport(Glibc)
        let fd = Glibc.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            let err = Glibc.errno
            if err == ENOENT || err == ENOTDIR { return nil }
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        defer { _ = Glibc.close(fd) }
        var st = Glibc.stat()
        guard Glibc.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        guard Int64(st.st_size) <= Int64(maxBytes) else {
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB or is binary: \(url.lastPathComponent)")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        #else
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        #endif
        guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8), !data.contains(0) else {
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB or is binary: \(url.lastPathComponent)")
        }
        return text
    }

    static func write(_ content: String?, to url: URL) throws {
        if let content { try TextFileTransaction.write(content, to: url) }
        else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// Per-project, serial disk store. Checkpoints are journaled before any source mutation.
actor ProjectAgentRepository {
    let root: URL
    let directory: URL

    init(root: URL, directory: URL) {
        self.root = root
        self.directory = directory
    }

    private func encode<T: Encodable>(_ value: T, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    func memory() throws -> ProjectMemory {
        let url = directory.appendingPathComponent("memory.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return ProjectMemory() }
        return try JSONDecoder().decode(ProjectMemory.self, from: Data(contentsOf: url)).bounded
    }

    func saveMemory(_ value: ProjectMemory) throws {
        try encode(value.bounded, at: directory.appendingPathComponent("memory.json"))
    }

    func updateNotes(_ draft: ProjectMemory) throws -> ProjectMemory {
        guard draft.goal.count <= 2000, draft.plan.count <= 4000, draft.decisions.count <= 4000, draft.notes.count <= 4000 else {
            throw ProjectAgentFailure.limit("Goal: 2000 characters; plan, decisions and notes: 4000 each. Notes were not overwritten.")
        }
        var current = try memory()
        current.goal = draft.goal
        current.plan = draft.plan
        current.decisions = draft.decisions
        current.notes = draft.notes
        try saveMemory(current)
        return current.bounded
    }

    func recordEvent(_ kind: String, _ detail: String) throws -> ProjectMemory {
        var value = try memory()
        if kind == "request", value.goal.isEmpty { value.goal = String(detail.prefix(2000)) }
        value.record(kind, detail)
        try saveMemory(value)
        return value
    }

    private func checkpointURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("checkpoints").appendingPathComponent(id.uuidString + ".json")
    }

    private func validate(_ changes: [ProjectFileChange], restoring: Bool) throws {
        guard !changes.isEmpty, changes.count <= 100 else { throw ProjectAgentFailure.limit("1–100 files per checkpoint") }
        guard Set(changes.map(\.path)).count == changes.count else { throw ProjectAgentFailure.invalidPath("Duplicate file") }
        var bytes = 0
        for change in changes {
            guard !ProjectFileAccess.isSensitivePath(change.path) else {
                throw ProjectAgentFailure.invalidPath(change.path)
            }
            guard (change.before?.utf8.count ?? 0) <= 2 * 1024 * 1024,
                  (change.after?.utf8.count ?? 0) <= 2 * 1024 * 1024 else { throw ProjectAgentFailure.limit("2 MiB per checkpoint text file") }
            bytes += (change.before?.utf8.count ?? 0) + (change.after?.utf8.count ?? 0)
            guard bytes <= 16 * 1024 * 1024 else { throw ProjectAgentFailure.limit("Checkpoint exceeds 16 MiB") }
            let url = try ProjectFileAccess.target(change.path, root: root)
            guard try ProjectFileAccess.text(at: url) == (restoring ? change.after : change.before) else {
                throw ProjectAgentFailure.conflict(change.path)
            }
        }
    }

    func apply(changes: [ProjectFileChange], label: String, messageID: UUID?, editIDs: [UUID]) throws -> ProjectCheckpoint {
        for change in changes {
            guard !ProjectFileAccess.isSensitivePath(change.path) else {
                throw ProjectAgentFailure.invalidPath(change.path)
            }
        }
        if try checkpoints().contains(where: { $0.state == .prepared || $0.state == .recoveryRequired }) {
            throw ProjectAgentFailure.recovery("Restore the unfinished checkpoint before applying more edits")
        }
        try validate(changes, restoring: false)
        var checkpoint = ProjectCheckpoint(label: String(label.prefix(100)), messageID: messageID, editIDs: editIDs, changes: changes)
        try encode(checkpoint, at: checkpointURL(checkpoint.id))
        do {
            try mutate(changes, restoring: false)
            checkpoint.state = .applied
            try encode(checkpoint, at: checkpointURL(checkpoint.id))
        } catch {
            // The before/after journal survives failures and app termination.
            checkpoint.state = .recoveryRequired
            try? encode(checkpoint, at: checkpointURL(checkpoint.id))
            throw error
        }
        prune()
        return checkpoint
    }

    private func mutate(_ changes: [ProjectFileChange], restoring: Bool) throws {
        var written: [ProjectFileChange] = []
        do {
            for change in changes {
                let url = try ProjectFileAccess.target(change.path, root: root)
                let expected = restoring ? change.after : change.before
                guard try ProjectFileAccess.text(at: url) == expected else { throw ProjectAgentFailure.conflict(change.path) }
                try ProjectFileAccess.write(restoring ? change.before : change.after, to: url)
                written.append(change)
            }
        } catch {
            let original = error
            do {
                for change in written.reversed() {
                    let url = try ProjectFileAccess.target(change.path, root: root)
                    guard try ProjectFileAccess.text(at: url) == (restoring ? change.before : change.after) else {
                        throw ProjectAgentFailure.recovery(change.path)
                    }
                    try ProjectFileAccess.write(restoring ? change.after : change.before, to: url)
                }
            } catch { throw ProjectAgentFailure.recovery(error.localizedDescription) }
            throw original
        }
    }

    func restore(_ id: UUID) throws -> ProjectCheckpoint {
        var checkpoint = try JSONDecoder().decode(ProjectCheckpoint.self, from: Data(contentsOf: checkpointURL(id)))
        guard checkpoint.state != .restored else { throw ProjectAgentFailure.conflict("Checkpoint already restored") }
        // A prepared journal may have been interrupted between files. Only restore
        // files still equal to one of the two known versions; never overwrite new work.
        var remaining: [ProjectFileChange] = []
        for change in checkpoint.changes {
            let current = try ProjectFileAccess.text(at: ProjectFileAccess.target(change.path, root: root))
            if current == change.before { continue }
            guard current == change.after else { throw ProjectAgentFailure.conflict(change.path) }
            remaining.append(change)
        }
        if !remaining.isEmpty { try validate(remaining, restoring: true); try mutate(remaining, restoring: true) }
        checkpoint.state = .restored
        try encode(checkpoint, at: checkpointURL(id))
        return checkpoint
    }

    func checkpoints() throws -> [ProjectCheckpointSummary] {
        let folder = directory.appendingPathComponent("checkpoints")
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let decoder = JSONDecoder()
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> ProjectCheckpointSummary? in
                do {
                    let data = try Data(contentsOf: url)
                    let value = try decoder.decode(ProjectCheckpoint.self, from: data)
                    return ProjectCheckpointSummary(id: value.id, date: value.date, label: value.label, count: value.changes.count, state: value.state)
                } catch {
                    let corruptURL = url.appendingPathExtension("corrupt")
                    if fm.fileExists(atPath: corruptURL.path) {
                        try? fm.removeItem(at: corruptURL)
                    }
                    try? fm.moveItem(at: url, to: corruptURL)
                    return nil
                }
            }.sorted { $0.date > $1.date }
    }

    private func prune() {
        guard let list = try? checkpoints() else { return }
        // Preserve unfinished journals until the user explicitly recovers them.
        for item in list.filter({ $0.state == .applied || $0.state == .restored }).dropFirst(10) {
            try? FileManager.default.removeItem(at: checkpointURL(item.id))
        }
    }
}

struct AgentSSHTestResult: Codable, Equatable, Sendable {
    var date = Date()
    var command: String
    var exitCode: Int
    var output: String
    var remoteDirectory: String
    var evidence: String { "Exit code: \(exitCode)\nCommand: \(command.prefix(1000))\nUploaded source snapshot: \(remoteDirectory)\nResults apply to this snapshot, not later edits.\n\(String(output.suffix(6000)))" }
}

enum AgentTestScript {
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func command(directory: String, command: String, marker: String, timeoutSeconds: Int = 180) -> String {
        let seconds = max(1, min(180, timeoutSeconds))
        // GNU tail on a pipe holds only the last 64 KiB; noisy tests cannot fill
        // RAM, the SSH response buffer, or a log file on the VPS filesystem.
        return """
        cd \(quote(directory)) || exit 125
        command -v timeout >/dev/null 2>&1 || { printf 'GNU timeout is required'; exit 125; }
        umask 077
        mkfifo .3012-agent-output.pipe || exit 125
        timeout \(seconds + 10)s tail -c 65536 < .3012-agent-output.pipe > .3012-agent-output &
        _3012_capture=$!
        timeout --signal=TERM --kill-after=5s \(seconds)s sh -c \(quote(command)) > .3012-agent-output.pipe 2>&1
        _3012_rc=$?
        wait "$_3012_capture"
        _3012_capture_rc=$?
        if [ "$_3012_capture_rc" -ne 0 ]; then _3012_rc=125; fi
        cat .3012-agent-output
        rm -f .3012-agent-output.pipe .3012-agent-output
        printf '\\n\(marker)%s\\n' "$_3012_rc"
        """
    }

    static func parse(_ raw: String, marker: String) throws -> (Int, String) {
        guard let range = raw.range(of: "\n" + marker, options: .backwards),
              let code = Int(raw[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ProjectAgentFailure.recovery("SSH ended without a test exit marker")
        }
        return (code, String(raw[..<range.lowerBound]))
    }
}

enum AgentTestProposal {
    static func extract(from text: String) -> (text: String, command: String?) {
        guard let regex = try? NSRegularExpression(pattern: #"<test_command>([\s\S]*?)</test_command>"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text), let fullRange = Range(match.range, in: text) else { return (text, nil) }
        let command = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.utf8.count <= 8000, !command.contains("\0") else { return (text, nil) }
        var cleaned = text
        cleaned.removeSubrange(fullRange)
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines), command)
    }
}

enum AgentTestSnapshot {
    static let excluded: Set<String> = [".git", ".theos", ".build", ".swiftpm", "node_modules", "DerivedData", "__pycache__", ".venv", "venv", "packages", ".3012meta", ".3012", ".3012vault", ".env", ".ssh", ".aws", ".npmrc", ".pypirc", ".netrc"]
    private static let excludedLowercased: Set<String> = Set(excluded.map { $0.lowercased() })

    static func create(root: URL, destination: URL) throws -> [String] {
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        guard let enumerator = fm.enumerator(at: resolvedRoot, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]) else {
            throw ProjectAgentFailure.limit("Cannot read project")
        }
        var files: [String] = []
        var bytes = 0
        let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            let normalizedName = ProjectFileAccess.normalizedSegment(name[...])
            let attributes = try fm.attributesOfItem(atPath: url.path)
            let type = attributes[.type] as? FileAttributeType
            if excludedLowercased.contains(lowerName)
                || excludedLowercased.contains(normalizedName)
                || lowerName.hasPrefix(".env.")
                || lowerName.hasPrefix(".3012")
                || ProjectFileAccess.isSensitivePath(name) {
                if type == .typeDirectory { enumerator.skipDescendants() }
                continue
            }
            if type == .typeSymbolicLink {
                continue
            }
            if type == .typeDirectory { continue }
            guard type == .typeRegular else { throw ProjectAgentFailure.invalidPath(name) }
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if info.isSymbolicLink == true { continue }
            if info.isDirectory == true { continue }
            if ["p12", "pfx", "key", "pem", "mobileprovision", "ipa", "deb", "dylib", "o", "a", "zip"].contains(url.pathExtension.lowercased()) { continue }
            guard let size = info.fileSize, size <= 2 * 1024 * 1024, files.count < 500,
                  bytes + size <= 20 * 1024 * 1024 else { throw ProjectAgentFailure.limit("Test snapshot: 500 files, 2 MiB/file, 20 MiB total") }
            let resolvedURLPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedURLPath.hasPrefix(prefix) else { throw ProjectAgentFailure.invalidPath(name) }
            let path = String(resolvedURLPath.dropFirst(prefix.count))
            if ProjectFileAccess.isSensitivePath(path) { continue }
            _ = try ProjectFileAccess.target(path, root: resolvedRoot)
            let target = try ProjectFileAccess.target(path, root: destination)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: target)
            let after = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard after.fileSize == info.fileSize, after.contentModificationDate == info.contentModificationDate else {
                throw ProjectAgentFailure.conflict(path)
            }
            files.append(path)
            bytes += size
        }
        return files.sorted()
    }

    static func suggestedCommand(root: URL) -> String {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(name).path) }
        if has("package.json") { return "npm test" }
        if has("Cargo.toml") { return "cargo test" }
        if has("go.mod") { return "go test ./..." }
        if has("Package.swift") { return "swift test" }
        if has("pytest.ini") || has("pyproject.toml") { return "python3 -m pytest" }
        if has("CMakeLists.txt") { return "cmake -S . -B build && cmake --build build && ctest --test-dir build --output-on-failure" }
        if has("Makefile") { return "make test" }
        if has("requirements.txt") || has("setup.py") { return "python3 -m pytest" }
        // An unknown project must not get a misleading successful zero-test run.
        // In particular, an iOS Xcode project cannot be validated by Python on Linux.
        return ""
    }
}
