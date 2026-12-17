import Foundation

// MARK: - Hoisted Regular Expressions (Zero Per-Line Compilation)

private enum SecurityCoreRegex {
    static let awsAccessKeyID = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Z0-9])"#,
        options: []
    )
    static let awsSecretAccessKey = try? NSRegularExpression(
        pattern: #"(?i)\b(?:aws_secret_access_key|aws_secret_key|awssecretaccesskey)\b["']?\s*[:=]\s*["']?([A-Za-z0-9/+=]{40})(?![A-Za-z0-9/+=])["']?"#,
        options: []
    )
    static let githubToken = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:ghp_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}|gh[ousr]_[A-Za-z0-9]{36,})(?![A-Za-z0-9_])"#,
        options: []
    )
    static let openAIKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])(?:sk-proj-[A-Za-z0-9_\-]{20,}|sk-[A-Za-z0-9]{20,}T3BlbkFJ[A-Za-z0-9]{20,}|sk-(?!ant-|or-v1-|live_|test_)[A-Za-z0-9]{32,})(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let anthropicKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])sk-ant-(?:api\d{2}-)?[A-Za-z0-9_\-]{20,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let groqKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])gsk_[A-Za-z0-9]{20,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let openRouterKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])sk-or-v1-[A-Za-z0-9]{24,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let googleAPIKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])AIza[0-9A-Za-z_\-]{35}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let stripeSecretKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])(?:sk|rk)_live_[0-9A-Za-z]{16,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let slackToken = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])xox[baprs]-[0-9A-Za-z\-]{10,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let slackWebhook = try? NSRegularExpression(
        pattern: #"https://hooks\.slack\.com/services/T[A-Z0-9]{8,}/B[A-Z0-9]{8,}/[A-Za-z0-9]{20,}"#,
        options: []
    )
    static let discordWebhook = try? NSRegularExpression(
        pattern: #"https://(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks/\d{16,22}/[A-Za-z0-9_\-]{40,}"#,
        options: []
    )
    static let telegramBotToken = try? NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z_\-:])\d{8,11}:AA[A-Za-z0-9_\-]{30,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let pemPrivateKey = try? NSRegularExpression(
        pattern: #"-----BEGIN (?:(?:RSA|EC|DSA|OPENSSH|ENCRYPTED|PGP) )?PRIVATE KEY-----"#,
        options: []
    )
    static let hardcodedJWT = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])eyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let databaseURICreds = try? NSRegularExpression(
        pattern: #"(?i)\b(postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|redis|rediss|amqps?)://([^/\s:@"'`]+):([^\s/"'`]{3,})@([^\s/"'`?#@]+)(?=[/\s"'`?#]|$)"#,
        options: []
    )
    static let sendGridKey = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-\.])SG\.[A-Za-z0-9_\-]{16,}\.[A-Za-z0-9_\-]{16,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let npmToken = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])npm_[A-Za-z0-9]{30,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let pypiToken = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])pypi-(?:AgEIcHlwaS5vcmc[A-Za-z0-9_\-]{20,}|[A-Za-z0-9_\-]{32,})(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let huggingFaceToken = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-])hf_[A-Za-z0-9]{24,}(?![A-Za-z0-9_\-])"#,
        options: []
    )
    static let genericSecretAssignment = try? NSRegularExpression(
        pattern: #"(?i)\b([A-Z0-9_]{0,32}(?:API_?KEY|SECRET_?KEY|ACCESS_?TOKEN|AUTH_?TOKEN|CLIENT_?SECRET|PRIVATE_?KEY|DB_?PASS(?:WORD)?|PASSWORD|PASSWD|WEBHOOK_?SECRET|SIGNING_?SECRET)[A-Z0-9_]{0,32})\b["']?\s*[:=]\s*["']([^"'\r\n]{12,160})["']"#,
        options: []
    )

    // Manifest parser regexes (#33)
    static let reqTxtNameAndSpecs = try? NSRegularExpression(
        pattern: #"^([A-Za-z0-9][A-Za-z0-9._\-]*)(?:\[[^\]]*\])?\s*(.+)$"#,
        options: []
    )
    static let reqTxtClause = try? NSRegularExpression(
        pattern: #"^(===|==|~=|>=)\s*([A-Za-z0-9][A-Za-z0-9._\-+]*)$"#,
        options: []
    )
    static let cargoSimpleDep = try? NSRegularExpression(
        pattern: #"^([A-Za-z0-9_\-]+)\s*=\s*["']([^"']+)["']$"#,
        options: []
    )
    static let cargoInlineTableDep = try? NSRegularExpression(
        pattern: #"^([A-Za-z0-9_\-]+)\s*=\s*\{(.+)\}$"#,
        options: []
    )
    static let cargoInlineVersionField = try? NSRegularExpression(
        pattern: #"\bversion\s*=\s*["']([^"']+)["']"#,
        options: []
    )
    static let cargoInlinePackageField = try? NSRegularExpression(
        pattern: #"\bpackage\s*=\s*["']([^"']+)["']"#,
        options: []
    )
    static let goModRequireSingle = try? NSRegularExpression(
        pattern: #"^require\s+([^\s]+)\s+([^\s]+)"#,
        options: []
    )
    static let goModRequireEntry = try? NSRegularExpression(
        pattern: #"^([^\s\(\)]+)\s+([^\s\(\)]+)"#,
        options: []
    )
    static let safeAdvisoryID = try? NSRegularExpression(
        pattern: #"^[A-Za-z0-9._\-]{3,80}$"#,
        options: []
    )
}

