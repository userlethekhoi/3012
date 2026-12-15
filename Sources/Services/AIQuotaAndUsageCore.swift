import Foundation

// MARK: - Provider Quota Policy & Rolling Windows (1h / 5h / 24h / 7d)

public enum AIQuotaWindowKind: String, Codable, Equatable, Sendable {
    case oneHour = "1h"
    case fiveHours = "5h"
    case oneDay = "24h"
    case sevenDays = "7d"

    public var durationSeconds: TimeInterval {
        switch self {
        case .oneHour: return 3_600
        case .fiveHours: return 18_000
        case .oneDay: return 86_400
        case .sevenDays: return 604_800
        }
    }

    public func localizedLabel(isVietnamese: Bool) -> String {
        switch self {
        case .oneHour: return isVietnamese ? "Hạn mức giờ (1h)" : "Hourly Limit (1h)"
        case .fiveHours: return isVietnamese ? "Hạn mức phiên (5h)" : "5-Hour Window"
        case .oneDay: return isVietnamese ? "Hạn mức ngày (24h)" : "Daily Limit (24h)"
        case .sevenDays: return isVietnamese ? "Hạn mức tuần (7d)" : "Weekly Limit (7d)"
        }
    }

    public func shortLabel(isVietnamese: Bool) -> String {
        switch self {
        case .oneHour: return isVietnamese ? "Giờ (1h)" : "1h"
        case .fiveHours: return isVietnamese ? "Phiên 5h" : "5h"
        case .oneDay: return isVietnamese ? "Ngày" : "24h"
        case .sevenDays: return isVietnamese ? "Tuần (7d)" : "7d"
        }
    }
}

public struct AIProviderQuotaPolicy: Codable, Equatable, Sendable {
    public let planTitle: String
    public let primaryWindow: AIQuotaWindowKind
    public let primaryRequestLimit: Int?
    public let primaryTokenLimit: Int?
    public let weeklyRequestLimit: Int?
    public let weeklyTokenLimit: Int?
    public let isUnlimitedLocal: Bool

    public init(
        planTitle: String,
        primaryWindow: AIQuotaWindowKind,
        primaryRequestLimit: Int?,
        primaryTokenLimit: Int?,
        weeklyRequestLimit: Int?,
        weeklyTokenLimit: Int?,
        isUnlimitedLocal: Bool = false
    ) {
        self.planTitle = planTitle
        self.primaryWindow = primaryWindow
        self.primaryRequestLimit = primaryRequestLimit
        self.primaryTokenLimit = primaryTokenLimit
        self.weeklyRequestLimit = weeklyRequestLimit
        self.weeklyTokenLimit = weeklyTokenLimit
        self.isUnlimitedLocal = isUnlimitedLocal
    }
}

/// Live server-reported rate-limit headers (OpenAI, ChatGPT/Codex 5h+7d, Anthropic, Gemini, OpenRouter, Kilo).
public struct AIRateLimitHeaderSnapshot: Codable, Equatable, Sendable {
    public let accountKey: String
    public let capturedAt: TimeInterval
    public let primaryWindow: AIQuotaWindowKind?
    public let primaryUsedPercent: Double?
    public let primaryRemainingRequests: Int?
    public let primaryLimitRequests: Int?
    public let primaryRemainingTokens: Int?
    public let primaryLimitTokens: Int?
    public let primaryResetAt: TimeInterval?
    public let weeklyUsedPercent: Double?
    public let weeklyResetAt: TimeInterval?
    public let retryAfterSeconds: TimeInterval?

