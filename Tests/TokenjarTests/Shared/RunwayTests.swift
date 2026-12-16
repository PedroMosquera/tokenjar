import Foundation
import Testing
@testable import Tokenjar
import TokenjarCore

nonisolated private let now = Date(timeIntervalSince1970: 1_791_660_000)
nonisolated private let day: TimeInterval = 86_400
nonisolated private let week = 10_080
nonisolated private let month = 44_640

nonisolated private func window(
    _ id: String, _ label: String = "Week", used: Double, minutes: Int? = week, resetIn: TimeInterval?, notStarted: Bool = false, style: LimitStyle? = nil
) -> UsageWindow {
    UsageWindow(
        id: id, label: label, usedPercent: used, windowMinutes: minutes, resetsAt: resetIn.map { now.addingTimeInterval($0) }, notStarted: notStarted,
        limitStyle: style
    )
}

/// 71 % with 3.75 days gone of 7: runs out about 1.5 days from now, well before the reset.
nonisolated private func runningOut(style: LimitStyle? = nil) -> UsageWindow {
    window("weekly", used: 71, resetIn: 3.25 * day, style: style)
}

nonisolated private let calm = window("weekly", used: 20, resetIn: 3 * day)

@MainActor
private func runway(_ entries: [(id: String, provider: ProviderID, label: String, windows: [UsageWindow])], fetchedAgo: TimeInterval = 0) -> Runway? {
    let accounts = entries.map { AccountConfig(id: $0.id, provider: $0.provider, label: $0.label) }
    let statuses = entries.reduce(into: [String: AccountStatus]()) { result, entry in
        let fetchedAt = now.addingTimeInterval(-fetchedAgo)
        let snapshot = UsageSnapshot(accountID: entry.id, provider: entry.provider, windows: entry.windows, fetchedAt: fetchedAt, source: "test")
        result[entry.id] = AccountStatus(snapshot: snapshot, error: nil, lastAttempt: fetchedAt)
    }
    return Runway.make(accounts: accounts, statuses: statuses, config: AppConfig(), now: now)
}

/// The second account is there because `Runway.make` gives nothing for a single lane.
@MainActor
private func lane(_ windows: [UsageWindow]) throws -> Runway.Lane {
    let made = try #require(runway([("a", .claude, "Work", windows), ("b", .codex, "Pro", [calm])]))
    return try #require(made.lanes.first { $0.id.hasPrefix("a|") })
}

@MainActor
struct RunwayLaneTests {
    @Test(arguments: [(nil, .blocked), (.credits, .extraUsage), (.overage, .overLimit)] as [(LimitStyle?, Runway.Stop)])
    func aRunOutLastsFromTheVerdictsDateToTheReset(style: LimitStyle?, stop: Runway.Stop) throws {
        let window = runningOut(style: style)
        let verdict = try #require(PaceVerdict.make(windows: [window], config: MenuBarConfig(), now: now))
        guard case .runsOut(_, let at) = verdict.kind else {
            Issue.record("expected runsOut, got \(verdict.kind)")
            return
        }
        #expect(try lane([window]).spans == [Runway.Span(from: at, to: now.addingTimeInterval(3.25 * day), stop: stop)])
    }

    @Test func aShareOfACompanyPoolNeverStops() throws {
        #expect(try lane([runningOut(style: .share)]).spans.isEmpty)
        #expect(try lane([window("weekly", used: 100, resetIn: 3 * day, style: .share)]).spans.isEmpty)
    }

    @Test func overuseBelowHalfIsNotDrawnAsARunOut() throws {
        #expect(try lane([window("weekly", used: 45, resetIn: 5 * day)]).spans.isEmpty)
    }

    /// `Pace` has no verdict before 5 % of a cycle has passed.
    @Test func aLimitFullInItsFirstHourIsBlockedFromNow() throws {
        let reset = 7 * day - 3_600
        #expect(try lane([window("weekly", used: 100, resetIn: reset)]).spans == [Runway.Span(from: now, to: now.addingTimeInterval(reset), stop: .blocked)])
    }

    @Test func aFullShortLimitComesBeforeTheWeeksRunOut() throws {
        let spans = try lane([window("session", "5-hour", used: 100, minutes: 300, resetIn: 3_600), runningOut()]).spans
        #expect(spans.count == 2)
        #expect(spans.first == Runway.Span(from: now, to: now.addingTimeInterval(3_600), stop: .blocked))
    }

