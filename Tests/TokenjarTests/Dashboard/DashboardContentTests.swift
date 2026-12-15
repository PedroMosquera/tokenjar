import Foundation
import Testing
import TokenjarCore
@testable import Tokenjar

private let now = Date(timeIntervalSince1970: 1_791_660_000)

private func window(_ id: String, used: Double, minutes: Int, resetIn: TimeInterval) -> UsageWindow {
    UsageWindow(id: id, label: id, usedPercent: used, windowMinutes: minutes, resetsAt: now.addingTimeInterval(resetIn))
}

private func snapshot(_ accountID: String, provider: ProviderID = .claude, _ windows: [UsageWindow]) -> UsageSnapshot {
    UsageSnapshot(accountID: accountID, provider: provider, windows: windows, fetchedAt: now, source: "test")
}

struct OverviewWindowTests {
    private let work = snapshot("work", [
        window("session", used: 88, minutes: 300, resetIn: 50 * 60),
        window("weekly", used: 71, minutes: 10_080, resetIn: 3 * 86_400),
    ])

    @Test func longRangesSkipWindowsThatWouldOnlyShowPeaks() {
        #expect(DashboardMath.overviewWindow(of: work, range: .week)?.id == "weekly")
        #expect(DashboardMath.overviewWindow(of: work, range: .month)?.id == "weekly")
    }

    @Test func theDayRangeKeepsTheTightestWindow() {
        #expect(DashboardMath.overviewWindow(of: work, range: .day)?.id == "session")
    }

    @Test func anAccountWithOnlyAShortWindowStillGetsALine() {
        let only = snapshot("a", [window("session", used: 40, minutes: 300, resetIn: 3600)])
        #expect(DashboardMath.overviewWindow(of: only, range: .month)?.id == "session")
    }

    @Test func equalUseBreaksTiesOnTheSoonerReset() {
        let pools = snapshot("agy", [
            window("a:weekly", used: 50, minutes: 10_080, resetIn: 4 * 86_400),
            window("b:weekly", used: 50, minutes: 10_080, resetIn: 2 * 86_400),
        ])
        #expect(DashboardMath.overviewWindow(of: pools, range: .month)?.id == "b:weekly")
    }
}

struct ColorSlotTests {
    @Test func accountsWithoutWindowsTakeTheLastSlots() {
        let slots = DashboardMath.colorSlots(accountIDs: ["claude", "zen", "go", "agy"], withWindows: ["claude", "go", "agy"])
        #expect(slots == ["claude": 0, "go": 1, "agy": 2, "zen": 3])
    }
}

@MainActor
struct DashboardContentLoadTests {
    private let accounts = [
        AccountConfig(id: "claude-work", provider: .claude, label: "Work"),
        AccountConfig(id: "opencode-zen", provider: .opencodeZen, label: "Zen"),
        AccountConfig(id: "opencode-go", provider: .opencodeGo, label: "Go"),
        AccountConfig(id: "antigravity", provider: .antigravity, label: "Google"),
    ]

    private func model() -> AppModel {
        let model = AppModel()
        model.previewMode = true
        model.now = now
        model.config = AppConfig(accounts: accounts)
        let snapshots = [
            snapshot("claude-work", [
                window("session", used: 88, minutes: 300, resetIn: 50 * 60),
                window("weekly", used: 71, minutes: 10_080, resetIn: 3 * 86_400),
            ]),
            UsageSnapshot(accountID: "opencode-zen", provider: .opencodeZen, money: [MoneyLine(label: "Spent", amount: 8)], fetchedAt: now, source: "test"),
            snapshot("opencode-go", provider: .opencodeGo, [window("weekly", used: 45, minutes: 10_080, resetIn: 86_400)]),
            snapshot("antigravity", provider: .antigravity, [window("gemini:weekly", used: 38, minutes: 10_080, resetIn: 4 * 86_400)]),
        ]
        let store = InMemoryUsageStore()
        for snapshot in snapshots {
            model.statuses[snapshot.accountID] = AccountStatus(snapshot: snapshot)
            for window in snapshot.windows {
                store.addSamples([-3600.0, -1800].map {
                    WindowSample(
                        accountID: snapshot.accountID, windowID: window.id, timestamp: now.addingTimeInterval($0),
                        usedPercent: window.usedPercent - 1, resetsAt: window.resetsAt
                    )
                })
            }
        }
        model.store = store
        return model
    }

