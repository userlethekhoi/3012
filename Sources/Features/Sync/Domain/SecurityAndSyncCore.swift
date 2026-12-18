import Foundation

// MARK: - Hoisted Regular Expressions (Zero Per-Line Compilation)

enum SecurityCoreRegex {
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

func securityFormatUTCISO8601(_ date: Date) -> String {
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

func securityContainsControlChars(_ value: String) -> Bool {
    for scalar in value.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

func securityContainsWhitespaceOrControl(_ value: String) -> Bool {
    for scalar in value.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
            return true
        }
    }
    return false
}

// MARK: - #32 Pre-Commit Secret Scanner
