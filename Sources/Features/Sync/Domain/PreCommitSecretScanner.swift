import Foundation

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
                        // A localization entry translating its own label is not a credential.
                        // Provider-specific rules and other values still undergo full checks.
                        if relativePath.lowercased().hasSuffix(".strings"),
                           trimmedLine.hasPrefix("\""), trimmedLine.hasSuffix(";"),
                           secret == keyName { continue }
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