    private func load(_ model: AppModel, account: AccountConfig? = nil, range: DashboardRange) -> DashboardContent {
        DashboardContent.load(DashboardContent.Input(
            model: model, accounts: model.accounts, account: account, range: range, now: now,
            key: DashboardLoadKey(accountIDs: model.accounts.map(\.id), range: range, historyRevision: 0)
        ))
    }

    @Test func allAccountsDrawsReadableWindowsInStableColorsUnderShortNames() {
        let content = load(model(), range: .month)
        #expect(content.series.map(\.label) == ["Claude · Work", "OpenCode Go", "Antigravity · Google"])
        #expect(content.series.map(\.windowLabel) == ["weekly", "weekly", "gemini:weekly"])
        #expect(content.series.map(\.colorIndex) == [0, 1, 2])
        #expect(content.series.allSatisfy { !$0.peaksOnly })
        #expect(content.pointsBySeries["claude-work"]?.last?.usedPercent == 70)
        // Zen has no limit line, but its spend bar gets the next real slot instead of the gray "Other".
        #expect(content.accountSlotByName == ["Claude · Work": 0, "OpenCode Go": 1, "Antigravity · Google": 2, "OpenCode Zen": 3])
    }

    @Test func contentKnowsWhetherTheLoadPeriodHasAnyUsage() throws {
        let model = model()
        let zen = try #require(model.accounts.first { $0.id == "opencode-zen" })
        #expect(!load(model, account: zen, range: .week).hasUsage)
        try model.store?.upsert([UsageEvent(
            dedupeKey: "zen:1", timestamp: now.addingTimeInterval(-20 * 86_400), accountID: "opencode-zen", harness: .opencode,
            model: "kimi-k3", project: "tokenjar", inputTokens: 100, reportedCostUSD: 0.01
        )])
        // Twenty days back is outside the week on screen but inside the period the page loads.
        #expect(load(model, account: zen, range: .week).hasUsage)
    }

    /// The calendar covers about a year whatever the range, while the cost tiles still start where they did.
    @Test func theActivityCalendarReachesBackAboutAYear() throws {
        let model = model()
        let zen = try #require(model.accounts.first { $0.id == "opencode-zen" })
        try model.store?.upsert([UsageEvent(
            dedupeKey: "zen:old", timestamp: now.addingTimeInterval(-300 * 86_400), accountID: "opencode-zen", harness: .opencode,
            model: "kimi-k3", project: "tokenjar", inputTokens: 100, reportedCostUSD: 0.25
        )])
        let content = load(model, account: zen, range: .week)
        #expect(content.activity.weeks.count == ActivityCalendar.weekCount)
        #expect(content.activity.activeDays == 1)
        #expect(content.activity.total == 0.25)
        #expect(!content.hasUsage)
        #expect(!content.costLastMonth.hasUsage)
    }

    /// $10 at 1.25 dollars per euro is €8 on every estimate the page draws.
    @Test func estimatesLoadInTheDisplayCurrency() throws {
        let model = model()
        let zen = try #require(model.accounts.first { $0.id == "opencode-zen" })
        try model.store?.upsert([UsageEvent(
            dedupeKey: "zen:eur", timestamp: now.addingTimeInterval(-3600), accountID: "opencode-zen", harness: .opencode,
            model: "kimi-k3", project: "tokenjar", inputTokens: 100, reportedCostUSD: 10
        )])
        var input = DashboardContent.Input(
            model: model, accounts: model.accounts, account: zen, range: .week, now: now,
            key: DashboardLoadKey(accountIDs: [zen.id], range: .week, historyRevision: 0)
        )
        input.currency = CostCurrency.resolve("EUR", rates: ExchangeRates(date: "2026-10-30", perEUR: ["USD": 1.25]))
        let content = DashboardContent.load(input)
        #expect(content.currency.code == "EUR")
        #expect(abs(content.costLastSevenDays.amount - 8) < 0.0001)
        #expect(abs(content.activity.total - 8) < 0.0001)
        #expect(content.activity.currency == "EUR")
    }