    public init(
        accountKey: String,
        capturedAt: TimeInterval,
        primaryWindow: AIQuotaWindowKind? = nil,
        primaryUsedPercent: Double? = nil,
        primaryRemainingRequests: Int? = nil,
        primaryLimitRequests: Int? = nil,
        primaryRemainingTokens: Int? = nil,
        primaryLimitTokens: Int? = nil,
        primaryResetAt: TimeInterval? = nil,
        weeklyUsedPercent: Double? = nil,
        weeklyResetAt: TimeInterval? = nil,
        retryAfterSeconds: TimeInterval? = nil
    ) {
        self.accountKey = accountKey
        self.capturedAt = capturedAt
        self.primaryWindow = primaryWindow
        self.primaryUsedPercent = primaryUsedPercent
        self.primaryRemainingRequests = primaryRemainingRequests
        self.primaryLimitRequests = primaryLimitRequests
        self.primaryRemainingTokens = primaryRemainingTokens
        self.primaryLimitTokens = primaryLimitTokens
        self.primaryResetAt = primaryResetAt
        self.weeklyUsedPercent = weeklyUsedPercent
        self.weeklyResetAt = weeklyResetAt
        self.retryAfterSeconds = retryAfterSeconds
    }

    public var hasLiveQuotaData: Bool {
        primaryUsedPercent != nil
            || primaryRemainingRequests != nil
            || primaryLimitRequests != nil
            || primaryRemainingTokens != nil
            || weeklyUsedPercent != nil
            || retryAfterSeconds != nil
    }
}

public struct AIQuotaUsageEvent: Codable, Equatable, Sendable {
    public let timestamp: TimeInterval
    public let accountKey: String
    public let providerName: String
    public let modelID: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedInputTokens: Int

    public init(
        timestamp: TimeInterval,
        accountKey: String,
        providerName: String,
        modelID: String,
        inputTokens: Int,
        outputTokens: Int,
        cachedInputTokens: Int = 0
    ) {
        self.timestamp = timestamp
        self.accountKey = accountKey
        self.providerName = providerName
        self.modelID = modelID
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cachedInputTokens = max(0, cachedInputTokens)
    }

    public var totalTokens: Int {
        inputTokens + outputTokens
    }
}

public struct AIQuotaWindowSummary: Equatable, Sendable {
    public let window: AIQuotaWindowKind
    public let requestsUsed: Int
    public let requestsLimit: Int?
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedInputTokens: Int
    public let tokensLimit: Int?
    public let usedFraction: Double?
    public let resetAt: TimeInterval?
    public let isLiveServerMetric: Bool

    public var totalTokens: Int {
        inputTokens + outputTokens
    }

    public init(
        window: AIQuotaWindowKind,
        requestsUsed: Int,
        requestsLimit: Int?,
        inputTokens: Int,
        outputTokens: Int,
        cachedInputTokens: Int,
        tokensLimit: Int?,
        usedFraction: Double?,
        resetAt: TimeInterval?,
        isLiveServerMetric: Bool
    ) {
        self.window = window
        self.requestsUsed = requestsUsed
        self.requestsLimit = requestsLimit
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.tokensLimit = tokensLimit
        self.usedFraction = usedFraction
        self.resetAt = resetAt
        self.isLiveServerMetric = isLiveServerMetric
    }
}

public struct AIAccountQuotaStatus: Identifiable, Equatable, Sendable {
    public var id: String { accountKey }
    public let accountKey: String
    public let displayName: String
    public let policy: AIProviderQuotaPolicy
    public let primarySummary: AIQuotaWindowSummary
    public let hourlySummary: AIQuotaWindowSummary
    public let weeklySummary: AIQuotaWindowSummary
    public let liveHeaderSnapshot: AIRateLimitHeaderSnapshot?

    public init(
        accountKey: String,
        displayName: String,
        policy: AIProviderQuotaPolicy,
        primarySummary: AIQuotaWindowSummary,
        hourlySummary: AIQuotaWindowSummary,
        weeklySummary: AIQuotaWindowSummary,
        liveHeaderSnapshot: AIRateLimitHeaderSnapshot?
    ) {
        self.accountKey = accountKey
        self.displayName = displayName
        self.policy = policy
        self.primarySummary = primarySummary
        self.hourlySummary = hourlySummary
        self.weeklySummary = weeklySummary
        self.liveHeaderSnapshot = liveHeaderSnapshot
    }
}

public struct AIQuotaLedgerPayload: Codable, Equatable, Sendable {
    public var events: [AIQuotaUsageEvent]
    public var liveSnapshots: [String: AIRateLimitHeaderSnapshot]

