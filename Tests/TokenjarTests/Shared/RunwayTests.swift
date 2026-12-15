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

/// The lane of a Claude account with `windows`, beside a calm Codex one so that there are two.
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

    @Test func aShortLimitNeverOverlapsTheRunOut() throws {
        let spans = try lane([window("session", "5-hour", used: 100, minutes: 300, resetIn: 5 * 3_600), window("weekly", used: 99, resetIn: 3 * day)]).spans
        #expect(spans.count == 2)
        #expect(spans.first?.to == spans.last?.from)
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
        #expect(both.detail(at: now) == "At today's pace, and only up to each limit's next reset.")
    }

    @Test func atRestTheDetailSaysHowTheWeekLooks() {
        let full = Runway.Span(from: now, to: now.addingTimeInterval(day), stop: .blocked)
        #expect(Self.runway([Self.lane("A"), Self.lane("B")]).detail(at: nil) == "Every limit has room until it resets.")
        #expect(Self.runway([Self.lane("A", spans: [Self.span]), Self.lane("B")]).detail(at: nil) == "Every limit has room now. 1 runs short before it resets.")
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

    @Test func positionsStayInsideTheSevenDays() {
        let runway = Self.runway([Self.lane("A")])
        let offsets: [TimeInterval] = [-86_400, 0, 302_400, 604_800, 1_728_000]
        let fractions: [Double] = offsets.map { runway.fraction(now.addingTimeInterval($0)) }
        #expect(fractions == [0, 0, 0.5, 1, 1])
    }
}
