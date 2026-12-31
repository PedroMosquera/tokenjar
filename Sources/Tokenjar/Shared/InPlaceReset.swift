import Foundation
import TokenjarCore

/// A provider sometimes clears a limit's use partway through and keeps its reset time.
enum InPlaceReset {
    /// Low, because a bigger plan also shrinks the percent: at five times the size, 100 % reads 20 %.
    static let clearedPercent = 1.0
    static let minimumDrop = 10.0
    /// Readings of the same use can differ by a point.
    static let jitter = 2.0
    static let bounceGap: TimeInterval = 3600
    static let sameAnswer: TimeInterval = 60

    /// The last check before the latest clear in this window's cycle, or nil. `checkedAt` is when `window` was read: a
    /// provider's saved copy can predate `samples`, and can repeat a live answer with a slightly later time.
    static func startedAt(of window: UsageWindow, samples: [WindowSample], checkedAt: Date) -> Date? {
        // A spend limit's percent also falls when the limit is raised.
        guard let resetsAt = window.resetsAt, window.id != UsageWindow.spendCapID else { return nil }
        var checks: [(date: Date, used: Double)] = []
        for sample in samples.sorted(by: { $0.timestamp < $1.timestamp }) where sample.timestamp < checkedAt {
            guard let reset = sample.resetsAt, abs(reset.timeIntervalSince(resetsAt)) <= PercentWorth.resetTolerance else { continue }
            if let last = checks.last, last.used == sample.usedPercent, sample.timestamp.timeIntervalSince(last.date) < sameAnswer { continue }
            checks.append((sample.timestamp, sample.usedPercent))
        }
        checks.append((checkedAt, window.usedPercent))
        return checks.indices.dropFirst().last { isClear(at: $0, in: checks) }.map { checks[$0 - 1].date }
    }

    /// The start the previous check found, once use had come back without contradicting it. A relaunch loses the held
    /// reading that confirmed it.
    static func settledStart(of previous: UsageWindow, for window: UsageWindow, checkedAt: Date) -> Date? {
        guard let start = previous.startedAt, start < checkedAt, previous.usedPercent > clearedPercent,
              let before = previous.resetsAt, let now = window.resetsAt, abs(now.timeIntervalSince(before)) <= PercentWorth.resetTolerance
        else { return nil }
        return start
    }

    /// Use back at its old level means the low readings were wrong, unless two of them agreed and there was time to use
    /// that much again.
    private static func isClear(at index: Int, in checks: [(date: Date, used: Double)]) -> Bool {
        let before = checks[index - 1].used
        guard checks[index].used <= clearedPercent, before - checks[index].used >= minimumDrop else { return false }
        guard let back = checks[index...].firstIndex(where: { $0.used > clearedPercent }), checks[back].used >= before - jitter else { return true }
        return back - index >= 2 && checks[back].date.timeIntervalSince(checks[back - 1].date) >= bounceGap
    }
}
