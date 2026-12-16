import Foundation
import Testing
@testable import Tokenjar
import TokenjarCore

@MainActor
struct AppModelLimitSplitTests {
    private static let hour: TimeInterval = 3_600
    private static let day: TimeInterval = 86_400

    private struct Rig {
        let model: AppModel
        let store: InMemoryUsageStore
        let defaults: MemoryDefaults
        let now: Date
        let account: AccountConfig
    }

    /// A Claude account with its week at 60 %, resetting in 5 days, and one model at $1 per million input tokens.
    private func rig(defaults: MemoryDefaults = MemoryDefaults()) -> Rig {
        let clock = TestClock()
        let model = AppModel(paths: .preview, clock: { clock.now }, defaults: defaults)
        let account = AccountConfig(id: "claude", provider: .claude, label: "Personal")
        // Set first, so `accounts` lists the account without a CLI installed.
        model.previewMode = true
        model.config = AppConfig(accounts: [account])
        let store = InMemoryUsageStore()
        model.store = store
        model.priceTable = PriceTable(prices: ["m": ModelPrice(input: 1, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, source: "test", asOf: "test")])
        return Rig(model: model, store: store, defaults: defaults, now: clock.now, account: account)
    }

    private func snapshot(_ rig: Rig, extra: [UsageWindow] = []) -> UsageSnapshot {
        let week = UsageWindow(id: "weekly", label: "Week", usedPercent: 60, windowMinutes: 10_080, resetsAt: rig.now.addingTimeInterval(5 * Self.day))
        return UsageSnapshot(accountID: rig.account.id, provider: .claude, plan: "Max", windows: [week] + extra, fetchedAt: rig.now, source: "test")
    }

    private func use(_ rig: Rig, _ project: String, millions: Int, daysAgo: Double, account: String = "claude") throws {
        try rig.store.upsert([UsageEvent(
            dedupeKey: "\(account):\(project):\(daysAgo)", timestamp: rig.now.addingTimeInterval(-daysAgo * Self.day), accountID: account, harness: .claudeCode,
            model: "m", project: project, inputTokens: millions * 1_000_000
        )])
    }

