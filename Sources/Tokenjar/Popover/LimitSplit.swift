import Foundation
import TokenjarCore

/// Which projects and models this Mac spent the current cycle of one limit on, as shares of API-equivalent cost. It is
/// not a split of the provider's percent: use on other Macs and the web adds to that and leaves no local log.
struct LimitSplit: Equatable {
    struct Share: Equatable {
        var name: String
        /// Of the priced cost, 0...1.
        var fraction: Double
    }

    var windowLabel: String
    var start: Date
    /// Largest first, the rest folded into "Other". Empty when no use has a project.
    var projects: [Share]
    var models: [Share]
    /// Display names, sorted.
    var unpricedModels: [String]

    private static let listed = 3
    private static let alertFraction = 0.5

    /// nil when nothing in `rows` has a price above 0.
    static func make(windowLabel: String, start: Date, rows: [PricedUsageRow]) -> LimitSplit? {
        let used = rows.filter { $0.row.requests > 0 }
        let total = used.reduce(0) { $0 + ($1.cost ?? 0) }
        guard total > 0 else { return nil }
        let projects = shares(used, of: total) { $0.project ?? DashboardMath.noProject }
        let unpriced = used.filter { $0.cost == nil && DashboardMath.tokens($0.row) > 0 }.map { DashboardMath.displayName($0.row.model) }
        return LimitSplit(
            windowLabel: windowLabel, start: start,
            projects: projects.map(\.name) == [DashboardMath.noProject] ? [] : projects,
            models: shares(used, of: total) { DashboardMath.displayName($0.model) },
            unpricedModels: Set(unpriced).sorted()
        )
    }

    private static func shares(_ rows: [PricedUsageRow], of total: Double, by name: (DailyUsageRow) -> String) -> [Share] {
        var costs: [String: Double] = [:]
        for row in rows { costs[name(row.row), default: 0] += row.cost ?? 0 }
        let sorted = costs.filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { Share(name: $0.key, fraction: $0.value / total) }
        let rest = sorted.dropFirst(listed)
        guard !rest.isEmpty else { return sorted }
        return sorted.prefix(listed) + [Share(name: "Other", fraction: rest.reduce(0) { $0 + $1.fraction })]
    }

    /// The window the burn-up chart shows when it can be split, else the fullest that can.
    static func window(
        account: AccountConfig, snapshot: UsageSnapshot, sharesLocalSource: Bool, chartWindowID: String?, now: Date
    ) -> UsageWindow? {
        let eligible = PercentWorth.windows(account: account, snapshot: snapshot, sharesLocalSource: sharesLocalSource).filter {
            !$0.notStarted && !$0.hasReset(now: now) && $0.usedPercent >= PercentWorth.floorPercent
        }
        return eligible.first { $0.id == chartWindowID } ?? eligible.max { $0.usedPercent < $1.usedPercent }
    }

    /// One window before the reset, or the last check before an early reset when that is later. A low check the next one
    /// contradicts is no reset. `checkedAt` is when `window` was read: a provider's saved copy can predate `samples`.
    static func cycleStart(of window: UsageWindow, samples: [WindowSample], checkedAt: Date) -> Date? {
        guard let resetsAt = window.resetsAt else { return nil }
        let ownStart = resetsAt.addingTimeInterval(-PercentWorth.cycleLength(of: window)(resetsAt))
        let start = max(ownStart, window.startedAt ?? ownStart)
        let shown = WindowSample(accountID: "", windowID: window.id, timestamp: checkedAt, usedPercent: window.usedPercent, resetsAt: resetsAt)
        let checks = (samples + [shown]).filter { $0.resetsAt != nil }.sorted { $0.timestamp < $1.timestamp }
        let lastReset = checks.indices.dropFirst().last { index in
            checks[index...].prefix(2).allSatisfy { startsCycle($0, after: checks[index - 1], of: window) }
        }
        return lastReset.map { max(start, checks[$0 - 1].timestamp) } ?? start
    }

    /// What the early reset alert counts as a new cycle, or any fall in use with a later reset time.
    private static func startsCycle(_ check: WindowSample, after previous: WindowSample, of window: UsageWindow) -> Bool {
        var reading = window
        reading.usedPercent = check.usedPercent
        reading.resetsAt = check.resetsAt
        if AlertEngine.isNewCycle(reading, previousUsed: previous.usedPercent, previousReset: previous.resetsAt) { return true }
        guard let reset = check.resetsAt, let previousReset = previous.resetsAt else { return false }
        return check.usedPercent < previous.usedPercent && reset.timeIntervalSince(previousReset) > PercentWorth.resetTolerance
    }

    var top: Share? { projects.first ?? models.first }

    /// "web-app is 81% of this Mac's use.", only when one named project made up at least half. nil when some use has no
    /// price: an alert has no room for the note that says so.
    var alertSentence: String? {
        guard unpricedModels.isEmpty, let first = projects.first, first.name != DashboardMath.noProject, first.fraction >= Self.alertFraction else { return nil }
        return "\(first.name) is \(Format.percent(first.fraction * 100)) of this Mac's use."
    }

    var collapsedLabel: String { "\(windowLabel) so far · this Mac" }

    func notes(now: Date, locale: Locale = .current, calendar: Calendar = .current) -> [String] {
        let since = Format.pastClockTime(start, now: now, locale: locale, calendar: calendar)
        var notes = ["Share of API-equivalent cost since \(since), from this Mac's logs."]
        if !unpricedModels.isEmpty { notes.append("Not counted, no price: \(unpricedModels.joined(separator: ", "))") }
        return notes
    }
}
