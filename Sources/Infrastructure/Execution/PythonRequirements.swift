import Foundation

/// Accept package specifiers only. Never run project-provided shell lines, URLs or pip flags.
enum PythonRequirements {
    static func valid(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 180, !value.contains(where: \.isWhitespace) else { return false }
        return value.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?(?:\[[A-Za-z0-9_-]+(?:,[A-Za-z0-9_-]+)*\])?(?:(?:==|!=|~=|>=|<=|>|<)[A-Za-z0-9][A-Za-z0-9.*+_-]*(?:,(?:==|!=|~=|>=|<=|>|<)[A-Za-z0-9][A-Za-z0-9.*+_-]*)*)?$"#, options: .regularExpression) != nil
    }

    static func parse(_ source: String, toml: Bool) -> [String] {
        if !toml {
            return source.components(separatedBy:.newlines).compactMap {
                let line = String($0.prefix { $0 != "#" }).trimmingCharacters(in:.whitespaces)
                return line.isEmpty ? nil : line
            }
        }
        var inside = false, list = false, lines = [String]()
        for raw in source.components(separatedBy:.newlines) {
            var line = String(raw.prefix { $0 != "#" }).trimmingCharacters(in:.whitespaces)
            if !list && line.hasPrefix("[") { inside = line == "[project]"; continue }
            guard inside else { continue }
            if !list {
                guard let start = line.range(of: #"^dependencies\s*=\s*\["#,options:.regularExpression) else { continue }
                list = true
                line = String(line[start.upperBound...])
            }
            let done = line.hasSuffix("]")
            if done { line.removeLast() }
            if !line.isEmpty { lines.append(line) }
            if done { break }
        }
        let text = lines.joined(separator:"\n")
        guard let re = try? NSRegularExpression(pattern: #"["']([^"']+)["']"#) else { return [] }
        return re.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap {
            Range($0.range(at:1),in:text).map { String(text[$0]) }
        }
    }
}
