import Foundation
import TokenjarCore

/// The next 7 days with one lane per limit that can stop work on its own: an account's long limit, or one per quota
/// pool. Run-outs come from `PaceVerdict`, so a lane never disagrees with the card below it.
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
        /// `.distantFuture` for a limit that has not started.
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
                scopes = [(title.name, sharesProvider ? label : title.provider, snapshot.windows.filter { !$0.id.contains(":") })]
            }
            for scope in scopes {
                guard let window = longLimit(in: scope.windows, config: config.menuBar, now: now) else { continue }
                lanes.append(Lane(
                    id: "\(account.id)|\(window.id)", provider: account.provider, name: scope.name, shortName: scope.shortName, window: window,
                    spans: spans(of: window, among: scope.windows, config: config.menuBar, now: now),
                    resetsAt: window.notStarted ? .distantFuture : window.resetsAt ?? .distantFuture,
                    isStale: status.isStale(now: now, refreshMinutes: account.refreshMinutes ?? config.refreshMinutes)
                ))
            }
        }
        guard lanes.count > 1 else { return nil }
        return Runway(now: now, end: now.addingTimeInterval(length), lanes: lanes)
    }

    private static func longLimit(in windows: [UsageWindow], config: MenuBarConfig, now: Date) -> UsageWindow? {
        let long = windows.filter { ($0.windowMinutes ?? 0) >= 1_440 && $0.limitStyle != .extras && !$0.hasReset(now: now) }
        // Started limits first: an untouched one says only that there is room.
        return BurnUpChart.chartWindow(in: long, verdictWindowID: PaceVerdict.make(windows: long, config: config, now: now)?.window.id)
            ?? long.first(where: \.notStarted)
    }

    private static func spans(of window: UsageWindow, among windows: [UsageWindow], config: MenuBarConfig, now: Date) -> [Span] {
        let main = stopSpan(of: window, config: config, now: now)
        // A shorter limit counts only while it is full: its pace says nothing about days ahead.
        let short = windows
            .filter { ($0.windowMinutes ?? 0) < 1_440 && $0.usedPercent >= 100 && !$0.hasReset(now: now) }
            .compactMap { stopSpan(of: $0, config: config, now: now) }
            .max { $0.to < $1.to }
        guard var short else { return [main].compactMap { $0 } }
        guard let main else { return [short] }
        short.to = min(short.to, main.from)
        return short.to > short.from ? [short, main] : [main]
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
        guard full + later > 0 else { return "Every limit has room until it resets." }
        let first = full == 0 ? "Every limit has room now." : full == 1 ? "1 is at its limit now." : "\(full) are at their limit now."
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