    /// Nothing is used while a limit blocks, so a run-out due in that time keeps what it had left for afterwards.
    @Test(arguments: [(5.0, 80.0, 12.0), (2.0, 92.0, 12.0)])
    func aRunOutDueWhileTheWeekIsFullComesLater(weekResetIn: Double, monthUsed: Double, monthResetIn: Double) throws {
        let monthly = window("monthly", "Month", used: monthUsed, minutes: month, resetIn: monthResetIn * day)
        guard case .runsOut(_, let due) = try #require(PaceVerdict.make(windows: [monthly], config: MenuBarConfig(), now: now)).kind else {
            Issue.record("expected a run-out")
            return
        }
        let weekReset = now.addingTimeInterval(weekResetIn * day)
        try #require(due < weekReset)
        let made = try lane([window("weekly", used: 100, resetIn: weekResetIn * day), monthly])
        #expect(made.spans.first == Runway.Span(from: now, to: weekReset, stop: .blocked))
        let later = try #require(made.spans.last)
        #expect(abs(later.from.timeIntervalSince(weekReset) - due.timeIntervalSince(now)) < 1)
        #expect(later.to == now.addingTimeInterval(monthResetIn * day))
    }

    @Test func aRunOutDoesNotJumpWhileNothingIsUsed() throws {
        let resets: (week: TimeInterval, month: TimeInterval) = (5 * day, 12 * day)
        var starts: [TimeInterval] = []
        for hours in stride(from: 0.0, through: 24, by: 6) {
            let passed: TimeInterval = hours * 3_600
            let made = try lane([
                window("weekly", used: 100, resetIn: resets.week - passed), window("monthly", "Month", used: 80, minutes: month, resetIn: resets.month - passed),
            ])
            try #require(made.spans.count == 2)
            starts.append(made.spans[1].from.timeIntervalSince(now) + passed)
        }
        for (earlier, later) in zip(starts, starts.dropFirst()) {
            #expect(abs(later - earlier) < 4 * 3_600)
        }
    }

    @Test func aRunOutPushedPastItsOwnResetIsGone() throws {
        let made = try lane([window("session", "5-hour", used: 100, minutes: 300, resetIn: 4 * 3_600), window("weekly", used: 98.2, resetIn: 6 * 3_600)])
        #expect(made.spans == [Runway.Span(from: now, to: now.addingTimeInterval(4 * 3_600), stop: .blocked)])
        #expect(made.resetsAt == now.addingTimeInterval(6 * 3_600))

        let behindAFullWeek = try lane([window("weekly", used: 100, resetIn: 5 * day), window("monthly", "Month", used: 85, minutes: month, resetIn: 8 * day - 3_600)])
        #expect(behindAFullWeek.spans.count == 1)
        #expect(behindAFullWeek.resetsAt == now.addingTimeInterval(5 * day))
    }

    @Test func aFullLimitThatBillsDoesNotDelayARunOut() throws {
        let made = try lane([window("session", "5-hour", used: 100, minutes: 300, resetIn: 4 * 3_600, style: .credits), window("weekly", used: 98.2, resetIn: 2 * day)])
        #expect(made.spans.map(\.stop) == [.extraUsage, .blocked])
        #expect(try #require(made.spans.last).from < now.addingTimeInterval(4 * 3_600))
    }

    /// Every mix of full and calm limits, also in the first 5 % of a cycle, where `PaceVerdict` is silent.
    @Test(arguments: [0.5, 6.8], [1.0, 29.0])
    func aLaneIsBlockedNowUntilTheLastFullLimitResets(weekResetIn: Double, monthResetIn: Double) throws {
        for mix in 0..<8 {
            let resets: [TimeInterval] = [3 * 3_600, weekResetIn * day, monthResetIn * day]
            let full: [Bool] = [mix & 1 != 0, mix & 2 != 0, mix & 4 != 0]
            let made = try lane([
                window("session", "5-hour", used: full[0] ? 100 : 5, minutes: 300, resetIn: resets[0]),
                window("weekly", used: full[1] ? 100 : 1, resetIn: resets[1]),
                window("monthly", "Month", used: full[2] ? 100 : 1, minutes: month, resetIn: resets[2]),
            ])
            let last: TimeInterval? = zip(full, resets).filter(\.0).map(\.1).max()
            let expected: [Runway.Span] = last.map { [Runway.Span(from: now, to: now.addingTimeInterval($0), stop: .blocked)] } ?? []
            #expect(made.spans == expected, "mix \(mix)")
            if let last { #expect(made.resetsAt >= now.addingTimeInterval(last), "mix \(mix)") }
        }
    }

    @Test func everyLongLimitThatWillRunOutIsDrawn() throws {
        let week = window("weekly", used: 80, resetIn: 2 * day), month = window("monthly", "Month", used: 80, minutes: month, resetIn: 14 * day)
        let runOuts: [Date] = [week, month].compactMap { window in
            guard case .runsOut(_, let at) = PaceVerdict.make(windows: [window], config: MenuBarConfig(), now: now)?.kind else { return nil }
            return at
        }
        try #require(runOuts.count == 2)
        let made = try lane([week, month])
        #expect(made.spans.map(\.from) == runOuts)
        #expect(made.spans.map(\.to) == [now.addingTimeInterval(2 * day), now.addingTimeInterval(14 * day)])
        #expect(made.resetsAt == now.addingTimeInterval(14 * day))
    }

    @Test func aFullLimitCanOutlastTheOneTheLaneFollows() throws {
        let made = try lane([window("weekly", used: 100, resetIn: 3_600), window("session", "5-hour", used: 100, minutes: 300, resetIn: 4 * 3_600)])
        #expect(made.window.id == "weekly")
        #expect(made.resetsAt == now.addingTimeInterval(4 * 3_600))
    }

    @Test func aFullLimitThatBillsGivesWayToOneThatBlocks() throws {
        let made = try lane([window("monthly", "Month", used: 100, minutes: month, resetIn: 5 * day, style: .credits), window("weekly", used: 100, resetIn: day)])
        #expect(made.spans == [
            Runway.Span(from: now, to: now.addingTimeInterval(day), stop: .blocked),
            Runway.Span(from: now.addingTimeInterval(day), to: now.addingTimeInterval(5 * day), stop: .extraUsage),
        ])
    }

    @Test(arguments: [60.0, 100.0])
    func claudesExtraUsageCapIsNotALimitOfItsOwn(used: Double) throws {
        let made = try lane([
            window("session", "5-hour", used: 100, minutes: 300, resetIn: 3_000), window("weekly", used: 40, resetIn: 4 * day),
            window(UsageWindow.spendCapID, "Extra usage", used: used, minutes: month, resetIn: 21 * day),
        ])
        #expect(made.window.id == "weekly")
        #expect(made.spans == [Runway.Span(from: now, to: now.addingTimeInterval(3_000), stop: .blocked)])
    }

    @Test func aClaudeSeatBilledPerUseKeepsItsLane() throws {
        #expect(try lane([window(UsageWindow.spendCapID, "Spend limit", used: 35, minutes: month, resetIn: 21 * day, style: .overage)]).spans.isEmpty)
    }

    @Test(arguments: [nil, .credits, .overage] as [LimitStyle?])
    func aFullLimitWithNoResetDateHasNoLane(style: LimitStyle?) throws {
        let made = try #require(runway([
            ("a", .codex, "Pro", [calm, window("session", "5-hour", used: 100, minutes: 300, resetIn: nil, style: style)]),
            ("b", .kimi, "Kimi", [calm]), ("c", .claude, "Work", [calm]),
        ]))
        #expect(made.lanes.map(\.id) == ["b|weekly", "c|weekly"])
    }

    @Test func withNothingUrgentTheLaneFollowsTheCardsChart() throws {
        let windows = [
            window("session", "5-hour", used: 70, minutes: 300, resetIn: 3_600), window("weekly", used: 45, resetIn: 3 * day),
            window("monthly", "Month", used: 55, minutes: month, resetIn: 12 * day),
        ]
        #expect(try lane(windows).window.id == "weekly")
    }

    @Test func aShortLimitWithRoomIsNotDrawn() throws {
        #expect(try lane([window("session", "5-hour", used: 96, minutes: 300, resetIn: 4 * 3_600), calm]).spans.isEmpty)
    }

    @Test func theMostUrgentLongLimitIsTheOneDrawn() throws {
        let monthly = window("monthly", "Month", used: 61, minutes: month, resetIn: 14 * day)
        #expect(try lane([window("weekly", used: 45, resetIn: 3 * day), monthly]).window.id == "monthly")
    }

    @Test func aSingleModelsWeekIsLeftToItsCard() throws {
        let lane = try lane([window("weekly:fable", "Week · Fable", used: 100, resetIn: 3 * day), calm])
        #expect(lane.window.id == "weekly")
        #expect(lane.spans.isEmpty)
    }

    @Test(arguments: [
        window("spend-cap", used: 100, resetIn: 3 * day, style: .extras),
        window("weekly", used: 80, resetIn: nil),
        window("weekly", used: 80, minutes: nil, resetIn: 3 * day),
        window("weekly", used: 80, resetIn: -60),
        window("session", used: 80, minutes: 300, resetIn: 3_600),
    ])
    func noLaneWithoutALongLimitThatIsRunning(window: UsageWindow) throws {
        let made = try #require(runway([("a", .claude, "Work", [window]), ("b", .codex, "Pro", [calm]), ("c", .kimi, "Kimi", [calm])]))
        #expect(made.lanes.map(\.id) == ["b|weekly", "c|weekly"])
    }

    @Test(arguments: [7 * day, nil])
    func anAccountWhoseWeekHasNotStartedHasRoomAllWeek(resetIn: TimeInterval?) throws {
        let idle = try lane([window("session", "5-hour", used: 2, minutes: 300, resetIn: 4 * 3_600), window("weekly", used: 0, resetIn: resetIn, notStarted: true)])
        #expect(idle.spans.isEmpty)
        #expect(idle.sentence(now: now) == "Room for the next 7 days")
        let running = try lane([window("weekly", used: 0, resetIn: 7 * day, notStarted: true), window("monthly", "Month", used: 61, minutes: month, resetIn: 14 * day)])
        #expect(running.window.id == "monthly")
    }

    @Test func eachStartedPoolGetsALane() throws {
        let made = try #require(runway([("g", .antigravity, "Google", [
            window("gemini:session", "Gemini · 5-hour", used: 22, minutes: 300, resetIn: 3 * 3_600),
            window("gemini:weekly", "Gemini · Week", used: 38, resetIn: 4 * day),
            window("claude-and-gpt:session", "Claude and GPT · 5-hour", used: 100, minutes: 300, resetIn: 3_600),
            window("claude-and-gpt:weekly", "Claude and GPT · Week", used: 30, resetIn: 4 * day),
            window("argon:weekly", "Gemini 4 Argon · Week", used: 0, resetIn: 7 * day, notStarted: true),
        ])]))
        #expect(made.lanes.map(\.shortName) == ["Gemini", "Claude and GPT"])
        #expect(made.lanes.map(\.spans.count) == [0, 1])
    }

    @Test func noTwoLanesShareAName() throws {
        let pools = [window("gemini:weekly", "Gemini · Week", used: 38, resetIn: 4 * day), window("claude:weekly", "Claude · Week", used: 30, resetIn: 4 * day)]
        let made = try #require(runway([
            ("a", .claude, "Personal", [calm]), ("b", .claude, "Work", [calm]), ("c", .codex, "Pro", [calm]),
            ("g", .antigravity, "Home", pools), ("h", .antigravity, "Office", pools),
        ]))
        #expect(made.lanes.map(\.shortName) == ["Personal", "Work", "Codex", "Home Gemini", "Home Claude", "Office Gemini", "Office Claude"])
        #expect(Set(made.lanes.map(\.name)).count == 7)
    }

    @Test func oneLaneAloneIsNotShown() {
        #expect(runway([("a", .claude, "Work", [calm])]) == nil)
        #expect(runway([]) == nil)
    }

    @Test func oldDataIsMarked() throws {
        let entries = [(id: "a", provider: ProviderID.claude, label: "Work", windows: [calm]), (id: "b", provider: .codex, label: "Pro", windows: [calm])]
        #expect(try #require(runway(entries, fetchedAgo: 0)).lanes.map(\.isStale) == [false, false])
        #expect(try #require(runway(entries, fetchedAgo: 2 * day)).lanes.map(\.isStale) == [true, true])
    }

    @Test func everyPreviewLaneAgreesWithTheVerdictOfItsLimit() throws {
        let model = AppModel.preview()
        let made = try #require(Runway.make(accounts: model.popoverAccounts, statuses: model.statuses, config: model.config, now: model.popoverNow))
        #expect(made.lanes.count == 7)
        for lane in made.lanes {
            var expected: Date?
            if case .runsOut(_, let at) = PaceVerdict.make(windows: [lane.window], config: model.config.menuBar, now: model.popoverNow)?.kind { expected = at }
            #expect(lane.spans.last?.from == expected, "\(lane.name)")
        }
        #expect(made.lanes.filter { !$0.spans.isEmpty }.map(\.shortName) == ["Work", "OpenCode Go", "Claude and GPT"])
    }
}

