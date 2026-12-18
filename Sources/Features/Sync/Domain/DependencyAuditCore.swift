import Foundation

public enum DependencyEcosystem: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case npm = "npm"
    case pypi = "PyPI"
    case cratesIO = "crates.io"
    case swiftURL = "SwiftURL"
    case go = "Go"

    public var displayName: String {
        switch self {
        case .npm: return "npm"
        case .pypi: return "PyPI"
        case .cratesIO: return "crates.io"
        case .swiftURL: return "SwiftPM"
        case .go: return "Go"
        }
    }
}

public struct DependencySpec: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String {
        "\(ecosystem.rawValue)|\(name)|\(version)|\(sourceFile)"
    }
    public let ecosystem: DependencyEcosystem
    public let name: String
    public let version: String
    public let sourceFile: String

    public init(
        ecosystem: DependencyEcosystem,
        name: String,
        version: String,
        sourceFile: String
    ) {
        self.ecosystem = ecosystem
        self.name = name
        self.version = version
        self.sourceFile = sourceFile
    }
}

public enum VulnerabilitySeverity: String, CaseIterable, Codable, Equatable, Comparable, Sendable {
    case critical
    case high
    case medium
    case low
    case unknown

    private var rank: Int {
        switch self {
        case .unknown: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        case .critical: return 4
        }
    }

    public static func < (lhs: VulnerabilitySeverity, rhs: VulnerabilitySeverity) -> Bool {
        lhs.rank < rhs.rank
    }

    public var badgeTitle: String {
        switch self {
        case .critical: return "CRITICAL"
        case .high: return "HIGH"
        case .medium: return "MEDIUM"
        case .low: return "LOW"
        case .unknown: return "UNKNOWN"
        }
    }
}

public struct DependencyVulnerability: Identifiable, Codable, Equatable, Sendable {
    public var id: String {
        "\(advisoryID)|\(ecosystem.rawValue)|\(packageName)|\(installedVersion)|\(sourceFile)"
    }
    public let advisoryID: String
    public let packageName: String
    public let ecosystem: DependencyEcosystem
    public let installedVersion: String
    public let severity: VulnerabilitySeverity
    public let summary: String
    public let fixedVersion: String?
    public let advisoryURL: String?
    public let sourceFile: String

    public init(
        advisoryID: String,
        packageName: String,
        ecosystem: DependencyEcosystem,
        installedVersion: String,
        severity: VulnerabilitySeverity,
        summary: String,
        fixedVersion: String?,
        advisoryURL: String?,
        sourceFile: String
    ) {
        self.advisoryID = advisoryID
        self.packageName = packageName
        self.ecosystem = ecosystem
        self.installedVersion = installedVersion
        self.severity = severity
        self.summary = summary
        self.fixedVersion = fixedVersion
        self.advisoryURL = advisoryURL
        self.sourceFile = sourceFile
    }
}

public enum DependencyAuditCore {
    public static let osvQueryBatchURLString = "https://api.osv.dev/v1/querybatch"
    public static let osvAllowedHost = "api.osv.dev"
    public static let supportedManifestFilenames: Set<String> = [
        "package.json",
        "requirements.txt",
        "Cargo.toml",
        "Package.resolved",
        "go.mod"
    ]

    public static func parseManifest(
        filename: String,
        content: String,
        sourceFile: String
    ) -> [DependencySpec] {
        switch filename {
        case "package.json":
            return parsePackageJSON(content, sourceFile: sourceFile)
        case "requirements.txt":
            return parseRequirementsTxt(content, sourceFile: sourceFile)
        case "Cargo.toml":
            return parseCargoToml(content, sourceFile: sourceFile)
        case "Package.resolved":
            return parsePackageResolved(content, sourceFile: sourceFile)
        case "go.mod":
            return parseGoMod(content, sourceFile: sourceFile)
        default:
            return []
        }
    }

    public static func parsePackageJSON(
        _ content: String,
        sourceFile: String = "package.json"
    ) -> [DependencySpec] {
        guard let data = content.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let sections = ["dependencies", "devDependencies", "optionalDependencies"]
        var seen: Set<String> = []
        var specs: [DependencySpec] = []

        for section in sections {
            guard let map = root[section] as? [String: Any] else { continue }
            for key in map.keys.sorted() {
                guard let rawVer = map[key] as? String else { continue }
                let pkgName = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pkgName.isEmpty,
                      let normalizedVersion = normalizeNPMVersion(rawVer) else {
                    continue
                }
                let dedupKey = "\(pkgName)|\(normalizedVersion)"
                guard seen.insert(dedupKey).inserted else { continue }
                specs.append(DependencySpec(
                    ecosystem: .npm,
                    name: pkgName,
                    version: normalizedVersion,
                    sourceFile: sourceFile
                ))
            }
        }
        return sortDependencies(specs)
    }

