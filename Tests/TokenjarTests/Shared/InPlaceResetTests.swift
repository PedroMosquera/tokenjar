import Foundation
import Testing
@testable import Tokenjar
import TokenjarCore

@MainActor
struct InPlaceResetTests {
    private let origin = Date(timeIntervalSince1970: 1_780_000_000)
    private func at(_ days: Double) -> Date { origin.addingTimeInterval(days * 86_400) }

    private func sample(_ days: Double, _ used: Double, resetsAt: Double = 7) -> WindowSample {
        WindowSample(accountID: "a", windowID: "weekly", timestamp: at(days), usedPercent: used, resetsAt: at(resetsAt))
    }

    private func start(_ samples: [WindowSample], used: Double, id: String = "weekly", checked: Double = 5) -> Date? {
        let window = UsageWindow(id: id, label: "Week", usedPercent: used, windowMinutes: 10_080, resetsAt: at(7))
        return InPlaceReset.startedAt(of: window, samples: samples, checkedAt: at(checked))
    }

    @Test func clearedUseStartsAtTheLastCheckBeforeIt() {
        #expect(start([sample(1, 40), sample(3, 81), sample(3.1, 0), sample(4, 20)], used: 50) == at(3))
        #expect(start([sample(1, 40), sample(3, 81)], used: 0) == at(3))
    }

    @Test func theLatestOfTwoCounts() {
        #expect(start([sample(1, 40), sample(1.1, 0), sample(3, 81), sample(3.1, 0), sample(4, 20)], used: 50) == at(3))
    }

    @Test func aZeroThatBouncesBackIsNoReset() {
        #expect(start([sample(3, 40), sample(3.1, 0), sample(3.2, 41)], used: 60) == nil)
        #expect(start([sample(3, 40), sample(3.1, 0), sample(3.2, 39)], used: 60) == nil)
    }

    @Test func useThatComesBackBelowTheOldLevelIsStillAReset() {
        #expect(start([sample(3, 10), sample(3.1, 0), sample(3.2, 1)], used: 60) == at(3))
        #expect(start([sample(3, 100), sample(3.1, 0), sample(4, 95)], used: 96) == at(3))
    }

    /// Opening the popover forces a check, so a lagging answer can come back twice within seconds.
    @Test func twoZerosThatBounceBackSoonAreNoReset() {
        let zeros = [sample(3, 40), sample(3.1, 0), sample(3.11, 0)]
        #expect(start(zeros + [sample(3.12, 41)], used: 55) == nil)
        #expect(start(zeros + [sample(4, 41)], used: 55) == at(3))
    }

    /// Failed live checks return the provider's saved copy of an answer, which is timed a moment after the live one.
    @Test func theSameReadingTwiceDoesNotConfirmItself() {
        #expect(start([sample(3, 40), sample(3.1, 0), sample(3.1, 0), sample(3.2, 41)], used: 60) == nil)
        #expect(start([sample(3, 40), sample(3.1, 0), sample(3.1 + 2.0 / 86_400, 0), sample(4, 41)], used: 60) == nil)
    }

    /// Moving to a bigger plan rescales the same use, and measuring that from the upgrade would warn far too early.
    @Test func aDropThatLeavesUseBehindIsNoReset() {
        #expect(start([sample(3, 100), sample(3.1, 20)], used: 22) == nil)
        #expect(start([sample(3, 100), sample(3.1, 5)], used: 6) == nil)
    }

    @Test func anOrdinaryCycleHasNone() {
        #expect(start([sample(0.1, 0), sample(1, 20), sample(3, 40)], used: 60) == nil)
        #expect(start([sample(1, 21, resetsAt: 6), sample(1.1, 0), sample(3, 15)], used: 18) == nil)
    }

    @Test func aRaisedSpendLimitIsNoReset() {
        #expect(start([sample(3, 20), sample(3.1, 1), sample(4, 2)], used: 15, id: UsageWindow.spendCapID) == nil)
    }