@MainActor
struct RunwayLookAheadTests {
    private static let span = Runway.Span(from: now.addingTimeInterval(day), to: now.addingTimeInterval(2 * day), stop: .blocked)

    private static func lane(_ name: String, spans: [Runway.Span] = [], resetIn: TimeInterval = 2 * day) -> Runway.Lane {
        Runway.Lane(
            id: name, provider: .claude, name: name, shortName: name, window: window("weekly", used: 60, resetIn: resetIn), spans: spans,
            resetsAt: now.addingTimeInterval(resetIn), isStale: false
        )
    }

    private static func runway(_ lanes: [Runway.Lane]) -> Runway {
        Runway(now: now, end: now.addingTimeInterval(Runway.length), lanes: lanes)
    }

    @Test func aStopCountsFromItsStartUpToItsEnd() {
        let lane = Self.lane("Work", spans: [Self.span])
        #expect(lane.stop(at: Self.span.from.addingTimeInterval(-1)) == nil)
        #expect(lane.stop(at: Self.span.from) == .blocked)
        #expect(lane.stop(at: Self.span.to.addingTimeInterval(-1)) == .blocked)
        #expect(lane.stop(at: Self.span.to) == nil)
    }

    @Test func theTitleCountsWhoIsAtTheirLimitThen() {
        var paid = Self.span
        paid.stop = .extraUsage
        let then = now.addingTimeInterval(1.5 * day)
        let both = Self.runway([Self.lane("Work", spans: [paid]), Self.lane("Codex", spans: [Self.span]), Self.lane("Kimi")])
        #expect(both.title(at: nil) == "Next 7 days")
        #expect(both.title(at: then).hasSuffix(": 2 at their limit"))
        #expect(both.detail(at: then) == "Work is on extra usage. Codex is blocked.")
        #expect(Self.runway([Self.lane("Codex", spans: [Self.span])]).title(at: then).hasSuffix(": 1 at its limit"))
        #expect(both.title(at: now).hasSuffix(": none at their limit"))
        #expect(both.detail(at: now) == "At the current pace, and only up to each limit's next reset.")
    }

