import SwiftUI
import TokenjarCore

/// The next 7 days of every limit, above the cards and styled as one of them.
struct RunwayBlock: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let runway = Runway.make(accounts: model.popoverAccounts, statuses: model.statuses, config: model.config, now: model.popoverNow) {
            VStack(alignment: .leading, spacing: 6) {
                RunwayLanes(runway: runway, style: .popover, heading: "Next 7 days")
                RunwayKey()
            }
            .padding(.horizontal, PopoverView.cardPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .popoverCard()
        }
    }
}