    public static func parseRequirementsTxt(
        _ content: String,
        sourceFile: String = "requirements.txt"
    ) -> [DependencySpec] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var seen: Set<String> = []
        var specs: [DependencySpec] = []

        for rawLine in lines {
            let withoutComment: String
            if let hashIdx = rawLine.firstIndex(of: "#") {
                withoutComment = String(rawLine[..<hashIdx])
            } else {
                withoutComment = rawLine
            }
            let withoutMarker: String
            if let semiIdx = withoutComment.firstIndex(of: ";") {
                withoutMarker = String(withoutComment[..<semiIdx])
            } else {
                withoutMarker = withoutComment
            }
            var line = withoutMarker.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasSuffix("\\") {
                line = String(line.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let flagRange = line.range(of: " --") ?? line.range(of: "\t--") {
                line = String(line[..<flagRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !line.isEmpty else { continue }

            let lower = line.lowercased()
            if line.hasPrefix("-")
                || line.hasPrefix("./")
                || line.hasPrefix("../")
                || line.hasPrefix("/")
                || lower.hasPrefix("http://")
                || lower.hasPrefix("https://")
                || lower.hasPrefix("git+")
                || lower.hasPrefix("file:")
                || lower.contains(" @ ") {
                continue
            }

            guard let nameRegex = SecurityCoreRegex.reqTxtNameAndSpecs,
                  let clauseRegex = SecurityCoreRegex.reqTxtClause else { continue }
            let ns = line as NSString
            guard let match = nameRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 3 else {
                continue
            }
            let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let specTail = ns.substring(with: match.range(at: 2))
            var matchedVersion: String?
            for rawClause in specTail.components(separatedBy: ",") {
                let clause = rawClause.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clause.isEmpty else { continue }
                let nsClause = clause as NSString
                if let cm = clauseRegex.firstMatch(in: clause, options: [], range: NSRange(location: 0, length: nsClause.length)),
                   cm.numberOfRanges >= 3 {
                    let candidate = nsClause.substring(with: cm.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isValidConcreteVersion(candidate) {
                        matchedVersion = candidate
                        break
                    }
                }
            }
            guard !name.isEmpty, let rawVersion = matchedVersion else { continue }
            let dedupKey = "\(name.lowercased())|\(rawVersion)"
            guard seen.insert(dedupKey).inserted else { continue }
            specs.append(DependencySpec(
                ecosystem: .pypi,
                name: name,
                version: rawVersion,
                sourceFile: sourceFile
            ))
        }
        return sortDependencies(specs)
    }

    public static func parseCargoToml(
        _ content: String,
        sourceFile: String = "Cargo.toml"
    ) -> [DependencySpec] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        enum CargoSection {
            case other
            case dependencyTable
            case subPackageTable(String)
        }

        var currentSection: CargoSection = .other
        var subTableVersion: String?
        var subTablePackageOverride: String?
        var seen: Set<String> = []
        var specs: [DependencySpec] = []

        func flushSubTableIfNeeded() {
            if case .subPackageTable(let defaultName) = currentSection,
               let rawVer = subTableVersion,
               let version = normalizeSemverPrefix(rawVer) {
                let pkg = (subTablePackageOverride?.isEmpty == false) ? subTablePackageOverride! : defaultName
                let dedupKey = "\(pkg)|\(version)"
                if seen.insert(dedupKey).inserted {
                    specs.append(DependencySpec(
                        ecosystem: .cratesIO,
                        name: pkg,
                        version: version,
                        sourceFile: sourceFile
                    ))
                }
            }
            subTableVersion = nil
            subTablePackageOverride = nil
        }

        for rawLine in lines {
            let line = stripTOMLComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                flushSubTableIfNeeded()
                currentSection = .other
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                flushSubTableIfNeeded()
                let header = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if header == "dependencies"
                    || header == "dev-dependencies"
                    || header == "build-dependencies"
                    || header == "workspace.dependencies"
                    || header.hasSuffix(".dependencies")
                    || header.hasSuffix(".dev-dependencies")
                    || header.hasSuffix(".build-dependencies") {
                    currentSection = .dependencyTable
                } else if let subName = extractCargoSubDependencyName(from: header) {
                    currentSection = .subPackageTable(subName)
                } else {
                    currentSection = .other
                }
                continue
            }

            switch currentSection {
            case .other:
                continue

            case .subPackageTable:
                if let regex = SecurityCoreRegex.cargoInlineVersionField {
                    let ns = line as NSString
                    if let m = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)),
                       m.numberOfRanges >= 2 {
                        subTableVersion = ns.substring(with: m.range(at: 1))
                    }
                }
                if let regex = SecurityCoreRegex.cargoInlinePackageField {
                    let ns = line as NSString
                    if let m = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)),
                       m.numberOfRanges >= 2 {
                        subTablePackageOverride = ns.substring(with: m.range(at: 1))
                    }
                }

            case .dependencyTable:
                let ns = line as NSString
                let fullRange = NSRange(location: 0, length: ns.length)

                if let simpleRegex = SecurityCoreRegex.cargoSimpleDep,
                   let match = simpleRegex.firstMatch(in: line, options: [], range: fullRange),
                   match.numberOfRanges >= 3 {
                    let pkgName = ns.substring(with: match.range(at: 1))
                    let rawVer = ns.substring(with: match.range(at: 2))
                    if let version = normalizeSemverPrefix(rawVer) {
                        let dedupKey = "\(pkgName)|\(version)"
                        if seen.insert(dedupKey).inserted {
                            specs.append(DependencySpec(
                                ecosystem: .cratesIO,
                                name: pkgName,
                                version: version,
                                sourceFile: sourceFile
                            ))
                        }
                    }
                } else if let tableRegex = SecurityCoreRegex.cargoInlineTableDep,
                          let match = tableRegex.firstMatch(in: line, options: [], range: fullRange),
                          match.numberOfRanges >= 3 {
                    let defaultPkg = ns.substring(with: match.range(at: 1))
                    let body = ns.substring(with: match.range(at: 2))
                    let nsBody = body as NSString
                    let bodyRange = NSRange(location: 0, length: nsBody.length)

                    guard let verRegex = SecurityCoreRegex.cargoInlineVersionField,
                          let verMatch = verRegex.firstMatch(in: body, options: [], range: bodyRange),
                          verMatch.numberOfRanges >= 2 else {
                        continue
                    }
                    let rawVer = nsBody.substring(with: verMatch.range(at: 1))
                    guard let version = normalizeSemverPrefix(rawVer) else { continue }

                    var pkgName = defaultPkg
                    if let pkgRegex = SecurityCoreRegex.cargoInlinePackageField,
                       let pkgMatch = pkgRegex.firstMatch(in: body, options: [], range: bodyRange),
                       pkgMatch.numberOfRanges >= 2 {
                        let override = nsBody.substring(with: pkgMatch.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !override.isEmpty {
                            pkgName = override
                        }
                    }
                    let dedupKey = "\(pkgName)|\(version)"
                    if seen.insert(dedupKey).inserted {
                        specs.append(DependencySpec(
                            ecosystem: .cratesIO,
                            name: pkgName,
                            version: version,
                            sourceFile: sourceFile
                        ))
                    }
                }
            }
        }

        flushSubTableIfNeeded()
        return sortDependencies(specs)
    }