    @Test func atRestTheDetailSaysHowTheWeekLooks() {
        let full = Runway.Span(from: now, to: now.addingTimeInterval(day), stop: .blocked)
        #expect(Self.runway([Self.lane("A"), Self.lane("B")]).detail(at: nil) == "None of these is set to run out in the next 7 days.")
        #expect(Self.runway([Self.lane("A", spans: [Self.span]), Self.lane("B")]).detail(at: nil) == "None of these is at its limit now. 1 runs short before it resets.")
        #expect(Self.runway([Self.lane("A", spans: [full]), Self.lane("B", spans: [Self.span])]).detail(at: nil) == "1 is at its limit now. 1 more runs short before it resets.")
        #expect(Self.runway([Self.lane("A", spans: [full]), Self.lane("B", spans: [full])]).detail(at: nil) == "2 are at their limit now.")
    }

    @Test func theSentenceNamesTheTimes() {
        func at(_ offset: TimeInterval) -> String { Format.clockTime(now.addingTimeInterval(offset), now: now, atToday: false) }
        var paid = Self.span
        paid.stop = .extraUsage
        let full = Runway.Span(from: now, to: now.addingTimeInterval(2 * day), stop: .blocked)
        #expect(Self.lane("A", spans: [paid]).sentence(now: now) == "Extra usage from \(at(day)) to \(at(2 * day))")
        #expect(Self.lane("A", spans: [full]).sentence(now: now) == "Blocked until \(at(2 * day))")
        #expect(Self.lane("A").sentence(now: now) == "Room until it resets \(at(2 * day))")
        #expect(Self.lane("A", resetIn: 20 * day).sentence(now: now) == "Room for the next 7 days")
    }

    @Test func aChosenMomentMovesWithTheClock() {
        let full = Runway.Span(from: now, to: now.addingTimeInterval(day), stop: .blocked)
        let runway = Self.runway([Self.lane("A", spans: [full])])
        #expect(runway.held(nil) == nil)
        #expect(runway.held(now.addingTimeInterval(-30)) == now)
        #expect(runway.held(now.addingTimeInterval(day)) == now.addingTimeInterval(day))
        #expect(runway.held(now.addingTimeInterval(9 * day)) == runway.end)
    }

    @Test func positionsStayInsideTheSevenDays() {
        let runway = Self.runway([Self.lane("A")])
        let offsets: [TimeInterval] = [-86_400, 0, 302_400, 604_800, 1_728_000]
        let fractions: [Double] = offsets.map { runway.fraction(now.addingTimeInterval($0)) }
        #expect(fractions == [0, 0, 0.5, 1, 1])
    }
}
