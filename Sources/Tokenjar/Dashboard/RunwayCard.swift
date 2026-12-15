import SwiftUI
import TokenjarCore

/// The next 7 days of every limit on All accounts. Pointing at a moment answers who is at their limit then.
struct RunwayCard: View {
    @Environment(AppModel.self) private var model
    var accounts: [AccountConfig]
    // Explicit State storage: the SDK's @State is a macro whose plugin ships only with Xcode.
    private let lookAheadState: State<Date?>

    init(accounts: [AccountConfig], lookAhead: Date? = nil) {
        self.accounts = accounts
        lookAheadState = State(initialValue: lookAhead)
    }

    var body: some View {
        if let runway = Runway.make(accounts: accounts, statuses: model.statuses, config: model.config, now: model.now) {
            let chosen = lookAheadState.projectedValue
            let held = Binding(get: { runway.held(chosen.wrappedValue) }, set: { chosen.wrappedValue = $0 })
            let lookAhead = held.wrappedValue
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(runway.title(at: lookAhead))
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        // One line at any moment, or the lanes would jump under the pointer.
                        Text(runway.detail(at: lookAhead))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    Spacer(minLength: 12)
                    RunwayLegend()
                }
                RunwayLanes(runway: runway, style: .dashboard, lookAhead: held)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardSurface()
        }
    }

    static func date(atX x: CGFloat, width: CGFloat, runway: Runway) -> Date {
        guard width > 0 else { return runway.now }
        return runway.now.addingTimeInterval(min(1, max(0, x / width)) * runway.end.timeIntervalSince(runway.now))
    }

    static func step(_ date: Date?, byHours hours: Int, runway: Runway) -> Date {
        min(runway.end, max(runway.now, (date ?? runway.now).addingTimeInterval(Double(hours) * 3_600)))
    }
}

/// Takes the pointer, the arrow keys and VoiceOver's adjust gesture over the lanes.
struct RunwayPointer: View {
    var runway: Runway
    var date: Binding<Date?>

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): date.wrappedValue = RunwayCard.date(atX: location.x, width: proxy.size.width, runway: runway)
                    case .ended: date.wrappedValue = nil
                    }
                }
        }
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .left: move(-1)
            case .right: move(1)
            default: break
            }
        }
        .onExitCommand { date.wrappedValue = nil }
        .accessibilityElement()
        .accessibilityLabel("Look ahead")
        .accessibilityValue("\(runway.title(at: date.wrappedValue)). \(runway.detail(at: date.wrappedValue))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(6)
            case .decrement: move(-6)
            @unknown default: break
            }
        }
    }

    private func move(_ hours: Int) {
        date.wrappedValue = RunwayCard.step(date.wrappedValue, byHours: hours, runway: runway)
    }
}
