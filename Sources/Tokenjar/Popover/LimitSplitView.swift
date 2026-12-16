import SwiftUI
import TokenjarCore

/// The limit split of a card: one clickable line naming the top project, and inside it the projects beside the models.
struct LimitSplitView: View {
    @Environment(AppModel.self) private var model
    var accountID: String
    var split: LimitSplit
    var now: Date

    var body: some View {
        let isOpen = model.isLimitSplitExpanded(accountID)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { model.setLimitSplitExpanded(accountID, !isOpen) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(split.collapsedLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Spacer(minLength: 8)
                    if let top = split.top {
                        Text(top.name)
                            .truncationMode(.middle)
                        Text(percent(top))
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .font(.callout)
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isOpen ? "Hide the split" : "Show the split")
            .accessibilityLabel("\(split.windowLabel) so far, this Mac")
            .accessibilityValue(split.top.map { "\($0.name) \(percent($0))" } ?? "")
            .accessibilityHint(isOpen ? "Hides the split" : "Shows the split")

            if isOpen {
                HStack(alignment: .top, spacing: 16) {
                    if !split.projects.isEmpty { list(split.projects) }
                    list(split.models)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(split.notes(now: now), id: \.self) { note in
                        Text(note)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func list(_ shares: [LimitSplit.Share]) -> some View {
        VStack(spacing: 3) {
            // By position: a project folder can be called "Other" too.
            ForEach(Array(shares.enumerated()), id: \.offset) { _, share in
                HStack(spacing: 6) {
                    Text(share.name)
                        .truncationMode(.middle)
                        .help(share.name)
                    Spacer(minLength: 0)
                    Text(percent(share))
                        .monospacedDigit()
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    private func percent(_ share: LimitSplit.Share) -> String { Format.percent(share.fraction * 100) }
}
