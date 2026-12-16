import AppKit
import SwiftUI
import TokenjarCore

/// Sizes of the lanes on one surface, in points.
struct RunwayStyle {
    var rowHeight: CGFloat
    var barHeight: CGFloat
    var corner: CGFloat
    /// The thinner stretch after a reset.
    var trackHeight: CGFloat
    var markHeight: CGFloat
    var logoSize: CGFloat
    var logoGap: CGFloat
    var nameStyle: NSFont.TextStyle
    var maxNameWidth: CGFloat
    var columnGap: CGFloat
    var isCompact: Bool

    static let popover = RunwayStyle(
        rowHeight: 20, barHeight: 5, corner: 2.5, trackHeight: 2.5, markHeight: 11, logoSize: 12, logoGap: 6, nameStyle: .subheadline, maxNameWidth: 88,
        columnGap: 8, isCompact: true
    )
    static let dashboard = RunwayStyle(
        rowHeight: 24, barHeight: 7, corner: 3.5, trackHeight: 3, markHeight: 14, logoSize: 13, logoGap: 7, nameStyle: .callout, maxNameWidth: 170,
        columnGap: 12, isCompact: false
    )

    static let axisHeight: CGFloat = 14
    static let axisGap: CGFloat = 4
    static let labelGap: CGFloat = 4
    static let labelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let dayFont = NSFont.systemFont(ofSize: 10, weight: .medium)

    static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    func label(_ span: Runway.Span) -> String {
        switch span.stop {
        case .blocked: isCompact ? "Blocked" : "Blocked \(Format.duration(span.to.timeIntervalSince(span.from)))"
        case .extraUsage: isCompact ? "Extra" : "Extra usage"
        case .overLimit: isCompact ? "Over" : "Over limit"
        }
    }

    /// The logo and name column, as wide as its longest name up to a cap, which loosens when it would cut two names to
    /// the same text.
    func nameWidth(_ names: [String]) -> CGFloat {
        let font = NSFont.preferredFont(forTextStyle: nameStyle)
        let longest = names.map { Self.textWidth($0, font) }.max() ?? 0
        guard longest > maxNameWidth else { return logoSize + logoGap + longest }
        let cut = Set(names.map { Self.cut($0, to: maxNameWidth, font) })
        let cap = cut.count < Set(names).count ? maxNameWidth * 1.7 : maxNameWidth
        return logoSize + logoGap + min(cap, longest)
    }

    private static func cut(_ name: String, to width: CGFloat, _ font: NSFont) -> String {
        guard textWidth(name, font) > width else { return name }
        var start = name
        while !start.isEmpty, textWidth(start + "\u{2026}", font) > width { start.removeLast() }
        return start
    }

    /// The line of a blocked stretch must stay visible on both sides of its word.
    static func labelFits(_ width: CGFloat, in space: CGFloat, stop: Runway.Stop) -> Bool {
        width + 2 * (stop == .blocked ? labelGap + 6 : labelGap) <= space
    }

    /// Each midnight ahead, where a day starts on the axis.
    static func days(_ runway: Runway, calendar: Calendar = .current) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: runway.now)
        while let next = calendar.date(byAdding: .day, value: 1, to: day), next < runway.end {
            days.append(next)
            day = next
        }
        return days
    }
}

extension Runway {
    /// One stretch of a lane, placed from 0 to 1 along the 7 days.
    struct Piece: Equatable {
        enum Kind: Equatable { case room, stop(Span), unprojected }
        var from: Double
        var to: Double
        var kind: Kind
    }

    /// Whether a limit that is full now would be a speck on a lane this wide, as a 5-hour one is.
    func hidesStopNow(of lane: Lane, width: CGFloat) -> Bool {
        guard let first = pieces(of: lane).first, case .stop = first.kind else { return false }
        return width * first.to < 6
    }

    /// The whole lane in order, with no gaps.
    func pieces(of lane: Lane) -> [Piece] {
        var pieces: [Piece] = []
        var edge = 0.0
        func add(upTo date: Date, _ kind: Piece.Kind) {
            let to = fraction(date)
            guard to > edge else { return }
            pieces.append(Piece(from: edge, to: to, kind: kind))
            edge = to
        }
        for span in lane.spans {
            add(upTo: span.from, .room)
            add(upTo: span.to, .stop(span))
        }
        add(upTo: lane.resetsAt, .room)
        add(upTo: end, .unprojected)
        return pieces
    }
}

private enum RunwayPalette {
    static let mark = DashboardPalette.pair(0x292929, 0xE5E5EA)
    /// Darker than `.orange` in light mode, where a 2 pt line of it is under 3:1 on a card.
    static let blocked = DashboardPalette.pair(0xC56309, 0xFF9F45)
    static let paid = DashboardPalette.pair(0xF2B67E, 0x966231)
    static let label = DashboardPalette.pair(0x8A4106, 0xFFC488)
    static let atLimitName = DashboardPalette.pair(0x68686D, 0x949495)