// MARK: - Private Shared Helpers

private func securityFormatUTCISO8601(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
    let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let year = comps.year ?? 1970
    let month = comps.month ?? 1
    let day = comps.day ?? 1
    let hour = comps.hour ?? 0
    let minute = comps.minute ?? 0
    let second = comps.second ?? 0
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", year, month, day, hour, minute, second)
}

private func securityContainsControlChars(_ value: String) -> Bool {
    for scalar in value.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

private func securityContainsWhitespaceOrControl(_ value: String) -> Bool {
    for scalar in value.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
            return true
        }
    }
    return false
}

// MARK: - #32 Pre-Commit Secret Scanner

public enum SecretSeverity: String, CaseIterable, Codable, Equatable, Comparable, Sendable {
    case critical
    case high
    case medium

    private var rank: Int {
        switch self {
        case .medium: return 0
        case .high: return 1
        case .critical: return 2
        }
    }

    public static func < (lhs: SecretSeverity, rhs: SecretSeverity) -> Bool {
        lhs.rank < rhs.rank
    }

    public var badgeTitle: String {
        switch self {
        case .critical: return "CRITICAL"
        case .high: return "HIGH"
        case .medium: return "MEDIUM"
        }
    }
}

public struct SecretFinding: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let ruleID: String
    public let ruleTitle: String
    public let severity: SecretSeverity
    public let relativePath: String
    public let lineNumber: Int
    public let redactedSnippet: String

    public init(
        id: String? = nil,
        ruleID: String,
        ruleTitle: String,
        severity: SecretSeverity,
        relativePath: String,
        lineNumber: Int,
        redactedSnippet: String
    ) {
        self.id = id ?? "\(relativePath):\(lineNumber):\(ruleID)"
        self.ruleID = ruleID
        self.ruleTitle = ruleTitle
        self.severity = severity
        self.relativePath = relativePath
        self.lineNumber = lineNumber
        self.redactedSnippet = redactedSnippet
    }
}

public enum PreCommitSecretScanner {
    private enum MatchFormat {
        case wholeMatch
        case captureGroup(Int)
        case pemHeader
        case databaseURI
        case genericAssignment
    }

    private struct Rule {
        let id: String
        let title: String
        let severity: SecretSeverity
        let regex: NSRegularExpression?
        let format: MatchFormat
        let checkPlaceholder: Bool
    }