    public init(
        events: [AIQuotaUsageEvent] = [],
        liveSnapshots: [String: AIRateLimitHeaderSnapshot] = [:]
    ) {
        self.events = events
        self.liveSnapshots = liveSnapshots
    }
}

// MARK: - Core Engine (Pure Foundation)

public enum AIQuotaAndUsageCore {
    public static let maxRetainedEvents = 1_200
    public static let maxRetentionSeconds: TimeInterval = 7 * 86_400 + 3_600
    public static let maxResetDeltaSeconds: TimeInterval = 366 * 86_400

    /// Stable isolation key separating each provider profile AND ChatGPT Personal vs Business workspace.
    public static func accountKey(
        profileID: UUID,
        presetID: String,
        localAccountID: UUID? = nil,
        localWorkspaceID: String? = nil
    ) -> String {
        if let acct = localAccountID {
            let ws = (localWorkspaceID ?? "default").trimmingCharacters(in: .whitespacesAndNewlines)
            return "local:\(acct.uuidString.lowercased()):\(ws.isEmpty ? "default" : ws.lowercased())"
        }
        return "profile:\(profileID.uuidString.lowercased()):\(presetID.lowercased())"
    }

    /// Selects realistic hourly/5h/daily & weekly quota policies tailored to each AI provider & subscription plan.
    public static func defaultPolicy(
        presetID: String,
        providerName: String,
        planLabel: String = "",
        isLocalEndpoint: Bool = false
    ) -> AIProviderQuotaPolicy {
        let preset = presetID.lowercased()
        let name = providerName.lowercased()
        let plan = planLabel.lowercased()

        if isLocalEndpoint || preset == "ollama" || preset == "lmstudio" || preset == "apple_on_device" {
            return AIProviderQuotaPolicy(
                planTitle: "Local (No Quota)",
                primaryWindow: .oneHour,
                primaryRequestLimit: nil,
                primaryTokenLimit: nil,
                weeklyRequestLimit: nil,
                weeklyTokenLimit: nil,
                isUnlimitedLocal: true
            )
        }

        if preset == "builtin_free_ai" || preset == "kilo-gateway" || name.contains("kilo") {
            return AIProviderQuotaPolicy(
                planTitle: "Kilo Free (0 Key)",
                primaryWindow: .oneHour,
                primaryRequestLimit: 200,
                primaryTokenLimit: nil,
                weeklyRequestLimit: 3_000,
                weeklyTokenLimit: nil
            )
        }

        if preset == "ai_horde_free" || preset == "ai-horde" || name.contains("horde") {
            return AIProviderQuotaPolicy(
                planTitle: "AI Horde Community",
                primaryWindow: .oneHour,
                primaryRequestLimit: 60,
                primaryTokenLimit: nil,
                weeklyRequestLimit: 1_000,
                weeklyTokenLimit: nil
            )
        }

        if preset.contains("chatgpt") || preset.contains("codex") || name.contains("chatgpt") || name.contains("codex") {
            if plan.contains("business") || plan.contains("team") || plan.contains("enterprise") || plan.contains("edu") {
                return AIProviderQuotaPolicy(
                    planTitle: "ChatGPT Business",
                    primaryWindow: .fiveHours,
                    primaryRequestLimit: 160,
                    primaryTokenLimit: nil,
                    weeklyRequestLimit: 1_600,
                    weeklyTokenLimit: nil
                )
            }
            if plan.contains("pro") {
                return AIProviderQuotaPolicy(
                    planTitle: "ChatGPT Pro",
                    primaryWindow: .fiveHours,
                    primaryRequestLimit: 500,
                    primaryTokenLimit: nil,
                    weeklyRequestLimit: 5_000,
                    weeklyTokenLimit: nil
                )
            }
            if plan.contains("plus") {
                return AIProviderQuotaPolicy(
                    planTitle: "ChatGPT Plus",
                    primaryWindow: .fiveHours,
                    primaryRequestLimit: 80,
                    primaryTokenLimit: nil,
                    weeklyRequestLimit: 800,
                    weeklyTokenLimit: nil
                )
            }
            return AIProviderQuotaPolicy(
                planTitle: "ChatGPT Account",
                primaryWindow: .fiveHours,
                primaryRequestLimit: 40,
                primaryTokenLimit: nil,
                weeklyRequestLimit: 400,
                weeklyTokenLimit: nil
            )
        }

        if preset.contains("copilot") || name.contains("copilot") {
            return AIProviderQuotaPolicy(
                planTitle: "GitHub Copilot",
                primaryWindow: .oneHour,
                primaryRequestLimit: 120,
                primaryTokenLimit: nil,
                weeklyRequestLimit: 1_000,
                weeklyTokenLimit: nil
            )
        }

        if preset.contains("claude") || preset.contains("anthropic") || name.contains("claude") {
            return AIProviderQuotaPolicy(
                planTitle: plan.isEmpty ? "Anthropic Claude" : planLabel,
                primaryWindow: .fiveHours,
                primaryRequestLimit: 100,
                primaryTokenLimit: 2_000_000,
                weeklyRequestLimit: 1_200,
                weeklyTokenLimit: 15_000_000
            )
        }

        if preset.contains("gemini") || name.contains("gemini") {
            return AIProviderQuotaPolicy(
                planTitle: plan.isEmpty ? "Google Gemini" : planLabel,
                primaryWindow: .oneDay,
                primaryRequestLimit: 250,
                primaryTokenLimit: 2_000_000,
                weeklyRequestLimit: 1_750,
                weeklyTokenLimit: 14_000_000
            )
        }

        if preset == "openrouter_free" || name.contains("openrouter") {
            let isFree = preset.contains("free") || plan.contains("free")
            return AIProviderQuotaPolicy(
                planTitle: isFree ? "OpenRouter Free" : "OpenRouter",
                primaryWindow: .oneDay,
                primaryRequestLimit: isFree ? 50 : 500,
                primaryTokenLimit: nil,
                weeklyRequestLimit: isFree ? 350 : 3_500,
                weeklyTokenLimit: nil
            )
        }

        if preset == "github_models" {
            return AIProviderQuotaPolicy(
                planTitle: "GitHub Models Free",
                primaryWindow: .oneDay,
                primaryRequestLimit: 150,
                primaryTokenLimit: nil,
                weeklyRequestLimit: 1_050,
                weeklyTokenLimit: nil
            )
        }

        if preset == "groq" || preset == "cerebras" {
            return AIProviderQuotaPolicy(
                planTitle: preset == "groq" ? "Groq Free Tier" : "Cerebras Free Tier",
                primaryWindow: .oneDay,
                primaryRequestLimit: 1_000,
                primaryTokenLimit: 1_000_000,
                weeklyRequestLimit: 7_000,
                weeklyTokenLimit: 7_000_000
            )
        }

        return AIProviderQuotaPolicy(
            planTitle: planLabel.isEmpty ? providerName : planLabel,
            primaryWindow: .oneHour,
            primaryRequestLimit: 200,
            primaryTokenLimit: nil,
            weeklyRequestLimit: 3_000,
            weeklyTokenLimit: nil
        )
    }