    @Test func theSplitCountsThisAccountsUseInThisCycleOnly() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 81, daysAgo: 1)
        try use(rig, "api", millions: 19, daysAgo: 1)
        try use(rig, "old", millions: 500, daysAgo: 3)
        try use(rig, "other", millions: 500, daysAgo: 1, account: "someone-else")
        let split = try #require(rig.model.cardSplit(for: rig.account, snapshot: snapshot(rig), chartWindowID: "weekly", now: rig.now))
        #expect(split.windowLabel == "Week")
        #expect(split.start == rig.now.addingTimeInterval(-2 * Self.day))
        #expect(split.projects == [LimitSplit.Share(name: "web-app", fraction: 0.81), LimitSplit.Share(name: "api", fraction: 0.19)])
    }

    @Test func useBeforeAnEarlyResetIsLeftOut() throws {
        let rig = rig()
        rig.store.addSamples([WindowSample(
            accountID: "claude", windowID: "weekly", timestamp: rig.now.addingTimeInterval(-1.5 * Self.day), usedPercent: 90,
            resetsAt: rig.now.addingTimeInterval(2 * Self.day)
        )])
        try use(rig, "before", millions: 50, daysAgo: 1.75)
        try use(rig, "after", millions: 10, daysAgo: 1)
        let split = try #require(rig.model.cardSplit(for: rig.account, snapshot: snapshot(rig), chartWindowID: "weekly", now: rig.now))
        #expect(split.projects.map(\.name) == ["after"])
    }

    /// After a failed check the card shows the provider's saved copy, which can be older and lower than the last live check.
    @Test func aSavedCopyOlderThanTheLastCheckStartsNoCycle() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 90, daysAgo: 1)
        try use(rig, "api", millions: 10, daysAgo: 0.01)
        let reset = rig.now.addingTimeInterval(5 * Self.day)
        rig.store.addSamples([WindowSample(
            accountID: "claude", windowID: "weekly", timestamp: rig.now.addingTimeInterval(-Self.hour), usedPercent: 95, resetsAt: reset
        )])
        var copy = snapshot(rig)
        copy.fetchedAt = rig.now.addingTimeInterval(-6 * Self.hour)
        let split = try #require(rig.model.cardSplit(for: rig.account, snapshot: copy, chartWindowID: "weekly", now: rig.now))
        #expect(split.start == rig.now.addingTimeInterval(-2 * Self.day))
        #expect(split.alertSentence == "web-app is 90% of this Mac's use.")
    }

    @Test func onlyALimitOfTheWholeAccountHasASplit() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 10, daysAgo: 1)
        let opus = UsageWindow(id: "weekly:Opus", label: "Week · Opus", usedPercent: 95, windowMinutes: 10_080, resetsAt: rig.now.addingTimeInterval(5 * Self.day))
        let session = UsageWindow(id: "session", label: "5-hour", usedPercent: 90, windowMinutes: 300, resetsAt: rig.now.addingTimeInterval(Self.hour))
        let snapshot = snapshot(rig, extra: [opus, session])
        #expect(rig.model.limitSplit(for: rig.account, snapshot: snapshot, windowID: "weekly", now: rig.now) != nil)
        #expect(rig.model.limitSplit(for: rig.account, snapshot: snapshot, windowID: "weekly:Opus", now: rig.now) == nil)
        #expect(rig.model.limitSplit(for: rig.account, snapshot: snapshot, windowID: "session", now: rig.now) == nil)
    }

    @Test func anAccountSharingItsLogsHasNoSplit() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 10, daysAgo: 1)
        #expect(rig.model.cardSplit(for: rig.account, snapshot: snapshot(rig), chartWindowID: "weekly", now: rig.now) != nil)
        rig.model.config.accounts.append(AccountConfig(id: "twin", provider: .claude, label: "Twin", profileDir: "~/.claude"))
        #expect(rig.model.cardSplit(for: rig.account, snapshot: snapshot(rig), chartWindowID: "weekly", now: rig.now) == nil)
        #expect(rig.model.limitSplit(for: rig.account, snapshot: snapshot(rig), windowID: "weekly", now: rig.now) == nil)
    }

    /// The body of the run-out alert of a limit that goes from 10 % to 60 % with over a tenth of its cycle gone.
    private func runOutAlert(_ rig: Rig, windowID: String, label: String, minutes: Int, resetIn: TimeInterval) throws -> String {
        func result(_ used: Double) -> Result<UsageSnapshot, FetchError> {
            let window = UsageWindow(id: windowID, label: label, usedPercent: used, windowMinutes: minutes, resetsAt: rig.now.addingTimeInterval(resetIn))
            let week = UsageWindow(id: "weekly", label: "Week", usedPercent: 10, windowMinutes: 10_080, resetsAt: rig.now.addingTimeInterval(5 * Self.day))
            let windows = windowID == "weekly" ? [window] : [window, week]
            return .success(UsageSnapshot(accountID: rig.account.id, provider: .claude, plan: "Max", windows: windows, fetchedAt: rig.now, source: "test"))
        }
        _ = rig.model.alertOutcome(for: rig.account, result: result(10), now: rig.now)
        let events = rig.model.alertOutcome(for: rig.account, result: result(60), now: rig.now).events
        #expect(events.map(\.kind) == [.projectedExhaustion])
        return try #require(events.first).body
    }

    @Test func theRunOutAlertNamesTheTopProject() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 81, daysAgo: 1)
        try use(rig, "api", millions: 19, daysAgo: 1)
        let body = try runOutAlert(rig, windowID: "weekly", label: "Week", minutes: 10_080, resetIn: 5 * Self.day)
        #expect(body.hasSuffix("). web-app is 81% of this Mac's use."))
    }

    @Test func belowHalfTheAlertNamesNoProject() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 49, daysAgo: 1)
        try use(rig, "api", millions: 30, daysAgo: 1)
        try use(rig, "docs", millions: 21, daysAgo: 1)
        let body = try runOutAlert(rig, windowID: "weekly", label: "Week", minutes: 10_080, resetIn: 5 * Self.day)
        #expect(body.hasSuffix(")"))
    }

    @Test func aFiveHourRunOutNamesNoProject() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 81, daysAgo: 0.05)
        let body = try runOutAlert(rig, windowID: "session", label: "5-hour", minutes: 300, resetIn: 3 * Self.hour)
        #expect(body.hasPrefix("5-hour"))
        #expect(body.hasSuffix(")"))
    }

    @Test func aResetTimeTooFarAheadHasNoSplit() throws {
        let rig = rig()
        try use(rig, "web-app", millions: 10, daysAgo: 1)
        let week = UsageWindow(id: "weekly", label: "Week", usedPercent: 60, windowMinutes: 10_080, resetsAt: rig.now.addingTimeInterval(12 * Self.day))
        let snapshot = UsageSnapshot(accountID: "claude", provider: .claude, plan: "Max", windows: [week], fetchedAt: rig.now, source: "test")
        #expect(rig.model.cardSplit(for: rig.account, snapshot: snapshot, chartWindowID: "weekly", now: rig.now) == nil)
    }

    @Test func aDayOverItsBudgetStillAlerts() throws {
        let model = AppModel.previewSpendLimit()
        var account = try #require(model.config.accounts.first)
        let snapshot = try #require(model.status(for: account).snapshot)
        _ = model.alertOutcome(for: account, result: .success(snapshot), now: model.popoverNow)
        account.dailyBudget = DailyBudget(amount: 1)
        let events = model.alertOutcome(for: account, result: .success(snapshot), now: model.popoverNow).events
        #expect(events.map(\.kind) == [.dailyBudget])
    }

    @Test func theOpenStateIsRememberedPerAccount() {
        let first = rig()
        #expect(!first.model.isLimitSplitExpanded("a"))
        first.model.setLimitSplitExpanded("a", true)
        #expect(first.defaults.object(forKey: "limitSplitExpanded") as? [String] == ["a"])

        let second = rig(defaults: first.defaults)
        #expect(second.model.isLimitSplitExpanded("a"))
        #expect(!second.model.isLimitSplitExpanded("b"))
        #expect(!second.model.isCostSectionExpanded("a"))
        second.model.setLimitSplitExpanded("a", false)
        #expect(second.defaults.object(forKey: "limitSplitExpanded") as? [String] == [])
    }
}
