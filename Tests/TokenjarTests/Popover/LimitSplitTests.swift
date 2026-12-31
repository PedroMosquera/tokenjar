import Foundation
import Testing
import TokenjarCore
@testable import Tokenjar

struct LimitSplitTests {
    private let day: TimeInterval = 86_400

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// A Monday.
    private var start: Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10))! }

    private func at(_ days: Double) -> Date { start.addingTimeInterval(days * day) }

    private func row(project: String?, model: String = "m", cost: Double?, tokens: Int = 100) -> PricedUsageRow {
        let row = DailyUsageRow(
            day: start, accountID: "a", harness: .claudeCode, model: model, project: project, requests: 1,
            inputTokens: tokens, outputTokens: 0, cacheReadTokens: 0, cacheWrite5mTokens: 0, cacheWrite1hTokens: 0,
            reasoningTokens: 0, reportedCostUSD: nil, unpricedInputTokens: tokens, unpricedOutputTokens: 0,
            unpricedCacheReadTokens: 0, unpricedCacheWrite5mTokens: 0, unpricedCacheWrite1hTokens: 0
        )
        return PricedUsageRow(row: row, cost: cost, isEstimate: cost != nil)
    }

    private func make(_ rows: [PricedUsageRow], label: String = "Week") -> LimitSplit? {
        LimitSplit.make(windowLabel: label, start: start, rows: rows)
    }

    private func percents(_ shares: [LimitSplit.Share]) -> [String] {
        shares.map { "\($0.name) \(Format.percent($0.fraction * 100))" }
    }

    // MARK: Shares

    @Test func theTopThreeAreListedAndTheRestFoldIntoOther() throws {
        let split = try #require(make([
            row(project: "web-app", cost: 78), row(project: "api", cost: 14), row(project: "docs", cost: 5),
            row(project: "site", cost: 2.5), row(project: "lab", cost: 0.5), row(project: "web-app", cost: 0),
        ]))
        #expect(percents(split.projects) == ["web-app 78%", "api 14%", "docs 5%", "Other 3%"])
        #expect(split.top?.name == "web-app")
    }

    @Test func aTinyShareReadsUnderOnePercent() throws {
        let split = try #require(make([row(project: "a", cost: 999), row(project: "b", cost: 1)]))
        #expect(percents(split.projects).last == "b <1%")
    }

    @Test func equalSharesKeepOneOrder() throws {
        let a = row(project: "a", cost: 50), b = row(project: "b", cost: 50)
        #expect(percents(try #require(make([b, a])).projects) == ["a 50%", "b 50%"])
        #expect(percents(try #require(make([a, b])).projects) == ["a 50%", "b 50%"])
    }

    @Test func useWithoutAProjectIsNamedSo() throws {
        let split = try #require(make([row(project: "p", cost: 60), row(project: nil, cost: 40)]))
        #expect(percents(split.projects) == ["p 60%", "No project 40%"])
    }

    @Test func withNoProjectsAtAllTheTopModelLeads() throws {
        let split = try #require(make([row(project: nil, model: "m2", cost: 30), row(project: nil, model: "m1", cost: 70)]))
        #expect(split.projects.isEmpty)
        #expect(percents(split.models) == ["m1 70%", "m2 30%"])
        #expect(split.top?.name == "m1")
    }

    @Test func datedAndPlainIdsOfOneModelShareALine() throws {
        let split = try #require(make([
            row(project: "p", model: "claude-opus-5-5", cost: 1), row(project: "p", model: "claude-opus-5-5-20260901", cost: 1),
        ]))
        #expect(percents(split.models) == ["claude-opus-5-5 100%"])
    }

    @Test func unpricedModelsAreNamedAndLeftOutOfTheShares() throws {
        let split = try #require(make([
            row(project: "p", cost: 10), row(project: "q", model: "mystery", cost: nil), row(project: "q", model: "empty", cost: nil, tokens: 0),
        ]))
        #expect(percents(split.projects) == ["p 100%"])
        #expect(split.unpricedModels == ["mystery"])
    }

    @Test func onlyUnpricedUseHasNoSplit() {
        #expect(make([row(project: "p", model: "mystery", cost: nil)]) == nil)
    }

    @Test func useThatCostsNothingHasNoSplit() {
        #expect(make([row(project: "p", cost: 0), row(project: "q", cost: 0)]) == nil)
    }

    // MARK: Text

    @Test func theAlertNamesAProjectFromHalfUp() throws {
        let half = try #require(make([row(project: "a", cost: 50), row(project: "b", cost: 50)]))
        #expect(half.alertSentence == "a is 50% of this Mac's use.")
        let below = try #require(make([row(project: "a", cost: 49.9), row(project: "b", cost: 30), row(project: "c", cost: 20.1)]))
        #expect(below.alertSentence == nil)
        let mostlyNone = try #require(make([row(project: nil, cost: 80), row(project: "a", cost: 20)]))
        #expect(mostlyNone.alertSentence == nil)
        let none = try #require(make([row(project: nil, cost: 80)]))
        #expect(none.alertSentence == nil)
    }

    @Test func theAlertNamesNoProjectWhenSomeUseHasNoPrice() throws {
        let split = try #require(make([row(project: "a", cost: 80), row(project: "b", model: "mystery", cost: nil)]))
        #expect(split.top?.name == "a")
        #expect(split.alertSentence == nil)
    }

    @Test func theTextNamesTheWindowTheMacAndTheStart() throws {
        let locale = Locale(identifier: "en_GB")
        let week = try #require(make([row(project: "p", cost: 1)]))
        #expect(week.collapsedLabel == "Week so far · this Mac")
        #expect(week.notes(now: at(3), locale: locale, calendar: utc) == ["Share of API-equivalent cost since Mon 10:00, from this Mac's logs."])

        let month = try #require(make([
            row(project: "p", cost: 1), row(project: "p", model: "b", cost: nil), row(project: "p", model: "a", cost: nil),
        ], label: "Month"))
        #expect(month.collapsedLabel == "Month so far · this Mac")
        #expect(month.notes(now: at(3), locale: locale, calendar: utc).last == "Not counted, no price: a, b")
    }

    // MARK: Which window

    private let account = AccountConfig(id: "a", provider: .claude, label: "A")

    private func window(_ id: String, _ used: Double, minutes: Int = 10_080, resetsAt: Date? = nil) -> UsageWindow {
        UsageWindow(id: id, label: id, usedPercent: used, windowMinutes: minutes, resetsAt: resetsAt ?? at(5))
    }

    private func chosen(_ windows: [UsageWindow], chart: String? = nil, shares: Bool = false) -> String? {
        let snapshot = UsageSnapshot(accountID: "a", provider: .claude, windows: windows, fetchedAt: at(3), source: "test")
        return LimitSplit.window(account: account, snapshot: snapshot, sharesLocalSource: shares, chartWindowID: chart, now: at(3))?.id
    }

    @Test func theChartsWindowWinsElseTheFullest() {
        let windows = [
            window("session", 90, minutes: 300), window("weekly", 40), window("monthly", 60, minutes: 43_200), window("weekly:Opus", 95),
        ]
        #expect(chosen(windows, chart: "weekly") == "weekly")
        for chart in ["weekly:Opus", "session", nil] {
            #expect(chosen(windows, chart: chart) == "monthly")
        }
    }

    @Test func aWindowUnderTenPercentIsNotChosen() {
        #expect(chosen([window("weekly", 9.9)], chart: "weekly") == nil)
        #expect(chosen([window("weekly", 10)], chart: "weekly") == "weekly")
    }

    @Test func aWindowPastItsResetIsNotChosen() {
        #expect(chosen([window("weekly", 40, resetsAt: at(3))], chart: "weekly") == nil)
    }

    /// Its reset time is made up, so there is no cycle start to count from.
    @Test func aWindowThatHasNotStartedIsNotChosen() {
        var idle = window("weekly", 40)
        idle.notStarted = true
        #expect(chosen([idle], chart: "weekly") == nil)
    }

    @Test func aSharedLogSourceHasNoWindow() {
        #expect(chosen([window("weekly", 40)], chart: "weekly", shares: true) == nil)
    }

    // MARK: Where the cycle starts

    private func sample(_ days: Double, _ used: Double, resetsAt: Date) -> WindowSample {
        WindowSample(accountID: "a", windowID: "weekly", timestamp: at(days), usedPercent: used, resetsAt: resetsAt)
    }

    @Test func withNoHistoryTheCycleStartsAWindowBeforeItsReset() {
        #expect(LimitSplit.cycleStart(of: window("weekly", 40, resetsAt: at(7)), samples: [], checkedAt: at(3)) == at(0))
    }

    @Test func anEarlyResetStartsTheCycleAtTheLastCheckBeforeIt() {
        let samples = [sample(1, 20, resetsAt: at(4.5)), sample(2, 30, resetsAt: at(4.5))]
        #expect(LimitSplit.cycleStart(of: window("weekly", 12, resetsAt: at(7)), samples: samples, checkedAt: at(3)) == at(2))
    }

    @Test func useClearedWithTheSameResetTimeStartsTheCycleToo() {
        let samples = [sample(1, 90, resetsAt: at(7)), sample(2, 1, resetsAt: at(7))]
        #expect(LimitSplit.cycleStart(of: window("weekly", 15, resetsAt: at(7)), samples: samples, checkedAt: at(3)) == at(1))
    }

    /// The split and the pace must cover the same use, also for a clear too small to count as an early reset alert.
    @Test func aClearThePaceStartsAtStartsTheCycleToo() {
        var week = window("weekly", 15, resetsAt: at(7))
        week.startedAt = at(1)
        #expect(LimitSplit.cycleStart(of: week, samples: [sample(1, 20, resetsAt: at(7)), sample(2, 0, resetsAt: at(7))], checkedAt: at(3)) == at(1))
    }

    /// One odd answer, such as a zero or next week's reset time, is followed by the old numbers.
    @Test func aCheckThatBouncesBackStartsNoCycle() {
        for odd in [sample(2, 0, resetsAt: at(14)), sample(2, 0, resetsAt: at(7))] {
            let samples = [sample(1, 40, resetsAt: at(7)), odd, sample(2.5, 41, resetsAt: at(7))]
            #expect(LimitSplit.cycleStart(of: window("weekly", 60, resetsAt: at(7)), samples: samples, checkedAt: at(3)) == at(0))
        }
    }

    @Test func aResetTimeThatMovesWhileUseGrowsStartsNoCycle() {
        for moved in [7 - 1.0 / 24, 7 + 1.0 / 24] {
            let samples = [sample(1, 40, resetsAt: at(7)), sample(2, 41, resetsAt: at(moved))]
            #expect(LimitSplit.cycleStart(of: window("weekly", 60, resetsAt: at(moved)), samples: samples, checkedAt: at(3)) == at(moved - 7))
        }
    }
}