    /// A provider's saved copy can predate the checks that saw the reset.
    @Test func checksNewerThanTheReadingAreLeftOut() {
        #expect(start([sample(1, 40), sample(3, 81), sample(3.1, 0), sample(3.2, 0)], used: 45, checked: 2) == nil)
    }

    /// Runs one check per reading, `minutes` apart, against a Codex week with 4 days left at the first. The app quits
    /// and opens again before the reading at `relaunchAt`.
    private func lastWindow(
        after readings: [(minutes: Double, used: Double)], clockOffset: TimeInterval = 0, relaunchAt: Int? = nil
    ) async throws -> (window: UsageWindow, first: Date, now: Date) {
        let home = try ModelHome()
        defer { home.remove() }
        try home.makeDirectory(".codex")
        let account = AccountConfig(id: "codex", provider: .codex, label: "Pro", refreshMinutes: 10)
        try home.writeConfig(AppConfig(accounts: [account]))
        let log = FetchLog(), clock = TestClock()
        clock.advance(clockOffset)
        let first = clock.now
        let reset = first.addingTimeInterval(4 * 86_400)
        nonisolated(unsafe) var answer = UsageSnapshot(accountID: "codex", provider: .codex, plan: nil, windows: [], fetchedAt: first, source: "test", notes: [])
        func launch() -> AppModel {
            let model = AppModel(paths: home.paths, fetcher: { _ in FakeFetcher(log: log) { _ in .success(answer) } }, clock: { clock.now })
            model.loadState()
            return model
        }
        var model = launch()
        for (index, reading) in readings.enumerated() {
            if index == relaunchAt { model = launch() }
            clock.advance(reading.minutes * 60)
            answer.windows = [UsageWindow(id: "weekly", label: "Week", usedPercent: reading.used, windowMinutes: 10_080, resetsAt: reset)]
            answer.fetchedAt = clock.now
            await model.refresh(force: true)?.value
        }
        return (try #require(model.statuses["codex"]?.snapshot?.windows.first), first, clock.now)
    }

    /// 60 % in the 2 days after the clear, with 2 days left.
    @Test func aRefreshMeasuresPaceFromTheClear() async throws {
        let last = try await lastWindow(after: [(0, 80), (10, 0), (10, 1), (2 * 1_440 - 20, 60)])
        #expect(last.window.startedAt == last.first)
        #expect(Pace.compute(last.window, now: last.now)?.runsOutBeforeReset == true)
    }

    /// The store holds back a repeated reading, so the second zero is in no stored sample when the Mac wakes at 60 %.
    @Test func aRepeatedZeroBeforeSleepConfirmsTheClear() async throws {
        let last = try await lastWindow(after: [(0, 40), (10, 0), (10, 0), (1_420, 60)])
        #expect(last.window.startedAt == last.first)
    }

    /// A time read back from the store differs from the one in memory by less than a microsecond.
    @Test func aFalseZeroBeforeSleepDoesNotConfirmItselfThroughTheStore() async throws {
        let offset = 3 * TestClock().now.timeIntervalSinceReferenceDate.ulp
        let last = try await lastWindow(after: [(0, 60), (10, 0), (480, 61)], clockOffset: offset)
        #expect(last.window.startedAt == nil)
    }

    /// The second zero was only in memory, so after a relaunch the stored samples no longer confirm the clear.
    @Test func aRelaunchKeepsTheClear() async throws {
        let readings = [(0.0, 40.0), (10, 0), (10, 0), (1_420, 50), (10, 50), (10, 51)]
        for count in 4...6 {
            let last = try await lastWindow(after: Array(readings.prefix(count)), relaunchAt: 3)
            #expect(last.window.startedAt == last.first)
        }
    }

    @Test func aFalseZeroIsNotKeptFromTheCheckThatSawIt() async throws {
        let last = try await lastWindow(after: [(0, 40), (10, 0), (10, 41), (10, 42)])
        #expect(last.window.startedAt == nil)
    }
}