    @Test func limitsStartNearTheFirstSampleWhenHistoryIsNew() {
        // The test store's samples start an hour ago, so a week-long axis would leave the lines in a sliver.
        let content = load(model(), range: .week)
        #expect(content.limitsDomain.lowerBound >= now.addingTimeInterval(-86_400))
        #expect(content.limitsSince == now.addingTimeInterval(-3600))
    }

    @Test func oneAccountMarksWindowsThatOnlyShowPeaks() {
        let model = model()
        let content = load(model, account: model.accounts.first, range: .month)
        #expect(content.series.map(\.id) == ["session", "weekly"])
        #expect(content.series.map(\.peaksOnly) == [true, false])
        #expect(content.series.map(\.tooltipLabel) == ["session", "weekly"])
    }

    @Test func antigravityLimitsFilterByPoolAndReassignColors() throws {
        let model = AppModel()
        model.previewMode = true
        model.now = now
        let agy = AccountConfig(id: "antigravity", provider: .antigravity, label: "Google")
        model.config = AppConfig(accounts: [agy])
        let windows = [
            UsageWindow(id: "gemini:session", label: "Gemini · 5-hour", usedPercent: 20, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)),
            UsageWindow(id: "gemini:weekly", label: "Gemini · Week", usedPercent: 38, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(4 * 86_400)),
            UsageWindow(id: "claude-and-gpt:weekly", label: "Claude and GPT · Week", usedPercent: 71, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(4 * 86_400)),
        ]
        model.statuses[agy.id] = AccountStatus(snapshot: UsageSnapshot(accountID: agy.id, provider: .antigravity, windows: windows, fetchedAt: now, source: "agy CLI"))
        let store = InMemoryUsageStore()
        for w in windows {
            store.addSamples([WindowSample(accountID: agy.id, windowID: w.id, timestamp: now.addingTimeInterval(-1_800), usedPercent: w.usedPercent, resetsAt: w.resetsAt)])
        }
        model.store = store

        let full = load(model, account: agy, range: .week)
        #expect(full.poolNames == ["Gemini", "Claude and GPT"])
        let claudeOnly = full.filtered(pool: "Claude and GPT")
        #expect(claudeOnly.series.map(\.id) == ["claude-and-gpt:weekly"])
        #expect(claudeOnly.series.map(\.colorIndex) == [0])
        #expect(claudeOnly.series.map(\.tooltipLabel) == ["Claude and GPT · Week"])
    }

    @Test func oneAccountGetsWhatAPercentOfItsWeekBoughtAndAllGetsNothing() throws {
        let model = model()
        func event(_ key: String, _ offset: TimeInterval, tokens: Int) -> UsageEvent {
            UsageEvent(
                dedupeKey: key, timestamp: now.addingTimeInterval(offset), accountID: "claude-work", harness: .claudeCode,
                model: "claude-opus-5-5", project: "tokenjar", inputTokens: tokens
            )
        }
        // The week resets in 3 days, so its cycle began 4 days ago; the older event belongs to the cycle before.
        try model.store?.upsert([event("in", -2 * 86_400, tokens: 7_000), event("before", -5 * 86_400, tokens: 1_000_000)])
        let content = load(model, account: model.accounts.first, range: .week)
        #expect(content.percentWorth.map(\.windowID) == ["weekly"])
        #expect(content.percentWorth.first?.rows.map(\.tokensPerPercent) == [100])
        #expect(load(model, range: .week).percentWorth.isEmpty)
    }
}

struct DashboardDimTests {
    private let shown = DashboardLoadKey(accountIDs: ["claude"], range: .week, historyRevision: 4)

