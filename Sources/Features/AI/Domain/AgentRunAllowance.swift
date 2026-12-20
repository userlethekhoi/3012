import Foundation

/// Per-run estimate. Provider invoices and subscription quotas remain authoritative.
struct AgentRunAllowance {
    let tokens: Int
    let usd: Double
    let rate: Double
    let seconds: Int
    private(set) var spent = 0
    private let started = ProcessInfo.processInfo.systemUptime
    var enabled: Bool { tokens > 0 }
    var ceiling: Int {
        guard usd > 0 else { return tokens }
        guard rate > 0 else { return 0 }
        return Int(min(Double(tokens), usd * 1_000_000 / rate))
    }
    var summary: String {
        let cost = rate > 0 ? String(format: " · ~$%.3f", Double(spent) * rate / 1_000_000) : ""
        func short(_ value: Int) -> String {
            value < 1000 ? String(value) : String(format: "%.1fk", Double(value) / 1000)
        }
        return short(spent) + "/" + short(ceiling) + cost
    }

    init(tokens: Int, usd: Double, rate: Double, seconds: Int) {
        self.tokens = min(5_000_000, max(0, tokens))
        self.usd = usd.isFinite ? max(0, usd) : 0
        self.rate = rate.isFinite ? max(0, rate) : 0
        self.seconds = max(60, min(seconds, 7200))
    }

    static func current(_ active: Bool) -> Self {
        let store = UserDefaults.standard
        let on = active && store.bool(forKey: "3012.agent.allowance")
        return Self(tokens: on ? (store.object(forKey: "3012.agent.tokens") as? Int ?? 100000) : 0,
                    usd: store.double(forKey: "3012.agent.usd"), rate: store.double(forKey: "3012.agent.rate"),
                    seconds: (store.object(forKey: "3012.agent.minutes") as? Int ?? 30).clampedMinutes * 60)
    }

    func allows(input: Int) -> Bool {
        !enabled || (ProcessInfo.processInfo.systemUptime - started < Double(seconds)
            && spent < ceiling && input <= ceiling - spent - 2048)
    }

    mutating func charge(_ input: Int, _ output: Int) {
        for value in [input, output] { spent += min(max(0, value), 100_000_000 - spent) }
    }
}

private extension Int {
    var clampedMinutes: Int { Swift.min(120, Swift.max(1, self)) }
}