    public static func parsePackageResolved(
        _ content: String,
        sourceFile: String = "Package.resolved"
    ) -> [DependencySpec] {
        guard let data = content.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        let pins: [[String: Any]]
        if let v2Pins = root["pins"] as? [[String: Any]] {
            pins = v2Pins
        } else if let obj = root["object"] as? [String: Any],
                  let v1Pins = obj["pins"] as? [[String: Any]] {
            pins = v1Pins
        } else {
            return []
        }

        var seen: Set<String> = []
        var specs: [DependencySpec] = []

        for pin in pins {
            guard let state = pin["state"] as? [String: Any],
                  let rawVersion = state["version"] as? String else {
                continue
            }
            let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !version.isEmpty, isValidConcreteVersion(version) else { continue }

            let rawLocation = (pin["location"] as? String)
                ?? (pin["repositoryURL"] as? String)
                ?? (pin["identity"] as? String)
                ?? (pin["package"] as? String)
                ?? ""
            let normalizedName = normalizeSwiftPackageURL(rawLocation)
            guard !normalizedName.isEmpty else { continue }

            let dedupKey = "\(normalizedName.lowercased())|\(version)"
            guard seen.insert(dedupKey).inserted else { continue }
            specs.append(DependencySpec(
                ecosystem: .swiftURL,
                name: normalizedName,
                version: version,
                sourceFile: sourceFile
            ))
        }
        return sortDependencies(specs)
    }

    public static func parseGoMod(
        _ content: String,
        sourceFile: String = "go.mod"
    ) -> [DependencySpec] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var inRequireBlock = false
        var seen: Set<String> = []
        var specs: [DependencySpec] = []