    @Test func newHistoryForTheSamePageKeepsItAtFullOpacity() {
        #expect(!DashboardLoadKey.dims(shown: shown, wanted: DashboardLoadKey(accountIDs: ["claude"], range: .week, historyRevision: 5)))
        #expect(!DashboardLoadKey.dims(shown: shown, wanted: shown))
    }

    @Test func anotherAccountOrRangeDimsUntilItsContentLands() {
        #expect(DashboardLoadKey.dims(shown: shown, wanted: DashboardLoadKey(accountIDs: ["codex"], range: .week, historyRevision: 4)))
        #expect(DashboardLoadKey.dims(shown: shown, wanted: DashboardLoadKey(accountIDs: ["claude"], range: .month, historyRevision: 4)))
        #expect(DashboardLoadKey.dims(shown: nil, wanted: shown))
    }
}

struct DashboardSectionsTests {
    private let antigravity = AccountConfig(id: "agy", provider: .antigravity, label: "Google")
    private let copilot = AccountConfig(id: "copilot", provider: .copilot, label: "GitHub")
    private let zen = AccountConfig(id: "zen", provider: .opencodeZen, label: "Zen")
    private let go = AccountConfig(id: "go", provider: .opencodeGo, label: "Go")
    private let claude = AccountConfig(id: "claude", provider: .claude, label: "Work")

    @Test func anAccountWithoutLocalLogsSkipsTheHistoryCards() {
        let status = AccountStatus(snapshot: snapshot("copilot", provider: .copilot, [window("w", used: 1, minutes: 10_080, resetIn: 86_400)]))
        #expect(DashboardSections.make(account: copilot, accounts: [copilot, claude], status: status) == DashboardSections(history: false, limits: true))
        let agyStatus = AccountStatus(snapshot: snapshot("agy", provider: .antigravity, [window("w", used: 1, minutes: 10_080, resetIn: 86_400)]))
        #expect(DashboardSections.make(account: antigravity, accounts: [antigravity, claude], status: agyStatus) == DashboardSections(history: true, limits: true))
    }

    @Test func aSpendOnlyAccountSkipsTheLimitsCard() {
        let spendOnly = AccountStatus(snapshot: UsageSnapshot(accountID: "zen", provider: .opencodeZen, fetchedAt: now, source: "test"))
        #expect(DashboardSections.make(account: zen, accounts: [zen], status: spendOnly) == DashboardSections(history: true, limits: false))
        // Before the first check nothing says it has no limits yet, so the card stays to explain the wait.
        #expect(DashboardSections.make(account: zen, accounts: [zen], status: AccountStatus()) == DashboardSections(history: true, limits: true))
    }

    /// No subscription is an answer, not a wait: there is no limit to chart, and nothing to explain in an empty card.
    @Test func anAccountWithoutASubscriptionSkipsTheLimitsCard() {
        let noSubscription = AccountStatus(error: .noSubscription("No active OpenCode Go subscription for this key"))
        #expect(DashboardSections.make(account: go, accounts: [go], status: noSubscription) == DashboardSections(history: true, limits: false))
        // A failure that needs the user keeps the card, which says what went wrong.
        #expect(DashboardSections.make(account: go, accounts: [go], status: AccountStatus(error: .unauthorized)) == DashboardSections(history: true, limits: true))
    }

    /// Whatever the error copy says, the message quotes it once and ends in one period.
    @Test func aFailedCheckQuotesTheErrorCopy() {
        for error in [FetchError.notSignedIn, .timeout, .unauthorized, .network("offline")] {
            let message = DashboardSections.limitsEmptyMessage(status: AccountStatus(error: error), anyAccountHasWindows: false)
            let copy = error.userMessage.hasSuffix(".") ? error.userMessage : error.userMessage + "."
            #expect(message == "No limits yet. Last check: \(copy)")
        }
    }