    private static let rules: [Rule] = [
        Rule(id: "aws-access-key-id", title: "AWS Access Key ID", severity: .critical, regex: SecurityCoreRegex.awsAccessKeyID, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "aws-secret-access-key", title: "AWS Secret Access Key", severity: .critical, regex: SecurityCoreRegex.awsSecretAccessKey, format: .captureGroup(1), checkPlaceholder: true),
        Rule(id: "github-token", title: "GitHub Access Token", severity: .critical, regex: SecurityCoreRegex.githubToken, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "openai-api-key", title: "OpenAI API Key", severity: .critical, regex: SecurityCoreRegex.openAIKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "anthropic-api-key", title: "Anthropic API Key", severity: .critical, regex: SecurityCoreRegex.anthropicKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "groq-api-key", title: "Groq API Key", severity: .high, regex: SecurityCoreRegex.groqKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "openrouter-api-key", title: "OpenRouter API Key", severity: .high, regex: SecurityCoreRegex.openRouterKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "google-api-key", title: "Google API Key", severity: .high, regex: SecurityCoreRegex.googleAPIKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "stripe-secret-key", title: "Stripe Secret Key", severity: .critical, regex: SecurityCoreRegex.stripeSecretKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "slack-token", title: "Slack API Token", severity: .high, regex: SecurityCoreRegex.slackToken, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "slack-webhook", title: "Slack Webhook URL", severity: .high, regex: SecurityCoreRegex.slackWebhook, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "discord-webhook", title: "Discord Webhook URL", severity: .high, regex: SecurityCoreRegex.discordWebhook, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "telegram-bot-token", title: "Telegram Bot Token", severity: .high, regex: SecurityCoreRegex.telegramBotToken, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "pem-private-key", title: "PEM Private Key Header", severity: .critical, regex: SecurityCoreRegex.pemPrivateKey, format: .pemHeader, checkPlaceholder: false),
        Rule(id: "hardcoded-jwt", title: "Hardcoded JSON Web Token", severity: .medium, regex: SecurityCoreRegex.hardcodedJWT, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "database-uri-credentials", title: "Database URI with Embedded Password", severity: .critical, regex: SecurityCoreRegex.databaseURICreds, format: .databaseURI, checkPlaceholder: true),
        Rule(id: "sendgrid-api-key", title: "SendGrid API Key", severity: .high, regex: SecurityCoreRegex.sendGridKey, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "npm-access-token", title: "NPM Access Token", severity: .high, regex: SecurityCoreRegex.npmToken, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "pypi-api-token", title: "PyPI API Token", severity: .high, regex: SecurityCoreRegex.pypiToken, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "huggingface-token", title: "HuggingFace Access Token", severity: .high, regex: SecurityCoreRegex.huggingFaceToken, format: .wholeMatch, checkPlaceholder: false),
        Rule(id: "generic-secret-assignment", title: "Hardcoded Secret Assignment", severity: .medium, regex: SecurityCoreRegex.genericSecretAssignment, format: .genericAssignment, checkPlaceholder: true)
    ]

    private static let placeholderTokens: [String] = [
        "your_", "your-", "your ", "example", "placeholder", "changeme", "change_me", "change-me",
        "replace_me", "replace-me", "replace_", "dummy", "fake_", "fake-", "sample_", "sample-",
        "redacted", "insert_", "xxxx", "****", "••••", "process.env", "os.environ", "os.getenv",
        "getenv(", "${", "{{", "}}", "<your", "<insert", "<secret", "<token", "<password", "<api",
        "todo", "fixme", "not_set", "unset", "none"
    ]