    static func unprojected(_ scheme: ColorScheme) -> Color {
        Color.accentColor.opacity(scheme == .dark ? 0.3 : 0.25)
    }
}

/// The day axis and the lanes, shared by the popover and the dashboard.
struct RunwayLanes: View {
    @Environment(\.colorScheme) private var colorScheme
    var runway: Runway
    var style: RunwayStyle
    /// Beside the day names, above the account names.
    var heading: String?
    /// The moment being looked at, where the surface lets you pick one; lanes at their limit then get a quieter name.
    var lookAhead: Binding<Date?>?

    private var moment: Date? { lookAhead?.wrappedValue }
    private var names: [String] { runway.lanes.map { style.isCompact ? $0.shortName : $0.name } }

    var body: some View {
        let headingWidth = heading.map { RunwayStyle.textWidth($0, .systemFont(ofSize: NSFont.preferredFont(forTextStyle: style.nameStyle).pointSize, weight: .semibold)) } ?? 0
        HStack(alignment: .top, spacing: style.columnGap) {
            VStack(alignment: .leading, spacing: 0) {
                Text(heading ?? "")
                    .fontWeight(.semibold)
                    .fixedSize()
                    .frame(height: RunwayStyle.axisHeight)
                    .padding(.bottom, RunwayStyle.axisGap)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHidden(heading == nil)
                ForEach(Array(zip(runway.lanes, names)), id: \.0.id) { lane, name in
                    HStack(spacing: style.logoGap) {
                        ProviderLogoView(provider: lane.provider, size: style.logoSize)
                        Text(name)
                            .lineLimit(1)
                            .foregroundStyle(moment.flatMap(lane.stop(at:)) == nil ? Color.primary : RunwayPalette.atLimitName)
                    }
                    .frame(height: style.rowHeight)
                    .help(help(lane))
                    .accessibilityHidden(true)
                }
            }
            .font(Font(NSFont.preferredFont(forTextStyle: style.nameStyle)))
            .frame(width: max(headingWidth, style.nameWidth(names)), alignment: .leading)
            ZStack(alignment: .top) {
                rows { bar($0) }
                    .accessibilityHidden(true)
                if let moment { cursor(moment) }
                rows { marks($0) }
                    .accessibilityElement(children: .contain)
                if let lookAhead { RunwayPointer(runway: runway, date: lookAhead) }
            }
            .background { axis }
        }
    }

