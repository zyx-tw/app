import Foundation

/// What an account's usage says of its limits, as Claude Code reads it (`get_usage`'s `rate_limits`): when the
/// whole account may run again, and when each model with a limit of its own may (the plan's weekly Fable share).
/// A limit at 100% holds until its time; one that names no time counts as an hour.
public struct Usage: Equatable, Sendable {
    /// When the whole account runs again; nil when no limit of the account is reached.
    public var all: Date?
    /// When a model runs again, by the name the plan gives it ("Fable"), for each model at its own limit.
    public var models: [String: Date]

    public init(all: Date? = nil, models: [String: Date] = [:]) {
        self.all = all
        self.models = models
    }

    public init(_ limits: [String: Any], now: Date = Date()) {
        var all: Date?
        var models: [String: Date] = [:]
        func reached(_ percent: Any?) -> Bool { ((percent as? NSNumber)?.doubleValue ?? 0) >= 100 }
        func when(_ text: Any?) -> Date { (text as? String).flatMap(Self.time) ?? now.addingTimeInterval(3600) }
        for limit in limits["limits"] as? [[String: Any]] ?? [] where reached(limit["percent"]) {
            let at = when(limit["resets_at"])
            if let model = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String {
                models[model] = max(models[model] ?? at, at)
            } else {
                all = max(all ?? at, at)
            }
        }
        // The keys Claude Code told before `limits`, still sent beside them.
        for key in ["five_hour", "seven_day"] {
            guard let limit = limits[key] as? [String: Any], reached(limit["utilization"]) else { continue }
            let at = when(limit["resets_at"])
            all = max(all ?? at, at)
        }
        for (key, model) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")] {
            guard let limit = limits[key] as? [String: Any], reached(limit["utilization"]) else { continue }
            let at = when(limit["resets_at"])
            models[model] = max(models[model] ?? at, at)
        }
        self.all = all
        self.models = models
    }

    /// Whether `model` (as a conversation names it: "fable", "claude-fable-5-2", or nil for the default) may run
    /// under this account at `now`.
    public func free(for model: String?, at now: Date = Date()) -> Bool {
        if let all, all > now { return false }
        guard let model = model?.lowercased() else { return true }
        return !models.contains { name, until in until > now && model.contains(name.lowercased()) }
    }

    /// When `model` may run under this account: now, or the latest limit that holds it.
    public func lifts(for model: String?, at now: Date = Date()) -> Date? {
        var at = all.flatMap { $0 > now ? $0 : nil }
        if let model = model?.lowercased() {
            for (name, until) in models where until > now && model.contains(name.lowercased()) { at = max(at ?? until, until) }
        }
        return at
    }

    /// A time as Claude Code writes it, `2026-12-10T16:00:00.476355+00:00`: the fraction is dropped.
    public static func time(_ text: String) -> Date? {
        let whole = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: whole)
    }
}