    public static func redactSecret(_ raw: String) -> String {
        let strippedScalars = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v != 0x0A && v != 0x0D && v != 0x09 && v != 0x00
        }
        let cleaned = String(String.UnicodeScalarView(strippedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > 10 else {
            return "[REDACTED]"
        }
        let asciiScalars = cleaned.unicodeScalars.filter { $0.value >= 0x21 && $0.value <= 0x7E }
        let ascii = String(String.UnicodeScalarView(asciiScalars))
        guard ascii.count > 10 else {
            return "[REDACTED]"
        }
        let leading = String(ascii.prefix(4))
        let trailing = String(ascii.suffix(3))
        return "\(leading)••••\(trailing)"
    }

    private static func isLikelyPlaceholder(_ secretValue: String) -> Bool {
        let trimmed = secretValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()

        // Angle-bracket template placeholders like <API_KEY> or <password>
        if trimmed.hasPrefix("<") && trimmed.hasSuffix(">") {
            return true
        }
        // Env var expansion references like $MY_SECRET
        if trimmed.hasPrefix("$") && !trimmed.contains(" ") {
            return true
        }
        // Natural-language phrases with multiple spaces are usually UI text, not secrets
        if trimmed.filter({ $0 == " " }).count >= 2 {
            return true
        }
        // Exact common demo passwords
        if lower == "password" || lower == "password123" || lower == "secret" || lower == "test1234" {
            return true
        }
        for token in placeholderTokens {
            if lower.contains(token) {
                return true
            }
        }
        // Reject low-entropy repeated characters like "aaaaaaaaaaaa" or "000000000000"
        let distinctChars = Set(trimmed)
        if distinctChars.count < 5 {
            return true
        }
        return false
    }

    private static func rangesOverlap(_ a: NSRange, _ b: NSRange) -> Bool {
        let aEnd = a.location + a.length
        let bEnd = b.location + b.length
        return a.location < bEnd && b.location < aEnd
    }

    public static func scanFile(
        relativePath: String,
        content: String,
        maxFindings: Int = 50
    ) -> [SecretFinding] {
        let limit = max(1, min(maxFindings, 500))
        var findings: [SecretFinding] = []
        var occurrenceCounter = 0

        if AgentContextSecretGuard.isSensitivePath(relativePath) {
            let fileName = (relativePath as NSString).lastPathComponent
            findings.append(SecretFinding(
                id: "\(relativePath):0:sensitive-file-path:\(occurrenceCounter)",
                ruleID: "sensitive-file-path",
                ruleTitle: "Sensitive File Path",
                severity: .high,
                relativePath: relativePath,
                lineNumber: 0,
                redactedSnippet: "Sensitive file path detected: \(fileName)"
            ))
            occurrenceCounter += 1
            if findings.count >= limit {
                return findings
            }
        }

        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let maxLineChars = 16_384

        for (index, rawLine) in lines.enumerated() {
            if findings.count >= limit { break }
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLine.isEmpty { continue }

            let scanLine = rawLine.count > maxLineChars ? String(rawLine.prefix(maxLineChars)) : rawLine
            let nsLine = scanLine as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let lineNo = index + 1

            var matchedSpecificRanges: [NSRange] = []

            for rule in rules {
                if findings.count >= limit { break }
                guard let regex = rule.regex else { continue }
                let matches = regex.matches(in: scanLine, options: [], range: fullRange)
                guard !matches.isEmpty else { continue }

                for match in matches {
                    if findings.count >= limit { break }

                    switch rule.format {
                    case .wholeMatch:
                        let secret = nsLine.substring(with: match.range)
                        if rule.checkPlaceholder && isLikelyPlaceholder(secret) {
                            continue
                        }
                        matchedSpecificRanges.append(match.range)
                        findings.append(SecretFinding(
                            id: "\(relativePath):\(lineNo):\(rule.id):\(occurrenceCounter)",
                            ruleID: rule.id,
                            ruleTitle: rule.title,
                            severity: rule.severity,
                            relativePath: relativePath,
                            lineNumber: lineNo,
                            redactedSnippet: redactSecret(secret)
                        ))
                        occurrenceCounter += 1

                    case .captureGroup(let groupIndex):
                        guard match.numberOfRanges > groupIndex else { continue }
                        let secretRange = match.range(at: groupIndex)
                        guard secretRange.location != NSNotFound else { continue }
                        let secret = nsLine.substring(with: secretRange)
                        if rule.checkPlaceholder && isLikelyPlaceholder(secret) {
                            continue
                        }
                        matchedSpecificRanges.append(match.range)
                        findings.append(SecretFinding(
                            id: "\(relativePath):\(lineNo):\(rule.id):\(occurrenceCounter)",
                            ruleID: rule.id,
                            ruleTitle: rule.title,
                            severity: rule.severity,
                            relativePath: relativePath,
                            lineNumber: lineNo,
                            redactedSnippet: redactSecret(secret)
                        ))
                        occurrenceCounter += 1

                    case .pemHeader:
                        matchedSpecificRanges.append(match.range)
                        findings.append(SecretFinding(
                            id: "\(relativePath):\(lineNo):\(rule.id):\(occurrenceCounter)",
                            ruleID: rule.id,
                            ruleTitle: rule.title,
                            severity: rule.severity,
                            relativePath: relativePath,
                            lineNumber: lineNo,
                            redactedSnippet: "PEM private key block [REDACTED]"
                        ))
                        occurrenceCounter += 1

                    case .databaseURI:
                        guard match.numberOfRanges >= 5 else { continue }
                        let scheme = nsLine.substring(with: match.range(at: 1))
                        let password = nsLine.substring(with: match.range(at: 3))
                        let rawHost = nsLine.substring(with: match.range(at: 4))
                        if rule.checkPlaceholder && isLikelyPlaceholder(password) {
                            continue
                        }
                        matchedSpecificRanges.append(match.range)
                        var cleanHost = rawHost
                        if let qIdx = cleanHost.firstIndex(of: "?") {
                            cleanHost = String(cleanHost[..<qIdx])
                        }
                        if let hIdx = cleanHost.firstIndex(of: "#") {
                            cleanHost = String(cleanHost[..<hIdx])
                        }
                        if let atIdx = cleanHost.lastIndex(of: "@") {
                            cleanHost = String(cleanHost[cleanHost.index(after: atIdx)...])
                        }
                        let safeHost = String(cleanHost.prefix(64))
                        let snippet = "\(scheme)://[USER]:\(redactSecret(password))@\(safeHost)"
                        findings.append(SecretFinding(
                            id: "\(relativePath):\(lineNo):\(rule.id):\(occurrenceCounter)",
                            ruleID: rule.id,
                            ruleTitle: rule.title,
                            severity: rule.severity,
                            relativePath: relativePath,
                            lineNumber: lineNo,
                            redactedSnippet: snippet
                        ))
                        occurrenceCounter += 1

                    case .genericAssignment:
                        guard match.numberOfRanges >= 3 else { continue }
                        let keyName = nsLine.substring(with: match.range(at: 1))
                        let secretRange = match.range(at: 2)
                        guard secretRange.location != NSNotFound else { continue }
                        if matchedSpecificRanges.contains(where: { rangesOverlap($0, secretRange) || rangesOverlap($0, match.range) }) {
                            continue
                        }
                        let secret = nsLine.substring(with: secretRange)
                        if isLikelyPlaceholder(secret) {
                            continue
                        }
                        findings.append(SecretFinding(
                            id: "\(relativePath):\(lineNo):\(rule.id):\(occurrenceCounter)",
                            ruleID: rule.id,
                            ruleTitle: rule.title,
                            severity: rule.severity,
                            relativePath: relativePath,
                            lineNumber: lineNo,
                            redactedSnippet: "\(keyName) = \(redactSecret(secret))"
                        ))
                        occurrenceCounter += 1
                    }
                }
            }
        }

        return sortFindings(findings)
    }

    public static func scanFiles(
        _ files: [(relativePath: String, content: String)],
        maxFindings: Int = 200
    ) -> [SecretFinding] {
        let limit = max(1, min(maxFindings, 1000))
        let ordered = files.sorted {
            $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending
        }
        var all: [SecretFinding] = []
        for file in ordered {
            let remaining = limit - all.count
            if remaining <= 0 { break }
            let fileFindings = scanFile(
                relativePath: file.relativePath,
                content: file.content,
                maxFindings: min(50, remaining)
            )
            all.append(contentsOf: fileFindings)
        }
        return sortFindings(all)
    }

    public static func formatRedactedReport(_ findings: [SecretFinding]) -> String {
        guard !findings.isEmpty else {
            return "Pre-Commit Secret Scan: No secrets detected."
        }
        let sorted = sortFindings(findings)
        let criticalCount = sorted.filter { $0.severity == .critical }.count
        let highCount = sorted.filter { $0.severity == .high }.count
        let mediumCount = sorted.filter { $0.severity == .medium }.count

        var lines: [String] = [
            "Pre-Commit Secret Scan Report (\(sorted.count) finding\(sorted.count == 1 ? "" : "s"))",
            "Summary: Critical=\(criticalCount), High=\(highCount), Medium=\(mediumCount)",
            ""
        ]
        for finding in sorted {
            let location = finding.lineNumber > 0
                ? "\(finding.relativePath):\(finding.lineNumber)"
                : finding.relativePath
            lines.append("[\(finding.severity.badgeTitle)] \(location) — \(finding.ruleTitle) | \(finding.redactedSnippet)")
        }
        return lines.joined(separator: "\n")
    }

    private static func sortFindings(_ findings: [SecretFinding]) -> [SecretFinding] {
        findings.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath < rhs.relativePath
            }
            if lhs.lineNumber != rhs.lineNumber {
                return lhs.lineNumber < rhs.lineNumber
            }
            return lhs.id < rhs.id
        }
    }
}

