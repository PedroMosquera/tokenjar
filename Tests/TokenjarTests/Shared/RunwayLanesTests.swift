import AppKit
import SwiftUI
import Testing
@testable import Tokenjar
import TokenjarCore

nonisolated private let now = Date(timeIntervalSince1970: 1_791_660_000)
nonisolated private let day: TimeInterval = 86_400

@MainActor
struct RunwayLanesTests {
    private let runway = Runway(now: now, end: now.addingTimeInterval(Runway.length), lanes: [])

    private func span(_ from: Double, _ to: Double, _ stop: Runway.Stop = .blocked) -> Runway.Span {
        Runway.Span(from: now.addingTimeInterval(from * day), to: now.addingTimeInterval(to * day), stop: stop)
    }

    private func pieces(_ spans: [Runway.Span], resetIn days: Double) -> [Runway.Piece] {
        let resetsAt = now.addingTimeInterval(days * day)
        return runway.pieces(of: Runway.Lane(
            id: "a", provider: .claude, name: "A", shortName: "A", window: UsageWindow(id: "weekly", label: "Week", usedPercent: 60, resetsAt: resetsAt),
            spans: spans, resetsAt: resetsAt, isStale: false
        ))
    }

    @Test func aLaneIsRoomThenTheStopThenUnprojected() {
        let stop = span(1.75, 3.5)
        #expect(pieces([stop], resetIn: 3.5) == [
            Runway.Piece(from: 0, to: 0.25, kind: .room), Runway.Piece(from: 0.25, to: 0.5, kind: .stop(stop)), Runway.Piece(from: 0.5, to: 1, kind: .unprojected),
        ])
    }

    @Test func roomComesBackBetweenAShortStopAndTheRunOut() {
        let short = span(0, 0.875), main = span(1.75, 3.5)
        #expect(pieces([short, main], resetIn: 3.5).map(\.kind) == [.stop(short), .room, .stop(main), .unprojected])
    }

    @Test func nothingIsDrawnPastTheSevenDays() {
        let late = span(3.5, 12), after = span(9, 12)
        #expect(pieces([late], resetIn: 12) == [Runway.Piece(from: 0, to: 0.5, kind: .room), Runway.Piece(from: 0.5, to: 1, kind: .stop(late))])
        #expect(pieces([after], resetIn: 12) == [Runway.Piece(from: 0, to: 1, kind: .room)])
        #expect(pieces([], resetIn: 7) == [Runway.Piece(from: 0, to: 1, kind: .room)])
    }

    @Test func thePopoverUsesShortWordsAndTheDashboardSaysHowLong() {
        let stops = [span(1, 3.75), span(1, 2, .extraUsage), span(1, 2, .overLimit)]
        #expect(stops.map(RunwayStyle.popover.label) == ["Blocked", "Extra", "Over"])
        #expect(stops.map(RunwayStyle.dashboard.label) == ["Blocked 2d 18h", "Extra usage", "Over limit"])
    }

    /// A blocked stretch also needs some of its line left on both sides of the word.
    @Test func aLabelThatDoesNotFitIsLeftOut() {
        #expect(RunwayStyle.labelFits(30, in: 38, stop: .extraUsage))
        #expect(!RunwayStyle.labelFits(30, in: 37, stop: .extraUsage))
        #expect(RunwayStyle.labelFits(30, in: 50, stop: .blocked))
        #expect(!RunwayStyle.labelFits(30, in: 49, stop: .blocked))
    }

    @Test func aStopNowThatIsTooShortToSeeIsFlagged() {
        func flagged(_ spans: [Runway.Span]) -> Bool {
            let resetsAt = now.addingTimeInterval(3.5 * day)
            let window = UsageWindow(id: "weekly", label: "Week", usedPercent: 60, resetsAt: resetsAt)
            let lane = Runway.Lane(id: "a", provider: .claude, name: "A", shortName: "A", window: window, spans: spans, resetsAt: resetsAt, isStale: false)
            return runway.hidesStopNow(of: lane, width: 210)
        }
        #expect(flagged([span(0, 0.1)]))
        #expect(flagged([span(0, 0.1, .extraUsage), span(2, 3.5)]))
        #expect(!flagged([span(0, 0.25)]))
        #expect(!flagged([span(1, 1.1)]))
        #expect(!flagged([]))
    }

    @Test func theNameColumnFitsTheLongestNameUpToACap() {
        let style = RunwayStyle.popover
        #expect(style.nameWidth(["Work"]) < style.nameWidth(["Work", "GitHub Copilot"]))
        #expect(style.nameWidth(["GitHub Copilot"]) < style.nameWidth([String(repeating: "Long name ", count: 9)]))
        #expect(style.nameWidth([String(repeating: "Long name ", count: 9)]) == style.nameWidth([String(repeating: "Long name ", count: 20)]))
    }

    @Test func theNameColumnGrowsWhenTheCapWouldMakeTwoNamesAlike() {
        let style = RunwayStyle.popover
        let capped = style.nameWidth([String(repeating: "Long name ", count: 9)])
        #expect(style.nameWidth(["Google Personal Gemini", "Google Personal Claude and GPT"]) > capped)
        #expect(style.nameWidth(["Work Gemini", "Work Claude and GPT"]) <= capped)
    }

    @Test func theDaysAreTheMidnightsAheadAlsoAcrossAClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Madrid"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 15)))
        let days = RunwayStyle.days(Runway(now: start, end: start.addingTimeInterval(Runway.length), lanes: []), calendar: calendar)
        #expect(days.map { calendar.component(.day, from: $0) } == [23, 24, 25, 26, 27, 28, 29])
        #expect(days.allSatisfy { calendar.component(.hour, from: $0) == 0 })
    }

    private func popoverHeight(_ model: AppModel) -> CGFloat {
        let controller = NSHostingController(rootView: RunwayBlock().environment(model).frame(width: 340))
        controller.sizingOptions = .preferredContentSize
        controller.view.layoutSubtreeIfNeeded()
        return controller.preferredContentSize.height
    }

    @Test func theBlockTakesOneRowPerLaneAndACaptionAndNothingForOneAccount() throws {
        let model = AppModel.preview()
        let paddingAndDays: CGFloat = 34, lanes: CGFloat = 140, caption: CGFloat = 19
        #expect(popoverHeight(model) == paddingAndDays + lanes + caption)
        let others = model.statuses.keys.filter { $0 != "codex" }
        for id in others { model.statuses[id] = nil }
        #expect(popoverHeight(model) == 0)
    }
}