    /// Devin is a link: no limits card, not even the one that explains the wait before the first check.
    @Test func aLinkOnlyAccountSkipsBothCards() {
        let devin = AccountConfig(id: "devin", provider: .devin, label: "Devin")
        let link = AccountStatus(snapshot: UsageSnapshot(accountID: "devin", provider: .devin, fetchedAt: now, source: "plan page"))
        #expect(DashboardSections.make(account: devin, accounts: [devin, claude], status: link) == DashboardSections(history: false, limits: false))
        #expect(DashboardSections.make(account: devin, accounts: [devin, claude], status: AccountStatus()) == DashboardSections(history: false, limits: false))
    }

    /// Nothing in the whole period the page loads means nothing in any range, so the message names the range on screen.
    @Test func noUsageInTheWholeLoadPeriodIsOneEmptyStateForTheRangeShown() {
        var content = DashboardContent()
        // Still loading: nothing to say yet.
        #expect(DashboardSections.historyEmptyMessage(account: zen, content: content, range: .week) == nil)
        content.key = DashboardLoadKey(accountIDs: ["zen"], range: .week, historyRevision: 0)
        #expect(DashboardSections.historyEmptyMessage(account: zen, content: content, range: .week) == "No OpenCode Zen usage in the last 7 days.")
        #expect(DashboardSections.historyEmptyMessage(account: claude, content: content, range: .day) == "No Claude · Work usage today or yesterday.")
        #expect(DashboardSections.historyEmptyMessage(account: nil, content: content, range: .month) == "No usage in the last 30 days.")
        content.hasUsage = true
        #expect(DashboardSections.historyEmptyMessage(account: zen, content: content, range: .week) == nil)
    }

    /// Switching from 30 days to 7 on an account last used two weeks ago keeps the card's wording.
    @Test func anEmptyRangeReadsLikeAnEmptyMonth() {
        var content = DashboardContent()
        let empty = SpendBreakdown()
        #expect(DashboardSections.spendEmptyMessage(account: go, content: content, breakdown: empty, range: .week) == nil)
        content.key = DashboardLoadKey(accountIDs: ["go"], range: .week, historyRevision: 0)
        let emptyMonth = DashboardSections.spendEmptyMessage(account: go, content: content, breakdown: empty, range: .week)
        content.hasUsage = true
        #expect(DashboardSections.spendEmptyMessage(account: go, content: content, breakdown: empty, range: .week) == emptyMonth)
        #expect(DashboardSections.spendEmptyMessage(account: go, content: content, breakdown: empty, range: .week) == "No OpenCode Go usage in the last 7 days.")
        #expect(DashboardSections.spendEmptyMessage(account: nil, content: content, breakdown: empty, range: .day) == "No usage today or yesterday.")

        let unpriced = SpendBreakdown(unpricedModels: ["kimi-k3-20260101", "kimi-k3"], hasUsage: true)
        #expect(DashboardSections.spendEmptyMessage(account: go, content: content, breakdown: unpriced, range: .week) == "No prices for these models: kimi-k3.")
        let charted = SpendBreakdown(groups: ["kimi-k3"], segments: [SpendSegment(day: now, group: "kimi-k3", value: 0.5)], hasUsage: true)
        #expect(DashboardSections.spendEmptyMessage(account: go, content: content, breakdown: charted, range: .week) == nil)
    }

    @Test func allAccountsKeepsHistoryWhenAnyAccountHasLogs() {
        #expect(DashboardSections.make(account: nil, accounts: [copilot, claude], status: nil) == DashboardSections(history: true, limits: true))
        #expect(DashboardSections.make(account: nil, accounts: [copilot], status: nil) == DashboardSections(history: false, limits: true))
    }

    @Test func aFailedCheckReadsAsOneSentence() {
        let signedOut = DashboardSections.limitsEmptyMessage(status: AccountStatus(error: .notSignedIn), anyAccountHasWindows: false)
        #expect(signedOut == "No limits yet. Last check: \(FetchError.notSignedIn.userMessage)")
        let timedOut = DashboardSections.limitsEmptyMessage(status: AccountStatus(error: .timeout), anyAccountHasWindows: false)
        #expect(timedOut == "No limits yet. Last check: \(FetchError.timeout.userMessage)")
    }
}
