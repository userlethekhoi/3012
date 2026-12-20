import Foundation

/// Paths only. Never read source or execute a command taken from diagnostics.
struct AgentImpactIndex: Sendable {
    private var byName = [String:[String]]()
    private var suites = [String:Set<String>]()
    private static let ignored = Set(["node_modules","vendor","build","dist","deriveddata",".build","pods","__pycache__","venv"])
    private static let roots = Set(["src","lib","source","sources","tests","test","spec","__tests__"])
    private static let languages = Set(["js","mjs","cjs","jsx","ts","tsx","sql","swift","py","go","rs","java","kt","lua","rb","php","dart","cpp","c","h","cs","vue"])

    init(_ paths: [String]) {
        for path in paths.prefix(12000) {
            guard let name = Self.validName(path) else { continue }
            byName[name, default:[]].append(path)
            let (key,isTest) = Self.identity(path)
            if isTest { suites[key,default:[]].insert(path) }
        }
    }

    private static func validName(_ path: String) -> String? {
        guard path.utf8.count < 240, !path.contains(".."), !path.hasPrefix("/"),
              !path.contains(where: { $0.isNewline || $0.asciiValue.map { $0 < 32 } == true || "<>\\:".contains($0) }),
              !AgentContextSecretGuard.isSensitivePath(path), !AgentContextSecretGuard.hasProtectedSegment(path) else { return nil }
        let parts = path.split(separator:"/")
        guard let name = parts.last, let ext = name.split(separator:".").last,
              languages.contains(ext.lowercased()), !parts.contains(where:{ ignored.contains($0.lowercased()) }) else { return nil }
        return String(name)
    }

    // Preserve package and feature directories so billing/cart and store/cart stay distinct.
    private static func identity(_ path:String) -> (String,Bool) {
        var parts = path.split(separator:"/").map(String.init)
        guard let name = parts.popLast() else { return ("",false) }
        let ext = (name as NSString).pathExtension.lowercased()
        var stem = (name as NSString).deletingPathExtension
        let original = stem
        if stem.hasPrefix("test_") { stem.removeFirst(5) }
        for suffix in [".spec",".test","_test","_spec","Tests","Test","Spec"] where stem.hasSuffix(suffix) {
            stem.removeLast(suffix.count)
            break
        }
        let folder = parts.filter { !roots.contains($0.lowercased()) }.joined(separator:"/")
        let family = ["js","mjs","cjs","jsx","ts","tsx","vue"].contains(ext) ? "web" : ext
        return ("\(folder)/\(stem).\(family)", original != stem)
    }

    func affected(_ changed: Set<String>) -> [String] {
        var result = Set<String>()
        for path in changed.sorted().prefix(128) where Self.validName(path) != nil {
            let (key,isTest) = Self.identity(path)
            if isTest { result.insert(path) }
            if let paths = suites[key] { result.formUnion(paths) }
        }
        return result.sorted()
    }

    /// Resolve common imports against the in-memory workspace only. Skip ambiguous aliases.
    func dependencies(_ focus:String, _ content:String) -> [String] {
        guard Self.validName(focus) != nil else { return [] }
        let ext = (focus as NSString).pathExtension.lowercased()
        let pattern:String, endings:[String]
        switch ext {
        case "js","ts","jsx","tsx","mjs","cjs","vue":
            pattern = #"(?:\bfrom\s+|\b(?:import|require)\s*\(?\s*)['"](\.\.?/[^'"]+)['"]"#
            endings = ["",".ts",".tsx",".js",".jsx",".mjs",".cjs",".vue","/index.ts","/index.js","/index.tsx","/index.jsx"]
        case "py":
            pattern = #"^\s*(?:from|import)\s+([.\w]+)"#
            endings = [".py","/__init__.py"]
        case "lua":
            pattern = #"\brequire\s*\(?\s*['"]([\w./]+)['"]"#
            endings = [".lua","/init.lua"]
        case "cpp","c","h","m":
            pattern = #"^\s*#\s*(?:include|import)\s*"([^"]+)""#
            endings = [""]
        default: return []
        }
        guard let regex = try? NSRegularExpression(pattern:pattern) else { return [] }
        var result = [String]()
        for row in content.prefix(24000).split(whereSeparator:\.isNewline).prefix(240) {
            let line = String(row.prefix(480)) as NSString
            guard let match = regex.firstMatch(in:line as String,range:NSRange(location:0,length:line.length)) else { continue }
            var name = line.substring(with:match.range(at:1))
            var components = focus.split(separator:"/").dropLast().map(String.init)
            if ext == "py" || ext == "lua" {
                let dots = name.prefix(while:{$0 == "."}).count
                if dots == 0 { components.removeAll() }
                guard dots <= components.count + 1 else { continue }
                components.removeLast(max(0,dots-1))
                name = name.dropFirst(dots).replacingOccurrences(of:".",with:"/")
            }
            guard !name.isEmpty, !name.hasPrefix("/") else { continue }
            var valid = true
            for part in name.split(separator:"/") {
                if part == ".." {
                    guard !components.isEmpty else { valid = false; break }
                    components.removeLast()
                } else if part != "." { components.append(String(part)) }
            }
            guard valid else { continue }
            let stem = components.joined(separator:"/")
            let hits = endings.map { stem+$0 }.filter { path in
                byName[(path as NSString).lastPathComponent]?.contains(path) == true
            }
            if hits.count == 1, hits[0] != focus, !result.contains(hits[0]) { result.append(hits[0]) }
            if result.count == 8 { break }
        }
        return result
    }

    // Compiler locations, JS frames and Python tracebacks. Reject ambiguous basenames.
    func locations(_ log:String) -> [String] {
        guard !byName.isEmpty, let re = try? NSRegularExpression(
            pattern:#"([\p{L}\p{N}_./@+-]+\.[a-zA-Z0-9]+)(?::|", line )([1-9][0-9]{0,7})\b"#) else { return [] }
        let sample = String(log.suffix(12000))
        var found = [String]()
        for row in sample.split(whereSeparator: \.isNewline).suffix(160) {
            let line = String(row.prefix(512)) as NSString
            guard let match = re.firstMatch(in:line as String,range:NSRange(location:0,length:line.length)) else { continue }
            let raw = line.substring(with:match.range(at:1))
            guard !raw.contains(".."), let name = raw.split(separator:"/").last,
                  let possible = byName[String(name)], possible.count <= 64 else { continue }
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            let matches = possible.filter { clean == $0 || clean.hasSuffix("/"+$0) || $0.hasSuffix("/"+clean) }
            guard matches.count == 1 else { continue }
            let item = matches[0] + ":" + line.substring(with:match.range(at:2))
            if !found.contains(item) { found.append(item) }
            if found.count == 5 { break }
        }
        return found
    }
}
