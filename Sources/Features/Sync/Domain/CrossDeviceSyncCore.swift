import Foundation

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