        func appendGoRequireEntry(_ entryText: String) {
            guard !entryText.isEmpty, let regex = SecurityCoreRegex.goModRequireEntry else { return }
            let ns = entryText as NSString
            guard let m = regex.firstMatch(in: entryText, options: [], range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 3 else {
                return
            }
            let rawModulePath = ns.substring(with: m.range(at: 1))
            let modulePath = rawModulePath.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let rawVer = ns.substring(with: m.range(at: 2))
            if !modulePath.isEmpty, let version = normalizeGoVersion(rawVer) {
                let dedupKey = "\(modulePath)|\(version)"
                if seen.insert(dedupKey).inserted {
                    specs.append(DependencySpec(
                        ecosystem: .go,
                        name: modulePath,
                        version: version,
                        sourceFile: sourceFile
                    ))
                }
            }
        }

        for rawLine in lines {
            let uncommented: String
            if let commentRange = rawLine.range(of: "//") {
                uncommented = String(rawLine[..<commentRange.lowerBound])
            } else {
                uncommented = rawLine
            }
            let line = uncommented.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if inRequireBlock {
                if let closeIdx = line.firstIndex(of: ")") {
                    let beforeClose = String(line[..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    appendGoRequireEntry(beforeClose)
                    inRequireBlock = false
                    continue
                }
                appendGoRequireEntry(line)
                continue
            }

            if line.hasPrefix("require(") || line.hasPrefix("require (") {
                let afterOpen: String
                if let openIdx = line.firstIndex(of: "(") {
                    afterOpen = String(line[line.index(after: openIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    afterOpen = ""
                }
                if let closeIdx = afterOpen.firstIndex(of: ")") {
                    let inlineEntry = String(afterOpen[..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    appendGoRequireEntry(inlineEntry)
                    inRequireBlock = false
                } else {
                    appendGoRequireEntry(afterOpen)
                    inRequireBlock = true
                }
                continue
            }

            if line.hasPrefix("require "),
               let regex = SecurityCoreRegex.goModRequireSingle {
                let ns = line as NSString
                if let m = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)),
                   m.numberOfRanges >= 3 {
                    let rawModulePath = ns.substring(with: m.range(at: 1))
                    let modulePath = rawModulePath.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    let rawVer = ns.substring(with: m.range(at: 2))
                    if !modulePath.isEmpty, let version = normalizeGoVersion(rawVer) {
                        let dedupKey = "\(modulePath)|\(version)"
                        if seen.insert(dedupKey).inserted {
                            specs.append(DependencySpec(
                                ecosystem: .go,
                                name: modulePath,
                                version: version,
                                sourceFile: sourceFile
                            ))
                        }
                    }
                }
            }
        }
        return sortDependencies(specs)
    }

    public static func buildOSVQueryBatchBody(
        dependencies: [DependencySpec],
        maxBatchSize: Int = 250
    ) -> Data? {
        guard !dependencies.isEmpty else { return nil }
        let clampedLimit = max(1, min(maxBatchSize, 1000))
        let batch = Array(dependencies.prefix(clampedLimit))
        let queries: [[String: Any]] = batch.map { dep in
            [
                "version": dep.version,
                "package": [
                    "name": dep.name,
                    "ecosystem": dep.ecosystem.rawValue
                ]
            ]
        }
        let payload: [String: Any] = ["queries": queries]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public static func isSafeHTTPSAdvisoryURL(_ raw: String) -> Bool {
        guard !securityContainsControlChars(raw) else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 2048,
              !securityContainsWhitespaceOrControl(trimmed),
              !trimmed.contains("\\") else {
            return false
        }

        guard let schemeRange = trimmed.range(of: "://") else { return false }
        let schemePart = String(trimmed[..<schemeRange.lowerBound]).lowercased()
        guard schemePart == "https" else { return false }

        let afterScheme = trimmed[schemeRange.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = String(afterScheme[..<authorityEnd])
        guard !authority.isEmpty,
              !authority.contains("@"),
              !authority.contains("["),
              !authority.contains("]") else {
            return false
        }

        let authorityHost: String
        if let colonIdx = authority.firstIndex(of: ":") {
            let afterColon = authority[authority.index(after: colonIdx)...]
            guard !afterColon.isEmpty,
                  !afterColon.contains(":"),
                  afterColon.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsedPort = Int(afterColon),
                  (1...65535).contains(parsedPort) else {
                return false
            }
            authorityHost = String(authority[..<colonIdx])
        } else {
            authorityHost = authority
        }

        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let parsedHost = components.host,
              !parsedHost.isEmpty else {
            return false
        }

        if let port = components.port, !(1...65535).contains(port) {
            return false
        }

        // Validate ASCII authorityHost directly so macOS 15 / iOS 18 IDNA-decoded `components.host`
        // does not falsely reject valid ASCII Punycode domains (`xn--...`).
        guard !authorityHost.isEmpty,
              authorityHost.count <= 253,
              !securityContainsWhitespaceOrControl(authorityHost),
              !authorityHost.contains(":"),
              !authorityHost.contains("["),
              !authorityHost.contains("]") else {
            return false
        }

        let host = authorityHost.lowercased()
        guard !host.isEmpty,
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.hasPrefix("-"),
              !host.hasSuffix("-"),
              !host.contains("..") else {
            return false
        }

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa")
            || host.hasSuffix(".localdomain") {
            return false
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }

        // Strict 4-octet decimal IPv4 check (blocks leading-zero octal + all RFC 6890 non-public blocks)
        if labels.count == 4 && labels.allSatisfy({ part in
            !part.isEmpty && part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
        }) {
            if labels.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) {
                return false
            }
            guard let o0 = Int(labels[0]), let o1 = Int(labels[1]),
                  let o2 = Int(labels[2]), let o3 = Int(labels[3]),
                  (0...255).contains(o0), (0...255).contains(o1),
                  (0...255).contains(o2), (0...255).contains(o3) else {
                return false
            }
            if o0 == 0 || o0 == 10 || o0 == 127 { return false }
            if o0 == 100 && (64...127).contains(o1) { return false }
            if o0 == 169 && o1 == 254 { return false }
            if o0 == 172 && (16...31).contains(o1) { return false }
            if o0 == 192 && o1 == 0 && o2 == 0 { return false } // 192.0.0.0/24
            if o0 == 192 && o1 == 0 && o2 == 2 { return false } // 192.0.2.0/24 TEST-NET-1
            if o0 == 192 && o1 == 168 { return false }
            if o0 == 198 && (18...19).contains(o1) { return false } // 198.18.0.0/15
            if o0 == 198 && o1 == 51 && o2 == 100 { return false } // 198.51.100.0/24 TEST-NET-2
            if o0 == 203 && o1 == 0 && o2 == 113 { return false } // 203.0.113.0/24 TEST-NET-3
            if o0 >= 224 { return false }
            return URL(string: trimmed) != nil
        }

        // Strict DNS hostname validation + alphabetic or punycode (`xn--`) TLD
        for label in labels {
            guard !label.isEmpty, label.count <= 63,
                  !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
            for scalar in label.unicodeScalars {
                let v = scalar.value
                let isLowerAlpha = (v >= 97 && v <= 122)
                let isDigit = (v >= 48 && v <= 57)
                if isLowerAlpha || isDigit || v == 45 {
                    continue
                }
                return false
            }
        }

        guard let tld = labels.last, tld.count >= 2 else { return false }
        let isAllAlphaTLD = tld.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 })
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
        guard isAllAlphaTLD || isPunycodeTLD else {
            return false
        }

        return URL(string: trimmed) != nil
    }

    public static func buildOSVVulnDetailURLString(advisoryID: String) -> String? {
        let cleanID = advisoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty,
              !cleanID.contains(".."),
              let regex = SecurityCoreRegex.safeAdvisoryID else {
            return nil
        }
        let ns = cleanID as NSString
        guard regex.firstMatch(in: cleanID, options: [], range: NSRange(location: 0, length: ns.length)) != nil else {
            return nil
        }
        return "https://api.osv.dev/v1/vulns/\(cleanID)"
    }

    public static func parseOSVQueryBatchResponse(
        _ data: Data,
        dependencies: [DependencySpec]
    ) -> [DependencyVulnerability] {
        parseOSVQueryBatchResponseStrict(data, dependencies: dependencies) ?? []
    }

    public static func parseOSVQueryBatchResponseStrict(
        _ data: Data,
        dependencies: [DependencySpec]
    ) -> [DependencyVulnerability]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else {
            return nil
        }

        var findings: [DependencyVulnerability] = []
        var seen: Set<String> = []

        for (index, resultObj) in results.enumerated() {
            guard index < dependencies.count else { break }
            let dep = dependencies[index]
            guard let vulns = resultObj["vulns"] as? [[String: Any]] else { continue }

            for vuln in vulns {
                guard let rawID = vuln["id"] as? String else { continue }
                let advisoryID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !advisoryID.isEmpty else { continue }

                let summary = extractSummary(from: vuln)
                let severity = extractSeverity(from: vuln)
                let fixedVersion = extractFixedVersion(from: vuln, packageName: dep.name)
                let advisoryURL = extractAdvisoryURL(from: vuln, advisoryID: advisoryID)

                let vulnRecord = DependencyVulnerability(
                    advisoryID: advisoryID,
                    packageName: dep.name,
                    ecosystem: dep.ecosystem,
                    installedVersion: dep.version,
                    severity: severity,
                    summary: summary,
                    fixedVersion: fixedVersion,
                    advisoryURL: advisoryURL,
                    sourceFile: dep.sourceFile
                )
                if seen.insert(vulnRecord.id).inserted {
                    findings.append(vulnRecord)
                }
            }
        }

        return findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            if lhs.packageName.lowercased() != rhs.packageName.lowercased() {
                return lhs.packageName.lowercased() < rhs.packageName.lowercased()
            }
            return lhs.advisoryID < rhs.advisoryID
        }
    }

    public static func enrichVulnerability(
        _ base: DependencyVulnerability,
        withDetailData data: Data
    ) -> DependencyVulnerability {
        guard let vuln = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return base
        }
        if let detailID = (vuln["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !detailID.isEmpty,
           detailID != base.advisoryID {
            return base
        }

        let detailSummary = extractSummary(from: vuln)
        let detailSeverity = extractSeverity(from: vuln)
        let detailFixed = extractFixedVersion(from: vuln, packageName: base.packageName)
        let detailURL = extractAdvisoryURL(from: vuln, advisoryID: base.advisoryID)

        let mergedSummary = !detailSummary.isEmpty ? detailSummary : base.summary
        let mergedSeverity = detailSeverity != .unknown ? detailSeverity : base.severity
        let mergedFixed = (detailFixed?.isEmpty == false) ? detailFixed : base.fixedVersion
        let mergedURL: String? = {
            if let u = detailURL, isSafeHTTPSAdvisoryURL(u) {
                return u
            }
            return base.advisoryURL
        }()

        return DependencyVulnerability(
            advisoryID: base.advisoryID,
            packageName: base.packageName,
            ecosystem: base.ecosystem,
            installedVersion: base.installedVersion,
            severity: mergedSeverity,
            summary: mergedSummary,
            fixedVersion: mergedFixed,
            advisoryURL: mergedURL,
            sourceFile: base.sourceFile
        )
    }

    // MARK: Private Manifest & OSV Helpers

    private static func normalizeNPMVersion(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let ignoredPrefixes = [
            "workspace:", "file:", "link:", "portal:", "patch:",
            "git+", "git:", "github:", "http://", "https://", "npm:", "catalog:"
        ]
        if lower == "*" || lower == "latest" || lower == "next" || lower == "canary" || lower == "beta" || lower == "alpha" {
            return nil
        }
        for prefix in ignoredPrefixes {
            if lower.hasPrefix(prefix) {
                return nil
            }
        }
        var firstBranch = (trimmed.components(separatedBy: "||").first ?? trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingOps = [">=", "<=", "==", "~=", "^", "~", "=", ">", "<"]
        var strippedOp = true
        while strippedOp {
            strippedOp = false
            for op in leadingOps where firstBranch.hasPrefix(op) {
                firstBranch = String(firstBranch.dropFirst(op.count)).trimmingCharacters(in: .whitespaces)
                strippedOp = true
                break
            }
        }
        let firstToken = firstBranch
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first
            .map(String.init) ?? ""
        return normalizeSemverPrefix(firstToken)
    }

    private static func normalizeSemverPrefix(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.contains(",") {
            cleaned = cleaned.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let prefixes = [">=", "<=", "==", "~=", "^", "~", "=", ">", "<", "v", "V"]
        var changed = true
        while changed {
            changed = false
            for p in prefixes where cleaned.hasPrefix(p) {
                cleaned = String(cleaned.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                changed = true
                break
            }
        }
        guard isValidConcreteVersion(cleaned) else { return nil }
        return cleaned
    }

    private static func normalizeGoVersion(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned = String(cleaned.dropFirst())
        }
        guard isValidConcreteVersion(cleaned) else { return nil }
        return cleaned
    }

    private static func isValidConcreteVersion(_ version: String) -> Bool {
        guard !version.isEmpty, version.count <= 96 else { return false }
        guard let first = version.unicodeScalars.first, first.value >= 48 && first.value <= 57 else {
            return false
        }
        let lower = version.lowercased()
        if lower.contains("*") || lower.hasSuffix(".x") || lower.contains(".x.") {
            return false
        }
        for scalar in version.unicodeScalars {
            let v = scalar.value
            let isDigit = v >= 48 && v <= 57
            let isAlpha = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isAllowedPunct = v == 46 || v == 45 || v == 43 || v == 95 // . - + _
            if !(isDigit || isAlpha || isAllowedPunct) {
                return false
            }
        }
        return true
    }

    private static func normalizeSwiftPackageURL(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        let schemes = ["git+https://", "git+ssh://", "ssh+git://", "https://", "http://", "ssh://", "git://"]
        for scheme in schemes {
            if cleaned.lowercased().hasPrefix(scheme) {
                cleaned = String(cleaned.dropFirst(scheme.count))
                break
            }
        }

        // Strip any embedded userinfo credentials (e.g. `token@host/...`, `user:pass@host/...`, `git@github.com:org/repo`)
        let firstSlash = cleaned.firstIndex(of: "/")
        let authorityRange = cleaned.startIndex..<(firstSlash ?? cleaned.endIndex)
        if let atIdx = cleaned[authorityRange].lastIndex(of: "@") {
            cleaned = String(cleaned[cleaned.index(after: atIdx)...])
        }

        // Convert SCP-style `host:owner/repo` -> `host/owner/repo` (or strip numeric `:port` from `host:port/owner/repo`)
        let nextSlash = cleaned.firstIndex(of: "/")
        let hostSectionEnd = nextSlash ?? cleaned.endIndex
        if let colonIdx = cleaned[cleaned.startIndex..<hostSectionEnd].firstIndex(of: ":") {
            let afterColon = cleaned[cleaned.index(after: colonIdx)..<hostSectionEnd]
            let isNumericPort = !afterColon.isEmpty && afterColon.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
            if isNumericPort {
                let hostOnly = String(cleaned[..<colonIdx])
                let pathRest = nextSlash.map { String(cleaned[$0...]) } ?? ""
                cleaned = hostOnly + pathRest
            } else {
                let hostOnly = String(cleaned[..<colonIdx])
                let pathAfterColon = String(cleaned[cleaned.index(after: colonIdx)...])
                cleaned = hostOnly + "/" + pathAfterColon.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
        }

        // Strip query / fragment if accidentally present
        if let qIdx = cleaned.firstIndex(of: "?") {
            cleaned = String(cleaned[..<qIdx])
        }
        if let hIdx = cleaned.firstIndex(of: "#") {
            cleaned = String(cleaned[..<hIdx])
        }

        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        if cleaned.lowercased().hasSuffix(".git") {
            cleaned = String(cleaned.dropLast(4))
        }
        if let slashIdx = cleaned.firstIndex(of: "/") {
            let host = String(cleaned[..<slashIdx]).lowercased()
            let rest = String(cleaned[slashIdx...])
            return host + rest
        }
        return cleaned.lowercased()
    }

    private static func stripTOMLComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var result = ""
        for ch in line {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                result.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                result.append(ch)
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                result.append(ch)
                continue
            }
            if ch == "#" && !inDouble && !inSingle {
                break
            }
            result.append(ch)
        }
        return result
    }

    private static func extractCargoSubDependencyName(from header: String) -> String? {
        let prefixes = ["dependencies.", "dev-dependencies.", "build-dependencies.", "workspace.dependencies."]
        for prefix in prefixes where header.hasPrefix(prefix) {
            let rest = String(header.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if !rest.isEmpty && !rest.contains(".") {
                return rest
            }
        }
        return nil
    }

    private static func sortDependencies(_ specs: [DependencySpec]) -> [DependencySpec] {
        specs.sorted { lhs, rhs in
            if lhs.ecosystem.rawValue != rhs.ecosystem.rawValue {
                return lhs.ecosystem.rawValue < rhs.ecosystem.rawValue
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.version < rhs.version
        }
    }

    private static func extractSummary(from vuln: [String: Any]) -> String {
        if let summary = vuln["summary"] as? String {
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(240))
            }
        }
        if let details = vuln["details"] as? String {
            let firstLine = details
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? ""
            if !firstLine.isEmpty {
                return String(firstLine.prefix(240))
            }
        }
        return ""
    }

    private static func extractSeverity(from vuln: [String: Any]) -> VulnerabilitySeverity {
        if let dbSpecific = vuln["database_specific"] as? [String: Any],
           let rawSev = dbSpecific["severity"] as? String {
            let mapped = mapSeverityLabel(rawSev)
            if mapped != .unknown { return mapped }
        }
        if let ecoSpecific = vuln["ecosystem_specific"] as? [String: Any],
           let rawSev = ecoSpecific["severity"] as? String {
            let mapped = mapSeverityLabel(rawSev)
            if mapped != .unknown { return mapped }
        }
        if let sevList = vuln["severity"] as? [[String: Any]] {
            var highest: VulnerabilitySeverity = .unknown
            for entry in sevList {
                guard let scoreStr = entry["score"] as? String else { continue }
                let candidate = parseCVSSSeverity(scoreStr)
                if candidate > highest {
                    highest = candidate
                }
            }
            if highest != .unknown {
                return highest
            }
        }
        return .unknown
    }

    private static func mapSeverityLabel(_ raw: String) -> VulnerabilitySeverity {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "CRITICAL":
            return .critical
        case "HIGH", "IMPORTANT":
            return .high
        case "MEDIUM", "MODERATE":
            return .medium
        case "LOW":
            return .low
        default:
            return .unknown
        }
    }

    private static func parseCVSSSeverity(_ scoreString: String) -> VulnerabilitySeverity {
        let trimmed = scoreString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let numeric = Double(trimmed), numeric.isFinite {
            if numeric >= 9.0 { return .critical }
            if numeric >= 7.0 { return .high }
            if numeric >= 4.0 { return .medium }
            if numeric > 0.0 { return .low }
            return .unknown
        }
        let upper = trimmed.uppercased()
        guard upper.hasPrefix("CVSS:3") || upper.hasPrefix("CVSS:4") else {
            return mapSeverityLabel(trimmed)
        }
        // Heuristic severity classification for CVSS v3/v4 vector strings when numeric score is omitted
        let parts = upper.split(separator: "/")
        var metrics: [String: String] = [:]
        for part in parts.dropFirst() {
            let kv = part.split(separator: ":", maxSplits: 1)
            if kv.count == 2 {
                metrics[String(kv[0])] = String(kv[1])
            }
        }
        let highImpactCount = ["C", "I", "A", "VC", "VI", "VA"].filter { metrics[$0] == "H" }.count
        let isNetwork = metrics["AV"] == "N"
        let isNoPriv = metrics["PR"] == "N"
        let isLowComplexity = metrics["AC"] == "L"
        if isNetwork && isNoPriv && highImpactCount >= 2 && isLowComplexity {
            return .critical
        }
        if highImpactCount >= 1 && (isNetwork || highImpactCount >= 2) {
            return .high
        }
        if highImpactCount >= 1 || metrics["C"] == "L" || metrics["I"] == "L" || metrics["A"] == "L" {
            return .medium
        }
        return .low
    }

    private static func extractFixedVersion(
        from vuln: [String: Any],
        packageName: String
    ) -> String? {
        guard let affectedList = vuln["affected"] as? [[String: Any]] else { return nil }
        var fallbackFixed: String?

        for affected in affectedList {
            let pkgMatches: Bool = {
                guard let pkg = affected["package"] as? [String: Any],
                      let name = pkg["name"] as? String else {
                    return true
                }
                return name.caseInsensitiveCompare(packageName) == .orderedSame
            }()
            guard let ranges = affected["ranges"] as? [[String: Any]] else { continue }
            for range in ranges {
                guard let events = range["events"] as? [[String: Any]] else { continue }
                for event in events {
                    if let fixed = event["fixed"] as? String {
                        let cleaned = fixed.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { continue }
                        if pkgMatches {
                            return cleaned
                        }
                        if fallbackFixed == nil {
                            fallbackFixed = cleaned
                        }
                    }
                }
            }
        }
        return fallbackFixed
    }

    private static func extractAdvisoryURL(
        from vuln: [String: Any],
        advisoryID: String
    ) -> String? {
        if let refs = vuln["references"] as? [[String: Any]] {
            let preferredTypes = ["ADVISORY", "WEB", "REPORT", "FIX"]
            for pref in preferredTypes {
                for ref in refs {
                    let refType = (ref["type"] as? String)?.uppercased() ?? ""
                    if refType == pref,
                       let urlStr = ref["url"] as? String,
                       isSafeHTTPSAdvisoryURL(urlStr) {
                        return urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
            for ref in refs {
                if let urlStr = ref["url"] as? String,
                   isSafeHTTPSAdvisoryURL(urlStr) {
                    return urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if !advisoryID.contains(".."), let regex = SecurityCoreRegex.safeAdvisoryID {
            let ns = advisoryID as NSString
            if regex.firstMatch(in: advisoryID, options: [], range: NSRange(location: 0, length: ns.length)) != nil {
                return "https://osv.dev/vulnerability/\(advisoryID)"
            }
        }
        return nil
    }
}

// MARK: - #34 Cross-Device Settings Sync