    /// Parses live HTTP rate-limit headers from OpenAI, ChatGPT/Codex (5h & 7d), Anthropic, OpenRouter, and standard RFC `Retry-After`.
    public static func parseRateLimitHeaders(
        _ headers: [String: String],
        accountKey: String,
        now: TimeInterval
    ) -> AIRateLimitHeaderSnapshot? {
        guard now.isFinite else { return nil }
        var lower: [String: String] = [:]
        lower.reserveCapacity(headers.count)
        for (k, v) in headers {
            lower[k.lowercased()] = v.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func firstInt(_ keys: [String]) -> Int? {
            for k in keys {
                if let raw = lower[k], let val = Int(raw) {
                    return val
                }
            }
            return nil
        }

        func firstDouble(_ keys: [String]) -> Double? {
            for k in keys {
                if let raw = lower[k], let val = Double(raw), val.isFinite, val >= 0 {
                    return val
                }
            }
            return nil
        }

        // 1. ChatGPT / Codex native 5h (primary) & 7d (secondary) percentage headers
        let codexPrimaryPct = firstDouble(["x-codex-primary-used-percent", "x-chatgpt-primary-used-percent"])
        let codexSecondaryPct = firstDouble(["x-codex-secondary-used-percent", "x-chatgpt-secondary-used-percent"])
        let codexPrimaryResetSec = firstDouble(["x-codex-primary-reset-after-seconds", "x-chatgpt-primary-reset-after-seconds"])
        let codexSecondaryResetSec = firstDouble(["x-codex-secondary-reset-after-seconds", "x-chatgpt-secondary-reset-after-seconds"])
        let codexPrimaryWindowMin = firstInt(["x-codex-primary-window-minutes"])

        // 2. OpenAI / Anthropic / OpenRouter standard rate-limit headers
        let limitReq = firstInt([
            "x-ratelimit-limit-requests",
            "anthropic-ratelimit-requests-limit",
            "x-ratelimit-limit"
        ])
        let remReq = firstInt([
            "x-ratelimit-remaining-requests",
            "anthropic-ratelimit-requests-remaining",
            "x-ratelimit-remaining"
        ])
        let limitTok = firstInt([
            "x-ratelimit-limit-tokens",
            "anthropic-ratelimit-tokens-limit",
            "anthropic-ratelimit-input-tokens-limit"
        ])
        let remTok = firstInt([
            "x-ratelimit-remaining-tokens",
            "anthropic-ratelimit-tokens-remaining",
            "anthropic-ratelimit-input-tokens-remaining"
        ])

        let retryAfter = firstDouble(["retry-after"]).map { min(max(0, $0), maxResetDeltaSeconds) }
        var primaryResetAt: TimeInterval? = codexPrimaryResetSec.map { now + min(max(0, $0), maxResetDeltaSeconds) }
        if primaryResetAt == nil {
            let resetRaw = lower["x-ratelimit-reset-requests"]
                ?? lower["anthropic-ratelimit-requests-reset"]
                ?? lower["x-ratelimit-reset-tokens"]
                ?? lower["x-ratelimit-reset"]
            if let resetRaw {
                primaryResetAt = parseResetTimestamp(resetRaw, now: now)
            } else if let retryAfter {
                primaryResetAt = now + retryAfter
            }
        }
        let weeklyResetAt: TimeInterval? = codexSecondaryResetSec.map { now + min(max(0, $0), maxResetDeltaSeconds) }

        var primaryWindow: AIQuotaWindowKind? = nil
        if let mins = codexPrimaryWindowMin {
            if mins >= 1_200 { primaryWindow = .oneDay }
            else if mins >= 240 { primaryWindow = .fiveHours }
            else { primaryWindow = .oneHour }
        } else if codexPrimaryPct != nil {
            primaryWindow = .fiveHours
        }

        let snap = AIRateLimitHeaderSnapshot(
            accountKey: accountKey,
            capturedAt: now,
            primaryWindow: primaryWindow,
            primaryUsedPercent: codexPrimaryPct.map { min(100, max(0, $0)) },
            primaryRemainingRequests: remReq,
            primaryLimitRequests: limitReq,
            primaryRemainingTokens: remTok,
            primaryLimitTokens: limitTok,
            primaryResetAt: primaryResetAt,
            weeklyUsedPercent: codexSecondaryPct.map { min(100, max(0, $0)) },
            weeklyResetAt: weeklyResetAt,
            retryAfterSeconds: retryAfter
        )
        return snap.hasLiveQuotaData ? snap : nil
    }

    /// Parses duration strings like `"1h23m4s"`, `"45s"`, `"2m30s"`, `"500ms"`, UNIX epoch seconds/ms, or ISO-8601 timestamps.
    public static func parseResetTimestamp(_ raw: String, now: TimeInterval) -> TimeInterval? {
        guard now.isFinite else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let maxAllowedReset = now + 366 * 86_400

        // Pure numeric: could be delta seconds, epoch seconds, or epoch ms
        if let num = Double(s) {
            guard num.isFinite && num >= 0 else { return nil }
            let resolved: TimeInterval
            if num > 1_000_000_000_000 {
                resolved = num / 1000.0
            } else if num > 1_600_000_000 {
                resolved = num
            } else {
                resolved = now + num
            }
            guard resolved.isFinite && resolved <= maxAllowedReset else { return nil }
            return resolved
        }

        // ISO-8601 (e.g. Anthropic `2026-12-14T15:30:00Z`)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) {
            let ts = d.timeIntervalSince1970
            return (ts.isFinite && ts <= maxAllowedReset) ? ts : nil
        }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) {
            let ts = d.timeIntervalSince1970
            return (ts.isFinite && ts <= maxAllowedReset) ? ts : nil
        }

