import Foundation

/// App update metadata returned by 3012 Cloud (`GET /v1/bootstrap`).
public struct CloudAppUpdateInfo: Codable, Equatable, Sendable {
    public let version: String
    public let buildNumber: Int
    public let minSupportedBuild: Int
    public let forceUpdate: Bool
    public let updateAvailable: Bool
    public let changelogVI: String
    public let changelogEN: String
    public let downloadURL: String
    public let releasePageURL: String
    public let sha256: String
    public let publishedAt: String

    public init(
        version: String,
        buildNumber: Int,
        minSupportedBuild: Int,
        forceUpdate: Bool,
        updateAvailable: Bool,
        changelogVI: String,
        changelogEN: String,
        downloadURL: String,
        releasePageURL: String,
        sha256: String,
        publishedAt: String
    ) {
        self.version = version
        self.buildNumber = buildNumber
        self.minSupportedBuild = minSupportedBuild
        self.forceUpdate = forceUpdate
        self.updateAvailable = updateAvailable
        self.changelogVI = changelogVI
        self.changelogEN = changelogEN
        self.downloadURL = downloadURL
        self.releasePageURL = releasePageURL
        self.sha256 = sha256
        self.publishedAt = publishedAt
    }

    public var primaryActionURL: URL? {
        if CloudBootstrapCore.isStrictPublicHTTPSURL(downloadURL),
           let url = URL(string: downloadURL) {
            return url
        }
        if CloudBootstrapCore.isStrictPublicHTTPSURL(releasePageURL),
           let url = URL(string: releasePageURL) {
            return url
        }
        return nil
    }

    public func localizedChangelog(isVietnamese: Bool) -> String {
        if isVietnamese {
            return changelogVI.isEmpty ? changelogEN : changelogVI
        }
        return changelogEN.isEmpty ? changelogVI : changelogEN
    }
}

/// Optional notice banner pushed from 3012 Cloud Control Plane.
public struct CloudAnnouncement: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String
    public let level: String
    public let actionLabel: String
    public let actionURL: String

    public init(
        id: String,
        title: String,
        body: String,
        level: String,
        actionLabel: String,
        actionURL: String
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.level = level
        self.actionLabel = actionLabel
        self.actionURL = actionURL
    }

    public var primaryActionURL: URL? {
        guard CloudBootstrapCore.isStrictPublicHTTPSURL(actionURL) else { return nil }
        return URL(string: actionURL)
    }
}

/// Complete bootstrap snapshot synced from 3012 Cloud (`GET /v1/bootstrap`).
public struct CloudBootstrapSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let source: String
    public let updatedAt: String
    public let providers: [FreeLLMProviderEntry]
    public let appUpdate: CloudAppUpdateInfo?
    public let announcement: CloudAnnouncement?
    public let featureFlags: [String: String]

    public init(
        schemaVersion: Int,
        source: String,
        updatedAt: String,
        providers: [FreeLLMProviderEntry],
        appUpdate: CloudAppUpdateInfo?,
        announcement: CloudAnnouncement?,
        featureFlags: [String: String]
    ) {
        self.schemaVersion = schemaVersion
        self.source = source
        self.updatedAt = updatedAt
        self.providers = providers
        self.appUpdate = appUpdate
        self.announcement = announcement
        self.featureFlags = featureFlags
    }
}

/// Decision computed locally from a `CloudBootstrapSnapshot` and the running app version/build.
public enum CloudUpdateDecision: Equatable, Sendable {
    case upToDate
    case optional(CloudAppUpdateInfo)
    case required(CloudAppUpdateInfo)
}

/// Pure Foundation core for 3012 Cloud remote bootstrap parsing, endpoint validation,
/// and soft/force app update evaluation (zero UIKit/SwiftUI dependencies for cross-platform tests).
public enum CloudBootstrapCore {
    public static let defaultBaseURL = "https://api.3012.kaydus.xyz"
    public static let defaultDistribution = "sideload"
    public static let customBaseURLDefaultsKey = "app3012.cloudBootstrapBaseURL"
    public static let dismissedUpdateBuildDefaultsKey = "app3012.cloudDismissedUpdateBuild"
    public static let dismissedAnnouncementIDDefaultsKey = "app3012.cloudDismissedAnnouncementID"
    public static let cachedBootstrapETagDefaultsKey = "app3012.cloudBootstrapETag.v1"
    public static let cachedBootstrapSnapshotDefaultsKey = "app3012.cloudBootstrapSnapshot.v1"
    public static let cachedBootstrapFetchedAtDefaultsKey = "app3012.cloudBootstrapFetchedAt.v1"

