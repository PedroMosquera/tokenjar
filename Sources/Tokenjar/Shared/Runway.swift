import Foundation
import TokenjarCore

/// The next 7 days with one lane per limit that can stop work on its own: an account's long limit, or one per quota
/// pool. It shows every limit that is full now, and every run-out `PaceVerdict` gives for a long one.
struct Runway: Equatable {
    enum Stop: Equatable {
        case blocked
        /// Credits take over: use goes on and is billed.
        case extraUsage
        /// Past a cap that bills instead of stopping.
        case overLimit
    }

    struct Span: Equatable {
        var from: Date
        var to: Date
        var stop: Stop
    }

    struct Lane: Identifiable, Equatable {
        var id: String
        var provider: ProviderID
        var name: String
        /// For the popover, where the logo beside it names the provider.
        var shortName: String
        var window: UsageWindow
        /// In order and apart from each other, but they can run past the 7 days.
        var spans: [Span]
        /// When `window` and every limit in `spans` have reset; `.distantFuture` for a limit that has not started.
        var resetsAt: Date
        var isStale: Bool
    }

    static let length: TimeInterval = 7 * 86_400

    var now: Date
    var end: Date
    var lanes: [Lane]

    /// Nil with fewer than two lanes: one alone repeats its card.
    static func make(accounts: [AccountConfig], statuses: [String: AccountStatus], config: AppConfig, now: Date) -> Runway? {
        var lanes: [Lane] = []
        for account in accounts {
            guard let status = statuses[account.id], let snapshot = status.snapshot else { continue }
            let sharesProvider = accounts.contains { $0.id != account.id && $0.provider == account.provider }
            let title = AccountTitle(provider: account.provider, label: account.label)
            let label = title.label ?? title.provider
            var scopes: [(name: String, shortName: String, windows: [UsageWindow])] = []
            if let pools = WindowPoolGroup.groups(for: snapshot) {
                for pool in pools where !pool.isIdle {
                    let name = sharesProvider ? "\(label) \(pool.name)" : pool.name
                    scopes.append((name, name, pool.items.map(\.window)))
                }
            } else {
                // An id with a colon covers one model or an extra limit, so the rest of the account works on without it.
                let windows = snapshot.windows.filter { !$0.id.contains(":") && !isClaudeExtraCap($0, of: account.provider) }
                scopes = [(title.name, sharesProvider ? label : title.provider, windows)]
            }
            for scope in scopes {
                let windows = scope.windows.filter { $0.limitStyle != .extras && !$0.hasReset(now: now) }
                // Without its reset date, a full limit can be neither drawn nor left out.
                guard !windows.contains(where: { $0.usedPercent >= 100 && $0.limitStyle != .share && $0.resetsAt == nil }),
                      let window = longLimit(in: windows, config: config.menuBar, now: now) else { continue }
                let stops = stops(of: windows, config: config.menuBar, now: now)
                let resetsAt = window.notStarted ? .distantFuture : window.resetsAt ?? .distantFuture
                lanes.append(Lane(
                    id: "\(account.id)|\(window.id)", provider: account.provider, name: scope.name, shortName: scope.shortName, window: window,
                    spans: joined(stops),
                    resetsAt: stops.map(\.to).reduce(resetsAt, max),
                    isStale: status.isStale(now: now, refreshMinutes: account.refreshMinutes ?? config.refreshMinutes)
                ))
            }
        }
        guard lanes.count > 1 else { return nil }
        return Runway(now: now, end: now.addingTimeInterval(length), lanes: lanes)
    }

    /// It loses its `.extras` style while a plan limit is full, which is when it would hide that limit's own reset.
    private static func isClaudeExtraCap(_ window: UsageWindow, of provider: ProviderID) -> Bool {
        provider == .claude && window.id == UsageWindow.spendCapID && window.limitStyle != .overage
    }

    /// The last full one to reset, else the one that runs out, else the one the card charts.
    private static func longLimit(in windows: [UsageWindow], config: MenuBarConfig, now: Date) -> UsageWindow? {
        let long = windows.filter { ($0.windowMinutes ?? 0) >= 1_440 }
        let full = long.filter { $0.usedPercent >= 100 && stopSpan(of: $0, config: config, now: now) != nil }
        if let last = full.max(by: { ($0.resetsAt ?? now) < ($1.resetsAt ?? now) }) { return last }
        if let urgent = PaceVerdict.make(windows: long, config: config, now: now)?.window, stopSpan(of: urgent, config: config, now: now) != nil { return urgent }
        // Started limits first: an untouched one says only that there is room.
        return BurnUpChart.chartWindow(in: long, verdictWindowID: PaceVerdict.make(windows: windows, config: config, now: now)?.window.id)
            ?? long.first(where: \.notStarted)
    }