// MARK: - #33 OSV.dev Dependency CVE Auditor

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

public enum SyncSettingValueType: String, Codable, Equatable, Sendable {
    case string
    case bool
    case int
    case double
}

public struct SyncSettingsBundle: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let settings: [String: String]

    public init(
        schemaVersion: Int,
        exportedAtISO8601: String,
        appVersion: String,
        settings: [String: String]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAtISO8601 = exportedAtISO8601
        self.appVersion = appVersion
        self.settings = settings
    }
}

public struct SyncMergeResult: Equatable, Sendable {
    public let addedKeys: [String]
    public let updatedKeys: [String]
    public let unchangedKeys: [String]
    public let rejectedKeys: [String]
    public let mergedValues: [String: String]

    public init(
        addedKeys: [String],
        updatedKeys: [String],
        unchangedKeys: [String],
        rejectedKeys: [String],
        mergedValues: [String: String]
    ) {
        self.addedKeys = addedKeys
        self.updatedKeys = updatedKeys
        self.unchangedKeys = unchangedKeys
        self.rejectedKeys = rejectedKeys
        self.mergedValues = mergedValues
    }
}

public enum CrossDeviceSyncCore {
    public static let currentSchemaVersion: Int = 1
    public static let maxBundleJSONBytes: Int = 256 * 1024
    public static let maxValueLength: Int = 512

