import AppKit
import SwiftUI
import Testing
@testable import Tokenjar
import TokenjarCore

nonisolated private let now = Date(timeIntervalSince1970: 1_791_660_000)

@MainActor
struct RunwayCardTests {
    private let runway = Runway(now: now, end: now.addingTimeInterval(Runway.length), lanes: [])

    @Test func thePointerPicksAMomentInsideTheSevenDays() {
        let picked: [Date] = [-5, 0, 200, 400, 900].map { RunwayCard.date(atX: $0, width: 400, runway: runway) }
        let offsets: [TimeInterval] = picked.map { $0.timeIntervalSince(now) }
        #expect(offsets == [0, 0, 302_400, 604_800, 604_800])
        #expect(RunwayCard.date(atX: 10, width: 0, runway: runway) == now)
    }

    @Test func anArrowKeyMovesAnHourAndStopsAtTheEnds() {
        let hour: TimeInterval = 3_600
        #expect(RunwayCard.step(nil, byHours: 1, runway: runway) == now.addingTimeInterval(hour))
        #expect(RunwayCard.step(now.addingTimeInterval(5 * hour), byHours: -1, runway: runway) == now.addingTimeInterval(4 * hour))
        #expect(RunwayCard.step(now, byHours: -1, runway: runway) == now)
        #expect(RunwayCard.step(runway.end, byHours: 1, runway: runway) == runway.end)
    }

    private func height(_ model: AppModel) -> CGFloat {
        let controller = NSHostingController(rootView: RunwayCard(accounts: model.accounts).environment(model).frame(width: 600))
        controller.sizingOptions = .preferredContentSize
        controller.view.layoutSubtreeIfNeeded()
        return controller.preferredContentSize.height
    }

    @Test func theCardNeedsTwoLanes() {
        let model = AppModel.preview()
        #expect(height(model) > 180)
        for id in model.statuses.keys where id != "codex" { model.statuses[id] = nil }
        #expect(height(model) == 0)
    }
}