    private static func stops(of windows: [UsageWindow], config: MenuBarConfig, now: Date) -> [Span] {
        let full = windows.filter { $0.usedPercent >= 100 }.compactMap { stopSpan(of: $0, config: config, now: now) }
        let blockedUntil = full.filter { $0.stop == .blocked }.map(\.to).max() ?? now
        // The pace of a short limit says nothing about days ahead, so it counts only while full.
        let runOuts = windows.filter { $0.usedPercent < 100 && ($0.windowMinutes ?? 0) >= 1_440 }.compactMap { window -> Span? in
            guard var span = stopSpan(of: window, config: config, now: now) else { return nil }
            // Nothing is used while blocked, so a run-out due by then keeps the time it had left.
            if span.from < blockedUntil { span.from = blockedUntil.addingTimeInterval(span.from.timeIntervalSince(now)) }
            return span.from < span.to ? span : nil
        }
        return full + runOuts
    }

    /// In order and without overlaps; where two overlap, being blocked wins over being billed.
    private static func joined(_ spans: [Span]) -> [Span] {
        let edges = Set(spans.flatMap { [$0.from, $0.to] }).sorted()
        var joined: [Span] = []
        for (from, to) in zip(edges, edges.dropFirst()) {
            let stops = spans.filter { $0.from <= from && to <= $0.to }.map(\.stop)
            guard let stop = stops.first(where: { $0 == .blocked }) ?? stops.first else { continue }
            if let last = joined.last, last.stop == stop, last.to == from {
                joined[joined.count - 1].to = to
            } else {
                joined.append(Span(from: from, to: to, stop: stop))
            }
        }
        return joined
    }

    private static func stopSpan(of window: UsageWindow, config: MenuBarConfig, now: Date) -> Span? {
        let stop: Stop
        switch window.limitStyle {
        case nil: stop = .blocked
        case .credits: stop = .extraUsage
        case .overage: stop = .overLimit
        case .share, .extras: return nil
        }
        guard let resetsAt = window.resetsAt, resetsAt > now else { return nil }
        // Checked before the verdict, which needs 5 % of the cycle behind it.
        if window.usedPercent >= 100 { return Span(from: now, to: resetsAt, stop: stop) }
        guard case .runsOut(_, let at) = PaceVerdict.make(windows: [window], config: config, now: now)?.kind else { return nil }
        return Span(from: at, to: resetsAt, stop: stop)
    }

    /// Where `date` falls in the 7 days, from 0 to 1, held at either end.
    func fraction(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(now) / end.timeIntervalSince(now)))
    }

    /// `date` kept inside the 7 days, which move on with the clock while it stays put.
    func held(_ date: Date?) -> Date? {
        date.map { min(end, max(now, $0)) }
    }

    /// Who is at their limit at `date`; nil names the block.
    func title(at date: Date?) -> String {
        guard let date else { return "Next 7 days" }
        let count = lanes.count { $0.stop(at: date) != nil }
        let moment = date.formatted(.dateTime.weekday(.wide).hour().minute())
        return "\(moment): " + (count == 0 ? "none at their limit" : count == 1 ? "1 at its limit" : "\(count) at their limit")
    }

    func detail(at date: Date?) -> String {
        guard let date else { return summary }
        let stopped = lanes.compactMap { lane in lane.stop(at: date).map { "\(lane.name) is \($0.state)." } }
        return stopped.isEmpty ? "At today's pace, and only up to each limit's next reset." : stopped.joined(separator: " ")
    }

    private var summary: String {
        let full = lanes.count { $0.stop(at: now) != nil }
        let later = lanes.count { lane in lane.stop(at: now) == nil && lane.spans.contains { $0.from < end } }
        guard full + later > 0 else { return "None of these is set to run out in the next 7 days." }
        let first = full == 0 ? "None of these is at its limit now." : full == 1 ? "1 is at its limit now." : "\(full) are at their limit now."
        guard later > 0 else { return first }
        let more = full == 0 ? "" : "more "
        return first + (later == 1 ? " 1 \(more)runs short before it resets." : " \(later) \(more)run short before they reset.")
    }
}

extension Runway.Stop {
    /// Follows "is": "Codex is blocked".
    fileprivate var state: String {
        switch self {
        case .blocked: "blocked"
        case .extraUsage: "on extra usage"
        case .overLimit: "over its limit"
        }
    }

    fileprivate var label: String {
        switch self {
        case .blocked: "Blocked"
        case .extraUsage: "Extra usage"
        case .overLimit: "Over limit"
        }
    }
}

extension Runway.Lane {
    func stop(at date: Date) -> Runway.Stop? {
        spans.first { $0.from <= date && date < $0.to }?.stop
    }

    /// `spoken` spells out weekdays and months for VoiceOver.
    func sentence(now: Date, spoken: Bool = false) -> String {
        func time(_ date: Date) -> String { Format.clockTime(date, now: now, spoken: spoken, atToday: false) }
        guard spans.isEmpty else {
            return spans.map { $0.from <= now ? "\($0.stop.label) until \(time($0.to))" : "\($0.stop.label) from \(time($0.from)) to \(time($0.to))" }
                .joined(separator: ". ")
        }
        return resetsAt.timeIntervalSince(now) < Runway.length ? "Room until it resets \(time(resetsAt))" : "Room for the next 7 days"
    }
}