        // Go-style duration (e.g. `1h2m3s`, `12m4.5s`, `350ms`)
        var totalSeconds: TimeInterval = 0
        var matchedAny = false
        var invalidNumber = false
        var numBuf = ""
        var unitBuf = ""

        func flushUnit() {
            guard !numBuf.isEmpty else {
                numBuf = ""
                unitBuf = ""
                return
            }
            guard let val = Double(numBuf), val.isFinite, val >= 0 else {
                invalidNumber = true
                numBuf = ""
                unitBuf = ""
                return
            }
            switch unitBuf {
            case "d": totalSeconds += val * 86_400; matchedAny = true
            case "h": totalSeconds += val * 3_600; matchedAny = true
            case "m": totalSeconds += val * 60; matchedAny = true
            case "s": totalSeconds += val; matchedAny = true
            case "ms": totalSeconds += val / 1000.0; matchedAny = true
            default: break
            }
            numBuf = ""
            unitBuf = ""
        }

        for ch in s.lowercased() {
            if ch.isNumber || ch == "." {
                if !unitBuf.isEmpty { flushUnit() }
                numBuf.append(ch)
            } else if ch.isLetter {
                unitBuf.append(ch)
            }
        }
        flushUnit()
        guard matchedAny, !invalidNumber, totalSeconds.isFinite, totalSeconds >= 0 else { return nil }
        let resolved = now + totalSeconds
        guard resolved.isFinite && resolved <= maxAllowedReset else { return nil }
        return resolved
    }

    /// Appends a usage event and prunes stale (>7 days) and excess (>1200) records.
    public static func record(
        event: AIQuotaUsageEvent,
        into payload: inout AIQuotaLedgerPayload,
        now: TimeInterval
    ) {
        payload.events.append(event)
        prune(payload: &payload, now: now)
    }

    public static func recordLiveHeaders(
        _ snapshot: AIRateLimitHeaderSnapshot,
        into payload: inout AIQuotaLedgerPayload,
        now: TimeInterval
    ) {
        payload.liveSnapshots[snapshot.accountKey] = snapshot
        prune(payload: &payload, now: now)
    }

    public static func prune(payload: inout AIQuotaLedgerPayload, now: TimeInterval) {
        let cutoff = now - maxRetentionSeconds
        if payload.events.count > 0 {
            payload.events.removeAll { $0.timestamp < cutoff }
        }
        if payload.events.count > maxRetainedEvents {
            payload.events.removeFirst(payload.events.count - maxRetainedEvents)
        }
        // Retain live snapshots within 24h OR while primary/weekly live windows remain active (bounded by maxResetDeltaSeconds).
        let snapCutoff = now - 86_400
        payload.liveSnapshots = payload.liveSnapshots.filter { _, snap in
            guard snap.capturedAt.isFinite else { return false }
            if snap.capturedAt >= snapCutoff {
                return true
            }
            let maxAllowedReset = snap.capturedAt + maxResetDeltaSeconds
            if let primaryResetAt = snap.primaryResetAt,
               primaryResetAt.isFinite,
               primaryResetAt <= maxAllowedReset,
               primaryResetAt >= now {
                return true
            }
            if snap.weeklyUsedPercent != nil {
                if let weeklyResetAt = snap.weeklyResetAt {
                    if weeklyResetAt.isFinite && weeklyResetAt <= maxAllowedReset && weeklyResetAt >= now {
                        return true
                    }
                } else if now - snap.capturedAt <= AIQuotaWindowKind.sevenDays.durationSeconds {
                    return true
                }
            }
            return false
        }
    }

    /// Computes hourly (1h), primary (1h/5h/24h), and weekly (7d) quota + token summaries for an account.
    public static func summarize(
        accountKey: String,
        displayName: String,
        policy: AIProviderQuotaPolicy,
        payload: AIQuotaLedgerPayload,
        now: TimeInterval
    ) -> AIAccountQuotaStatus {
        let accountEvents = payload.events.filter { $0.accountKey == accountKey }
        let live = payload.liveSnapshots[accountKey]
        let candidatePrimaryWindow = live?.primaryWindow ?? policy.primaryWindow
        let isPrimaryLiveFresh: Bool = {
            guard let live, live.capturedAt.isFinite else { return false }
            if let reset = live.primaryResetAt {
                return reset.isFinite && reset <= live.capturedAt + maxResetDeltaSeconds && reset >= now
            }
            return (now - live.capturedAt) <= candidatePrimaryWindow.durationSeconds
        }()
        let isWeeklyLiveFresh: Bool = {
            guard let live, live.capturedAt.isFinite, live.weeklyUsedPercent != nil else { return false }
            if let reset = live.weeklyResetAt {
                return reset.isFinite && reset <= live.capturedAt + maxResetDeltaSeconds && reset >= now
            }
            return (now - live.capturedAt) <= AIQuotaWindowKind.sevenDays.durationSeconds
        }()
        let activeLive = (isPrimaryLiveFresh || isWeeklyLiveFresh) ? live : nil

        func localWindowSummary(_ kind: AIQuotaWindowKind, reqLimit: Int?, tokLimit: Int?) -> AIQuotaWindowSummary {
            let start = now - kind.durationSeconds
            let matching = accountEvents.filter { $0.timestamp >= start && $0.timestamp <= now + 60 }
            var inTok = 0
            var outTok = 0
            var cacheTok = 0
            var oldestTS: TimeInterval? = nil
            for ev in matching {
                inTok += ev.inputTokens
                outTok += ev.outputTokens
                cacheTok += ev.cachedInputTokens
                if oldestTS == nil || ev.timestamp < oldestTS! {
                    oldestTS = ev.timestamp
                }
            }
            let reqCount = matching.count
            let totalTok = inTok + outTok
            var fraction: Double? = nil
            if let rLim = reqLimit, rLim > 0 {
                fraction = min(1.0, Double(reqCount) / Double(rLim))
            }
            if let tLim = tokLimit, tLim > 0 {
                let tf = min(1.0, Double(totalTok) / Double(tLim))
                fraction = max(fraction ?? 0, tf)
            }
            let resetAt = oldestTS.map { $0 + kind.durationSeconds }
            return AIQuotaWindowSummary(
                window: kind,
                requestsUsed: reqCount,
                requestsLimit: reqLimit,
                inputTokens: inTok,
                outputTokens: outTok,
                cachedInputTokens: cacheTok,
                tokensLimit: tokLimit,
                usedFraction: fraction,
                resetAt: resetAt,
                isLiveServerMetric: false
            )
        }

        let effectivePrimaryWindow = (isPrimaryLiveFresh ? live?.primaryWindow : nil) ?? policy.primaryWindow
        var primary = localWindowSummary(
            effectivePrimaryWindow,
            reqLimit: policy.primaryRequestLimit,
            tokLimit: policy.primaryTokenLimit
        )
        let hourly = localWindowSummary(
            .oneHour,
            reqLimit: policy.primaryWindow == .oneHour ? policy.primaryRequestLimit : nil,
            tokLimit: policy.primaryWindow == .oneHour ? policy.primaryTokenLimit : nil
        )
        var weekly = localWindowSummary(
            .sevenDays,
            reqLimit: policy.weeklyRequestLimit,
            tokLimit: policy.weeklyTokenLimit
        )

        // Overlay authoritative live server headers independently for primary and weekly windows
        if let live, isPrimaryLiveFresh {
            var liveFraction = primary.usedFraction
            var liveReqLimit = primary.requestsLimit
            var liveReqUsed = primary.requestsUsed
            var liveTokLimit = primary.tokensLimit
            var usedServerPrimary = false

            if let pct = live.primaryUsedPercent {
                liveFraction = min(1.0, max(0.0, pct / 100.0))
                usedServerPrimary = true
            }
            if let lim = live.primaryLimitRequests, lim > 0 {
                liveReqLimit = lim
                if let rem = live.primaryRemainingRequests {
                    liveReqUsed = max(0, lim - rem)
                    liveFraction = max(liveFraction ?? 0, min(1.0, Double(liveReqUsed) / Double(lim)))
                    usedServerPrimary = true
                }
            }
            if let limT = live.primaryLimitTokens, limT > 0 {
                liveTokLimit = limT
                if let remT = live.primaryRemainingTokens {
                    let usedT = max(0, limT - remT)
                    liveFraction = max(liveFraction ?? 0, min(1.0, Double(usedT) / Double(limT)))
                    usedServerPrimary = true
                }
            }
            if (live.retryAfterSeconds ?? 0) > 0 || live.primaryRemainingRequests == 0 {
                liveFraction = 1.0
                usedServerPrimary = true
            }
            if usedServerPrimary {
                primary = AIQuotaWindowSummary(
                    window: effectivePrimaryWindow,
                    requestsUsed: liveReqUsed,
                    requestsLimit: liveReqLimit,
                    inputTokens: primary.inputTokens,
                    outputTokens: primary.outputTokens,
                    cachedInputTokens: primary.cachedInputTokens,
                    tokensLimit: liveTokLimit,
                    usedFraction: liveFraction,
                    resetAt: live.primaryResetAt ?? primary.resetAt,
                    isLiveServerMetric: true
                )
            }
        }

        if let live, isWeeklyLiveFresh, let weekPct = live.weeklyUsedPercent {
            weekly = AIQuotaWindowSummary(
                window: .sevenDays,
                requestsUsed: weekly.requestsUsed,
                requestsLimit: weekly.requestsLimit,
                inputTokens: weekly.inputTokens,
                outputTokens: weekly.outputTokens,
                cachedInputTokens: weekly.cachedInputTokens,
                tokensLimit: weekly.tokensLimit,
                usedFraction: min(1.0, max(0.0, weekPct / 100.0)),
                resetAt: live.weeklyResetAt ?? weekly.resetAt,
                isLiveServerMetric: true
            )
        }

        return AIAccountQuotaStatus(
            accountKey: accountKey,
            displayName: displayName,
            policy: policy,
            primarySummary: primary,
            hourlySummary: hourly,
            weeklySummary: weekly,
            liveHeaderSnapshot: activeLive
        )
    }

    public static func formatCompactTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(max(0, count))"
    }

    public static func formatResetCountdown(resetAt: TimeInterval?, now: TimeInterval, isVietnamese: Bool) -> String? {
        guard let resetAt, resetAt.isFinite, now.isFinite else { return nil }
        let rawDelta = resetAt - now
        guard rawDelta.isFinite, rawDelta > 0 else { return nil }
        let delta = Int(min(rawDelta, Double(366 * 86_400)))
        guard delta > 0 else { return nil }
        let days = delta / 86_400
        let hours = (delta % 86_400) / 3_600
        let mins = (delta % 3_600) / 60
        if days > 0 {
            return isVietnamese ? "\(days)ng \(hours)g" : "\(days)d \(hours)h"
        }
        if hours > 0 {
            return isVietnamese ? "\(hours)g \(mins)p" : "\(hours)h \(mins)m"
        }
        if mins > 0 {
            return isVietnamese ? "\(mins)p" : "\(mins)m"
        }
        return isVietnamese ? "<1p" : "<1m"
    }
}