    private func rows<Row: View>(@ViewBuilder _ row: @escaping (Runway.Lane) -> Row) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: RunwayStyle.axisHeight + RunwayStyle.axisGap)
            ForEach(runway.lanes) { lane in
                row(lane)
                    .frame(height: style.rowHeight)
                    .opacity(lane.isStale ? 0.5 : 1)
            }
        }
    }

    private func help(_ lane: Runway.Lane) -> String {
        "\(lane.name): \(lane.sentence(now: runway.now))"
    }

    private var axis: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let weekday: Date.FormatStyle.Symbol.Weekday = width / 7 < 28 ? .narrow : .abbreviated
            ForEach(RunwayStyle.days(runway), id: \.self) { day in
                let x = width * runway.fraction(day)
                let name = day.formatted(.dateTime.weekday(weekday))
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07))
                    .frame(width: 0.5, height: proxy.size.height)
                    .offset(x: x)
                if x + RunwayStyle.labelGap + RunwayStyle.textWidth(name, RunwayStyle.dayFont) <= width {
                    Text(name)
                        .font(Font(RunwayStyle.dayFont))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .frame(height: RunwayStyle.axisHeight)
                        .offset(x: x + RunwayStyle.labelGap)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func bar(_ lane: Runway.Lane) -> some View {
        GeometryReader { proxy in
            let pieces = runway.pieces(of: lane)
            ForEach(Array(pieces.enumerated()), id: \.offset) { index, piece in
                let width = Self.width(of: piece, in: proxy.size.width)
                shape(piece, width: width, isFirst: index == 0, isLast: index == pieces.count - 1)
                    .position(x: proxy.size.width * piece.from + width / 2, y: proxy.size.height / 2)
            }
        }
    }

    /// Above the look-ahead line, so it never crosses a word or hides a reset.
    private func marks(_ lane: Runway.Lane) -> some View {
        GeometryReader { proxy in
            let middle = proxy.size.height / 2
            if runway.hidesStopNow(of: lane, width: proxy.size.width) {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: style.isCompact ? 7 : 9, weight: .bold))
                    .foregroundStyle(RunwayPalette.blocked)
                    .position(x: -style.columnGap / 2, y: middle)
            }
            ForEach(Array(runway.pieces(of: lane).enumerated()), id: \.offset) { _, piece in
                let width = Self.width(of: piece, in: proxy.size.width)
                if case .stop(let span) = piece.kind, let text = label(span, width: width) {
                    Text(text)
                        .font(Font(RunwayStyle.labelFont))
                        .foregroundStyle(RunwayPalette.label)
                        .fixedSize()
                        .padding(.horizontal, 3)
                        .background { if moment != nil { Color(nsColor: .controlBackgroundColor).frame(height: RunwayStyle.axisHeight) } }
                        .position(x: proxy.size.width * piece.from + width / 2, y: middle)
                }
            }
            if lane.resetsAt < runway.end {
                Rectangle()
                    .fill(RunwayPalette.mark)
                    .frame(width: 1.5, height: style.markHeight)
                    .position(x: proxy.size.width * runway.fraction(lane.resetsAt), y: middle)
            }
        }
        .contentShape(Rectangle())
        .help(help(lane))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lane.name)
        .accessibilityValue(lane.sentence(now: runway.now, spoken: true))
    }

    private func cursor(_ moment: Date) -> some View {
        GeometryReader { proxy in
            let x = proxy.size.width * runway.fraction(moment), top = RunwayStyle.axisHeight + 1
            Rectangle()
                .fill(Color.primary)
                .frame(width: 1, height: proxy.size.height - top)
                .position(x: x, y: (proxy.size.height + top) / 2)
            Circle()
                .fill(Color.primary)
                .frame(width: 6, height: 6)
                .position(x: x, y: top)
        }
        .accessibilityHidden(true)
    }

    /// A stop of a few minutes is narrower than a pixel, so it gets one point.
    private static func width(of piece: Runway.Piece, in width: CGFloat) -> CGFloat {
        max(1, width * (piece.to - piece.from))
    }

    /// Nil when the word does not fit the stretch.
    private func label(_ span: Runway.Span, width: CGFloat) -> String? {
        let text = style.label(span)
        return RunwayStyle.labelFits(RunwayStyle.textWidth(text, RunwayStyle.labelFont), in: width, stop: span.stop) ? text : nil
    }

    @ViewBuilder
    private func shape(_ piece: Runway.Piece, width: CGFloat, isFirst: Bool, isLast: Bool) -> some View {
        switch piece.kind {
        case .room:
            ends(isFirst, isLast, radius: style.corner).fill(Color.accentColor).frame(width: width, height: style.barHeight)
        case .unprojected:
            ends(false, isLast, radius: style.trackHeight / 2)
                .fill(RunwayPalette.unprojected(colorScheme))
                .frame(width: width, height: style.trackHeight)
        case .stop(let span) where span.stop == .blocked:
            aroundWord(span, width: width) { _, _ in Rectangle().fill(RunwayPalette.blocked) }
                .frame(width: width, height: 2)
        case .stop(let span):
            let isNamed = label(span, width: width) != nil
            aroundWord(span, width: width) { leading, trailing in
                let ends = ends(isFirst && leading, isLast && trailing, radius: style.corner)
                ends.fill(RunwayPalette.paid)
                    // With no word on it, the pale fill alone is hard to tell from the card.
                    .overlay { if !isNamed { ends.strokeBorder(RunwayPalette.blocked, lineWidth: 0.75) } }
            }
            .frame(width: width, height: style.barHeight)
        }
    }

    /// One piece, or two with a gap for the word `marks` draws. `part` is told which ends of the stretch it has.
    private func aroundWord(_ span: Runway.Span, width: CGFloat, @ViewBuilder part: (_ leading: Bool, _ trailing: Bool) -> some View) -> some View {
        let gap = label(span, width: width).map { RunwayStyle.textWidth($0, RunwayStyle.labelFont) + 2 * RunwayStyle.labelGap } ?? 0
        return HStack(spacing: gap) {
            part(true, gap == 0)
            if gap > 0 { part(false, true) }
        }
    }

    private func ends(_ leading: Bool, _ trailing: Bool, radius: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: leading ? radius : 0, bottomLeadingRadius: leading ? radius : 0, bottomTrailingRadius: trailing ? radius : 0,
            topTrailingRadius: trailing ? radius : 0, style: .continuous
        )
    }
}

/// The two things on every popover lane that no word on it says.
struct RunwayKey: View {
    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Capsule().fill(Color.accentColor).frame(width: 14, height: RunwayStyle.popover.barHeight)
                Text("Room at today's pace")
            }
            HStack(spacing: 5) {
                Rectangle().fill(RunwayPalette.mark).frame(width: 1.5, height: RunwayStyle.popover.markHeight)
                Text("Reset, then a fresh start")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// What the thinner stretch means, which no word on a lane says.
struct RunwayLegend: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Capsule()
                .fill(RunwayPalette.unprojected(colorScheme))
                .frame(width: 18, height: RunwayStyle.dashboard.trackHeight)
            Text("After a reset, not projected")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}