    /// Explicit allowlist of non-secret preference keys paired with their exact scalar storage type.
    public static let allowedKeyTypes: [String: SyncSettingValueType] = [
        // Localization
        "3012.appLanguage": .string,
        // Editor appearance & behavior (EditorThemeModel)
        "3012.themeID": .string,
        "3012.customAccentHex": .string,
        "3012.fontName": .string,
        "3012.fontSize": .double,
        "3012.lineHeight": .double,
        "3012.tabWidth": .int,
        "3012.wordWrap": .bool,
        "3012.showLineNumbers": .bool,
        "3012.showInvisibles": .bool,
        "3012.codeFolding": .bool,
        "3012.codeCompletion": .bool,
        "3012.editor.enableInlineGhostText.v1": .bool,
        "3012.liveDiagnostics": .bool,
        "3012.autoSave": .bool,
        "3012.formatOnSave": .bool,
        "3012.autoIndentReturn": .bool,
        "3012.showBreadcrumbs": .bool,
        "3012.keepServerBg": .bool,
        "3012.compactCodingBar": .bool,
        // Editor Pro Tools (EditorProSettingsKeys)
        "3012.editor.enableStickyScroll": .bool,
        "3012.editor.enableVimQuickBar": .bool,
        "3012.editor.enableThreeFingerTabSwipe": .bool,
        // AI & On-Device Agent non-secret preferences (security/permission policies remain device-local)
        "3012.ai.enableAutoFallback.v1": .bool,
        "3012.ai.dailyBudgetUSD.v1": .double,
        "3012.onDeviceAgent.maxSteps": .int,
        // Local Daemon & Build preferences
        "3012.keepTerminalBg": .bool,
        "3012.daemonAutoRestart": .bool,
        "3012.preventScreenSleep": .bool,
        "3012.theos.buildMode": .string,
        "3012.theos.packageScheme": .string,
        "3012.xtool.buildMode": .string,
        "3012.xtool.stripSignature": .bool,
        // PC Sync non-secret behavior toggles
        "3012.pcsync.autoconnect": .bool,
        "3012.pcsync.autoReconnect": .bool,
        "3012.pcsync.autoSync": .bool
    ]

    public static let allowedNonSecretKeys: Set<String> = Set(CrossDeviceSyncCore.allowedKeyTypes.keys)

    private static let forbiddenSubstrings: [String] = [
        "token", "secret", "password", "passwd", "apikey", "api_key",
        "keychain", "credential", "private", "cert", "p12", "pem",
        "cookie", "session", "auth", "webhook", "sshkey", "passphrase"
    ]

