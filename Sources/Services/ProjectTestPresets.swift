import Foundation

public struct ProjectTestPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let command: String
    public let icon: String

    public init(id: String? = nil, title: String, command: String, icon: String = "terminal") {
        self.id = id ?? "\(title)|\(command)"
        self.title = title
        self.command = command
        self.icon = icon
    }
}

/// Scans a workspace root for common project manifests (`package.json`, `Makefile`, `pyproject.toml`,
/// `Cargo.toml`, `Package.swift`, `go.mod`, `CMakeLists.txt`) and surfaces 1-tap verified command presets.
public enum ProjectTestPresets {
    public static func detect(in root: URL) -> [ProjectTestPreset] {
        let fm = FileManager.default
        var presets: [ProjectTestPreset] = []
        var seenCommands: Set<String> = []

        func add(_ title: String, _ command: String, icon: String = "terminal") {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seenCommands.contains(trimmed) else { return }
            seenCommands.insert(trimmed)
            presets.append(ProjectTestPreset(title: title, command: trimmed, icon: icon))
        }

        // 1. Node.js / TypeScript (package.json)
        if let pkgURL = try? ProjectFileAccess.target("package.json", root: root),
           let pkgText = TextFileTransaction.readSnapshot(at: pkgURL, maxBytes: 256 * 1024),
           let data = pkgText.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scripts = obj["scripts"] as? [String: String] {
            let preferredOrder = ["test", "build", "lint", "typecheck", "check", "start"]
            for key in preferredOrder where scripts[key] != nil {
                let cmd = key == "test" ? "npm test" : "npm run \(key)"
                let icon = key == "test" ? "checkmark.seal" : (key == "build" ? "hammer" : "terminal")
                add("npm \(key)", cmd, icon: icon)
            }
            for key in scripts.keys.sorted() where !preferredOrder.contains(key) && presets.count < 6 {
                guard key.range(of: #"^[A-Za-z0-9][A-Za-z0-9:_-]*$"#, options: .regularExpression) != nil else { continue }
                add("npm \(key)", "npm run \(key)", icon: "terminal")
            }
        }

        // 2. Python (pyproject.toml / pytest.ini / requirements.txt / setup.py)
        let hasPythonConfig = ["pyproject.toml", "pytest.ini", "requirements.txt", "setup.py"].contains {
            fm.fileExists(atPath: root.appendingPathComponent($0).path)
        }
        if hasPythonConfig {
            add("pytest", "pytest -q", icon: "checkmark.seal")
            add("unittest", "python3 -m unittest discover -v", icon: "checklist")
        }

        // 3. Swift Package Manager (Package.swift)
        if fm.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            add("swift test", "swift test", icon: "checkmark.seal")
            add("swift build", "swift build", icon: "hammer")
        }

        // 4. Rust (Cargo.toml)
        if fm.fileExists(atPath: root.appendingPathComponent("Cargo.toml").path) {
            add("cargo test", "cargo test", icon: "checkmark.seal")
            add("cargo check", "cargo check", icon: "wrench")
        }

        // 5. Go (go.mod)
        if fm.fileExists(atPath: root.appendingPathComponent("go.mod").path) {
            add("go test", "go test ./...", icon: "checkmark.seal")
            add("go vet", "go vet ./...", icon: "wrench")
        }

        // 6. CMake (CMakeLists.txt)
        if fm.fileExists(atPath: root.appendingPathComponent("CMakeLists.txt").path) {
            add("cmake build & test", "cmake -B build && cmake --build build && ctest --test-dir build --output-on-failure", icon: "hammer")
        }

        // 7. Makefile targets (prioritizing test/build/package/check)
        if let makefileURL = try? ProjectFileAccess.target("Makefile", root: root),
           let rawMake = TextFileTransaction.readSnapshot(at: makefileURL, maxBytes: 256 * 1024) {
            let targets = parseMakefileTargets(rawMake)
            let priority = ["test", "check", "build", "package", "all", "clean"]
            for target in priority where targets.contains(target) {
                let icon = (target == "test" || target == "check") ? "checkmark.seal" : "hammer"
                add("make \(target)", "make \(target)", icon: icon)
            }
            for target in targets where !priority.contains(target) && presets.count < 8 {
                add("make \(target)", "make \(target)", icon: "hammer")
            }
        }

        return Array(presets.prefix(10))
    }

    public static func parseMakefileTargets(_ content: String) -> [String] {
        var found: [String] = []
        var seen: Set<String> = []
        for rawLine in content.components(separatedBy: .newlines).prefix(250) {
            if rawLine.hasPrefix("\t") || rawLine.hasPrefix(" ") || rawLine.hasPrefix("#") || rawLine.hasPrefix(".") {
                continue
            }
            guard let colonIdx = rawLine.firstIndex(of: ":") else { continue }
            // Ignore variable assignments like `FOO := bar` or `FOO ?= bar`
            let beforeColon = String(rawLine[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            let afterColon = rawLine[rawLine.index(after: colonIdx)...]
            if afterColon.hasPrefix("=") { continue }
            guard !beforeColon.isEmpty,
                  !beforeColon.contains("="),
                  !beforeColon.contains("$"),
                  !beforeColon.contains("%"),
                  beforeColon.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else {
                continue
            }
            if !seen.contains(beforeColon) {
                seen.insert(beforeColon)
                found.append(beforeColon)
            }
        }
        return found
    }
}
