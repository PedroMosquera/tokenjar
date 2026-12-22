import SwiftUI
import TokenjarCore

/// The popover's one-time card about updates.
enum UpdateOffer: Equatable {
    case installs
    /// For a copy that cannot replace itself.
    case notices

    var title: String {
        switch self {
        case .installs: "Enable automatic updates?"
        case .notices: "Enable update notifications?"
        }
    }

    var text: String {
        switch self {
        case .installs: "Tokenjar checks GitHub once a day and installs new versions when none of its windows are open."
        case .notices: "Tokenjar checks GitHub once a day and tells you when a new version is out."
        }
    }
}

extension AppModel {
    /// Nil once a mode was ever picked, and while the popover has a settings problem or no accounts to show instead.
    var updateOffer: UpdateOffer? {
        guard configError == nil, !popoverAccounts.isEmpty, let updates, updates.canCheck, !updates.hasPickedMode else { return nil }
        return canInstallUpdates ? .installs : .notices
    }

    /// Turns on Automatic, and automatic installs only if `shown` offered them and this copy can still replace itself
    /// once the Command Line Tools are checked. Shows macOS's notification prompt.
    @discardableResult
    func acceptUpdateOffer(_ shown: UpdateOffer) -> Task<Void, Never>? {
        updates?.mode = .automatic
        requestNotificationPermission(prominent: true)
        return Task {
            if shown == .installs, let updater {
                await updater.refreshPrerequisites().value
                if updater.blocker == nil, updates?.mode == .automatic { updater.autoInstall = true }
            }
            // After the setting, so a version this first check finds can already install itself.
            await checkForUpdatesIfDue()?.value
        }
    }

    func declineUpdateOffer() { pickUpdateMode(.manual) }

    /// Called only from an explicit user action: Automatic asks macOS for banners and runs a check if one is due.
    @discardableResult
    func pickUpdateMode(_ mode: UpdateCheckMode) -> Task<Void, Never>? {
        updates?.mode = mode
        guard mode == .automatic else { return nil }
        requestNotificationPermission(prominent: true)
        return checkForUpdatesIfDue()
    }

    private var canInstallUpdates: Bool { updater.map { $0.blocker == nil } ?? false }
}

struct UpdateOfferCard: View {
    @Environment(AppModel.self) private var model
    var offer: UpdateOffer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.title)
                    .fontWeight(.semibold)
                Text(offer.text)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer()
                Button("Not Now") { model.declineUpdateOffer() }
                Button("Enable") { model.acceptUpdateOffer(offer) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .font(.callout)
        .padding(PopoverView.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        // The offer depends on whether the Command Line Tools are installed, which is unknown until checked.
        .task { model.updater?.refreshPrerequisites() }
    }
}