    public static func isForbiddenSecretKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        for sub in forbiddenSubstrings {
            if lower.contains(sub) {
                return true
            }
        }
        return false
    }

    public static func isSafeSyncValue(_ value: String) -> Bool {
        guard value.count <= maxValueLength,
              !value.contains("\0"),
              !securityContainsControlChars(value) else {
            return false
        }
        return PreCommitSecretScanner.scanFile(
            relativePath: "settings.txt",
            content: value,
            maxFindings: 1
        ).isEmpty
    }

    public static func isValidTypedSyncValue(_ value: String, forKey key: String) -> Bool {
        guard let expectedType = allowedKeyTypes[key] else {
            return false
        }
        switch expectedType {
        case .string:
            if key == "3012.customAccentHex" {
                return isValidOptionalHexColor(value)
            }
            return true
        case .bool:
            return value == "true" || value == "false"
        case .int:
            guard let parsed = Int(value) else { return false }
            switch key {
            case "3012.tabWidth":
                return (1...16).contains(parsed)
            case "3012.onDeviceAgent.maxSteps":
                return (2...32).contains(parsed)
            default:
                return true
            }
        case .double:
            guard let parsed = Double(value), parsed.isFinite else { return false }
            switch key {
            case "3012.fontSize":
                return (10.0...28.0).contains(parsed)
            case "3012.lineHeight":
                return (0.8...3.0).contains(parsed)
            case "3012.ai.dailyBudgetUSD.v1":
                return (0.0...1000.0).contains(parsed)
            default:
                return true
            }
        }
    }

    private static func isValidOptionalHexColor(_ raw: String) -> Bool {
        if raw.isEmpty { return true }
        guard raw.hasPrefix("#") else { return false }
        let hex = String(raw.dropFirst())
        guard hex.count == 3 || hex.count == 4 || hex.count == 6 || hex.count == 8 else {
            return false
        }
        return hex.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
        }
    }

    public static func exportBundle(
        from dictionary: [String: String],
        appVersion: String,
        now: Date = Date()
    ) -> (bundle: SyncSettingsBundle, scrubbedCount: Int) {
        var clean: [String: String] = [:]
        var scrubbed = 0

        for (key, value) in dictionary {
            if allowedNonSecretKeys.contains(key)
                && !isForbiddenSecretKey(key)
                && isValidTypedSyncValue(value, forKey: key)
                && isSafeSyncValue(value) {
                clean[key] = value
            } else {
                scrubbed += 1
            }
        }

        let safeAppVersion = String(appVersion.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let bundle = SyncSettingsBundle(
            schemaVersion: currentSchemaVersion,
            exportedAtISO8601: securityFormatUTCISO8601(now),
            appVersion: safeAppVersion.isEmpty ? "unknown" : safeAppVersion,
            settings: clean
        )
        return (bundle, scrubbed)
    }

    public static func encodeBundleJSON(_ bundle: SyncSettingsBundle) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(bundle) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decodeAndValidateBundleJSON(_ json: String) -> SyncSettingsBundle? {
        decodeRawBundleWithRejectionReport(json)?.bundle
    }

    public static func decodeRawBundleWithRejectionReport(
        _ json: String
    ) -> (bundle: SyncSettingsBundle, rejectedKeys: [String])? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              data.count <= maxBundleJSONBytes else {
            return nil
        }
        guard let decoded = try? JSONDecoder().decode(SyncSettingsBundle.self, from: data),
              decoded.schemaVersion == currentSchemaVersion,
              !decoded.exportedAtISO8601.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              decoded.appVersion.count <= 64 else {
            return nil
        }

        var validatedSettings: [String: String] = [:]
        var rejected: [String] = []

        for key in decoded.settings.keys.sorted() {
            let value = decoded.settings[key] ?? ""
            if allowedNonSecretKeys.contains(key)
                && !isForbiddenSecretKey(key)
                && isValidTypedSyncValue(value, forKey: key)
                && isSafeSyncValue(value) {
                validatedSettings[key] = value
            } else {
                rejected.append(key)
            }
        }

        let cleanBundle = SyncSettingsBundle(
            schemaVersion: decoded.schemaVersion,
            exportedAtISO8601: decoded.exportedAtISO8601,
            appVersion: decoded.appVersion,
            settings: validatedSettings
        )
        return (cleanBundle, rejected)
    }

    public static func computeMerge(
        current: [String: String],
        incoming: SyncSettingsBundle
    ) -> SyncMergeResult {
        var added: [String] = []
        var updated: [String] = []
        var unchanged: [String] = []
        var rejected: [String] = []
        var merged = current

        for key in incoming.settings.keys.sorted() {
            let value = incoming.settings[key] ?? ""
            guard allowedNonSecretKeys.contains(key),
                  !isForbiddenSecretKey(key),
                  isValidTypedSyncValue(value, forKey: key),
                  isSafeSyncValue(value) else {
                rejected.append(key)
                continue
            }

            if let existing = current[key] {
                if existing == value {
                    unchanged.append(key)
                } else {
                    updated.append(key)
                    merged[key] = value
                }
            } else {
                added.append(key)
                merged[key] = value
            }
        }

        return SyncMergeResult(
            addedKeys: added,
            updatedKeys: updated,
            unchangedKeys: unchanged,
            rejectedKeys: rejected,
            mergedValues: merged
        )
    }
}