    /// Strict non-template public HTTPS URL check combining `URL(string:)`,
    /// `FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL`, and `AgentToolkitV3Core.isAllowedAgentHTTPURL`.
    public static func isStrictPublicHTTPSURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("{"),
              !trimmed.contains("}"),
              let parsed = URL(string: trimmed),
              parsed.scheme?.lowercased() == "https",
              FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL(trimmed),
              AgentToolkitV3Core.isAllowedAgentHTTPURL(trimmed, allowedLiveServerPort: nil) else {
            return false
        }
        return true
    }

    /// Normalizes a user-supplied or default 3012 Cloud API origin, falling back to `defaultBaseURL`
    /// whenever the input is empty or fails strict public HTTPS validation.
    public static func normalizedBaseURL(_ raw: String?) -> String {
        guard let raw else { return defaultBaseURL }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard isValidCustomBaseURL(trimmed) else {
            return defaultBaseURL
        }
        return trimmed
    }

    /// Validates whether a user-entered Cloud API URL is acceptable to save.
    public static func isValidCustomBaseURL(_ raw: String) -> Bool {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard isStrictPublicHTTPSURL(trimmed),
              let components = URLComponents(string: trimmed),
              components.query == nil,
              components.fragment == nil else {
            return false
        }
        return true
    }

    /// Builds `<baseURL>/v1/bootstrap?v=<version>&build=<build>&dist=<distribution>`.
    public static func bootstrapURL(
        baseURL: String?,
        currentVersion: String,
        currentBuild: Int,
        distribution: String = defaultDistribution
    ) -> URL? {
        let origin = normalizedBaseURL(baseURL)
        guard var components = URLComponents(string: origin) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/v1/bootstrap"
        let safeVersion = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBuild = max(0, currentBuild)
        let safeDist = distribution.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowedDists: Set<String> = ["sideload", "testflight", "appstore"]
        let finalDist = allowedDists.contains(safeDist) ? safeDist : defaultDistribution
        components.queryItems = [
            URLQueryItem(name: "v", value: safeVersion.isEmpty ? "0.0.0" : safeVersion),
            URLQueryItem(name: "build", value: String(safeBuild)),
            URLQueryItem(name: "dist", value: finalDist)
        ]
        guard let url = components.url,
              isStrictPublicHTTPSURL(url.absoluteString) else {
            return nil
        }
        return url
    }

    /// Parses the JSON body of `GET /v1/bootstrap` with strict Darwin/Linux JSON type checks.
    public static func parseBootstrapJSON(_ data: Data) -> CloudBootstrapSnapshot? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let schemaVersion: Int
        let rawSchemaVersion = root["schema_version"] ?? root["schemaVersion"]
        if rawSchemaVersion == nil || rawSchemaVersion is NSNull {
            schemaVersion = 1
        } else if let parsedVersion = strictInt(rawSchemaVersion) {
            schemaVersion = parsedVersion
        } else {
            return nil
        }
        guard schemaVersion >= 1 && schemaVersion <= 10 else {
            return nil
        }
        let source = strictString(root["source"])
        let updatedAt = strictString(root["updated_at"] ?? root["updatedAt"])

        var providers: [FreeLLMProviderEntry] = []
        if let rawProviders = root["providers"] as? [[String: Any]] {
            providers = parseProviders(rawProviders)
        }

        let appUpdate: CloudAppUpdateInfo?
        if let rawUpdate = root["app_update"] as? [String: Any] {
            appUpdate = parseAppUpdate(rawUpdate)
        } else {
            appUpdate = nil
        }

        let announcement: CloudAnnouncement?
        if let rawAnnouncement = root["announcement"] as? [String: Any] {
            announcement = parseAnnouncement(rawAnnouncement)
        } else {
            announcement = nil
        }

        var featureFlags: [String: String] = [:]
        if let rawFlags = root["feature_flags"] as? [String: Any] {
            for (key, value) in rawFlags {
                let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanKey.isEmpty else { continue }
                if let str = flagStringValue(value) {
                    featureFlags[cleanKey] = str
                }
            }
        }

        // Require at least recognizable bootstrap content so arbitrary unrelated JSON is rejected.
        let hasBootstrapShape = !source.isEmpty
            || root["providers"] is [[String: Any]]
            || appUpdate != nil
            || announcement != nil
        guard hasBootstrapShape else {
            return nil
        }

        return CloudBootstrapSnapshot(
            schemaVersion: schemaVersion,
            source: source.isEmpty ? "3012-cloud" : source,
            updatedAt: updatedAt,
            providers: providers,
            appUpdate: appUpdate,
            announcement: announcement,
            featureFlags: featureFlags
        )
    }

    /// Evaluates whether the running app should display an optional update banner, a mandatory update
    /// prompt, or stay quiet (`.upToDate`). Local version/build checks always guard stale cached payloads.
    public static func evaluateUpdate(
        snapshot: CloudBootstrapSnapshot,
        currentVersion: String,
        currentBuild: Int,
        dismissedBuild: Int?
    ) -> CloudUpdateDecision {
        guard let update = snapshot.appUpdate, update.primaryActionURL != nil else {
            return .upToDate
        }
        let safeCurrentBuild = max(0, currentBuild)
        let isBuildNewer = update.buildNumber > safeCurrentBuild
        let isVersionNewer = update.buildNumber == safeCurrentBuild
            && compareSemver(update.version, currentVersion) > 0
        let isNewer = isBuildNewer || isVersionNewer
        guard isNewer else {
            return .upToDate
        }
        let belowMinimum = update.minSupportedBuild > 0 && safeCurrentBuild < update.minSupportedBuild
        let isMandatory = belowMinimum || update.forceUpdate

        if isMandatory {
            return .required(update)
        }
        if let dismissedBuild, dismissedBuild == update.buildNumber {
            return .upToDate
        }
        return .optional(update)
    }

    /// Compares dot-separated semantic versions (`"9.15.0"` vs `"9.14.0"`), ignoring leading `"v"`
    /// and any `-prerelease` or `+metadata` suffixes. Returns `-1`, `0`, or `1`.
    public static func compareSemver(_ lhs: String, _ rhs: String) -> Int {
        let a = parseSemverTuple(lhs)
        let b = parseSemverTuple(rhs)
        if a.0 != b.0 { return a.0 < b.0 ? -1 : 1 }
        if a.1 != b.1 { return a.1 < b.1 ? -1 : 1 }
        if a.2 != b.2 { return a.2 < b.2 ? -1 : 1 }
        return 0
    }

    // MARK: - Private Parsers

    private static func parseProviders(_ rawProviders: [[String: Any]]) -> [FreeLLMProviderEntry] {
        var entries: [FreeLLMProviderEntry] = []
        var seenSlugs: Set<String> = []

        for raw in rawProviders {
            let rawSlug = firstNonEmpty([strictString(raw["slug"]), strictString(raw["id"])]).lowercased()
            guard !rawSlug.isEmpty, seenSlugs.insert(rawSlug).inserted else { continue }

            let openaiCompatible = strictBool(raw["openai_compatible"] ?? raw["openaiCompatible"]) ?? false
            guard openaiCompatible else { continue }

            let rawBaseURL = firstNonEmpty([
                strictString(raw["openai_base_url"]),
                strictString(raw["base_url"]),
                strictString(raw["baseURL"])
            ])
            let normalizedBase = trimTrailingSlashes(rawBaseURL)
            let hasTemplateURL = normalizedBase.contains("{") || normalizedBase.contains("}")
            if hasTemplateURL {
                guard FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL(normalizedBase) else { continue }
            } else {
                guard isStrictPublicHTTPSURL(normalizedBase) else { continue }
            }

            let rawName = strictString(raw["name"])
            let displayName = rawName.isEmpty ? rawSlug : rawName

            let rawSignup = firstNonEmpty([
                strictString(raw["signup_requirement"]),
                strictString(raw["signupRequirement"]),
                strictString(raw["signup"])
            ]).lowercased()
            let signupRequirement = rawSignup.isEmpty ? "registration" : rawSignup

            let explicitKeyless = strictBool(raw["keyless_anonymous"] ?? raw["keylessAnonymous"])
            let rawAnon = raw["anonymous_key"] ?? raw["anonymousKey"]
            let parsedAnonKey: String?
            let hasAnonField: Bool
            if let str = rawAnon as? String {
                hasAnonField = true
                parsedAnonKey = str
            } else {
                hasAnonField = false
                parsedAnonKey = nil
            }

            let isKeyless: Bool
            if let explicit = explicitKeyless {
                isKeyless = !hasTemplateURL && explicit
            } else {
                isKeyless = !hasTemplateURL && (hasAnonField || (rawSlug == "ai-horde" && signupRequirement == "no"))
            }

            let verified = strictBool(raw["verified"]) ?? false
            let rateLimit = firstNonEmpty([strictString(raw["rate_limit"]), strictString(raw["rateLimit"])])
            let dailyLimit = firstNonEmpty([strictString(raw["daily_limit"]), strictString(raw["dailyLimit"])])
            let websiteURL = safeHTTPSLink(firstNonEmpty([
                strictString(raw["website"]),
                strictString(raw["website_url"]),
                strictString(raw["websiteURL"])
            ]))
            let keyHelpURL = safeHTTPSLink(firstNonEmpty([
                strictString(raw["key_help_url"]),
                strictString(raw["keyHelpURL"]),
                strictString(raw["key_url"]),
                strictString(raw["docs_url"])
            ]))
            let models = parseModelIDs(raw["models"])

            entries.append(FreeLLMProviderEntry(
                id: rawSlug,
                name: displayName,
                baseURL: normalizedBase,
                signupRequirement: signupRequirement,
                isKeylessAnonymous: isKeyless,
                anonymousKey: isKeyless ? (parsedAnonKey ?? "") : nil,
                verified: verified,
                openaiCompatible: openaiCompatible,
                rateLimit: rateLimit,
                dailyLimit: dailyLimit,
                models: models,
                websiteURL: websiteURL,
                keyHelpURL: keyHelpURL
            ))
        }

        return entries.sorted { a, b in
            let ra = providerSortRank(a)
            let rb = providerSortRank(b)
            if ra != rb { return ra < rb }
            let na = a.name.lowercased()
            let nb = b.name.lowercased()
            if na != nb { return na < nb }
            return a.id < b.id
        }
    }

    private static func providerSortRank(_ entry: FreeLLMProviderEntry) -> Int {
        if entry.requiresNoKeyOrSignup && entry.verified {
            if entry.id == "kilo-gateway" { return 0 }
            if entry.id == "ai-horde" { return 1 }
            return 2
        }
        if entry.requiresNoKeyOrSignup { return 3 }
        if entry.verified && entry.isNoCardRequired { return 4 }
        if entry.isNoCardRequired { return 5 }
        return 6
    }

    private static func parseAppUpdate(_ raw: [String: Any]) -> CloudAppUpdateInfo? {
        let version = strictString(raw["version"])
        guard !version.isEmpty else { return nil }
        guard let buildNumber = strictInt(raw["build_number"] ?? raw["buildNumber"]),
              buildNumber > 0 else {
            return nil
        }
        let minSupported = max(0, strictInt(raw["min_supported_build"] ?? raw["minSupportedBuild"]) ?? 0)
        let forceUpdate = strictBool(raw["force_update"] ?? raw["forceUpdate"]) ?? false
        let updateAvailable = strictBool(raw["update_available"] ?? raw["updateAvailable"]) ?? false
        let changelogVI = strictString(raw["changelog_vi"] ?? raw["changelogVI"])
        let changelogEN = strictString(raw["changelog_en"] ?? raw["changelogEN"])
        let downloadURL = safeHTTPSLink(strictString(raw["download_url"] ?? raw["downloadURL"]))
        let releasePageURL = safeHTTPSLink(strictString(raw["release_page_url"] ?? raw["releasePageURL"]))
        // Reject releases with no safe public HTTPS destination (blocks http/javascript/private-IP links).
        guard !downloadURL.isEmpty || !releasePageURL.isEmpty else {
            return nil
        }
        let sha256 = strictString(raw["sha256"])
        let publishedAt = strictString(raw["published_at"] ?? raw["publishedAt"])

        return CloudAppUpdateInfo(
            version: version,
            buildNumber: buildNumber,
            minSupportedBuild: minSupported,
            forceUpdate: forceUpdate,
            updateAvailable: updateAvailable,
            changelogVI: changelogVI,
            changelogEN: changelogEN,
            downloadURL: downloadURL,
            releasePageURL: releasePageURL,
            sha256: sha256,
            publishedAt: publishedAt
        )
    }

    private static func parseAnnouncement(_ raw: [String: Any]) -> CloudAnnouncement? {
        let id = strictString(raw["id"])
        let title = strictString(raw["title"])
        guard !id.isEmpty, !title.isEmpty else { return nil }
        let body = strictString(raw["body"])
        let rawLevel = strictString(raw["level"]).lowercased()
        let allowedLevels: Set<String> = ["info", "update", "warning", "critical"]
        let level = allowedLevels.contains(rawLevel) ? rawLevel : "info"
        let actionLabel = strictString(raw["action_label"] ?? raw["actionLabel"])
        let actionURL = safeHTTPSLink(strictString(raw["action_url"] ?? raw["actionURL"]))
        return CloudAnnouncement(
            id: id,
            title: title,
            body: body,
            level: level,
            actionLabel: actionLabel,
            actionURL: actionURL
        )
    }

    private static func parseModelIDs(_ value: Any?) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        if let strings = value as? [String] {
            for raw in strings {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, seen.insert(clean).inserted {
                    result.append(clean)
                }
            }
        } else if let objects = value as? [[String: Any]] {
            for obj in objects {
                let candidate = firstNonEmpty([
                    strictString(obj["id"]),
                    strictString(obj["model_id"]),
                    strictString(obj["modelId"]),
                    strictString(obj["name"])
                ])
                if !candidate.isEmpty, seen.insert(candidate).inserted {
                    result.append(candidate)
                }
            }
        }
        return result
    }

    private static func parseSemverTuple(_ raw: String) -> (Int, Int, Int) {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("v") || clean.hasPrefix("V") {
            clean.removeFirst()
        }
        if let dash = clean.firstIndex(of: "-") {
            clean = String(clean[..<dash])
        }
        if let plus = clean.firstIndex(of: "+") {
            clean = String(clean[..<plus])
        }
        let parts = clean.split(separator: ".").map { Int($0) ?? 0 }
        let major = parts.count > 0 ? max(0, parts[0]) : 0
        let minor = parts.count > 1 ? max(0, parts[1]) : 0
        let patch = parts.count > 2 ? max(0, parts[2]) : 0
        return (major, minor, patch)
    }

    private static func safeHTTPSLink(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isStrictPublicHTTPSURL(trimmed) ? trimmed : ""
    }

    private static func trimTrailingSlashes(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func firstNonEmpty(_ candidates: [String]) -> String {
        candidates.first(where: { !$0.isEmpty }) ?? ""
    }

    // MARK: - Strict Darwin/Linux JSON Type Helpers (No NSNumber Bool/Int Coercion)

    private static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    private static func strictBool(_ value: Any?) -> Bool? {
        guard let unwrapped = value, isJSONBool(unwrapped), let b = unwrapped as? Bool else {
            return nil
        }
        return b
    }

    private static func strictInt(_ value: Any?) -> Int? {
        guard let unwrapped = value else { return nil }
        if isJSONBool(unwrapped) { return nil }
        if let i = unwrapped as? Int { return i }
        if let d = unwrapped as? Double, d.isFinite, d.rounded(.towardZero) == d, abs(d) <= 1e15 {
            return Int(d)
        }
        return nil
    }

    private static func strictString(_ value: Any?) -> String {
        guard let str = value as? String else { return "" }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func flagStringValue(_ value: Any) -> String? {
        if let s = value as? String {
            return s
        }
        if isJSONBool(value), let b = value as? Bool {
            return b ? "true" : "false"
        }
        if let i = value as? Int {
            return String(i)
        }
        if let d = value as? Double, d.isFinite {
            return String(d)
        }
        return nil
    }
}
