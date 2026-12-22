import AppKit
import SwiftUI
import Testing
@testable import Tokenjar
import TokenjarCore

private nonisolated final class Asks: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    var total: Int { lock.withLock { asked } }

    func fetch() async throws -> ReleaseInfo {
        lock.withLock { asked += 1 }
        return UpdateFetcher.releaseInfo(for: AppVersion("0.3.0")!)!
    }
}

@MainActor
struct UpdateOfferTests {
    private func checker(_ defaults: MemoryDefaults, installed: AppVersion? = AppVersion("0.3.0"), asks: Asks = Asks()) -> UpdateChecker {
        UpdateChecker(defaults: defaults, installed: installed, fetch: { try await asks.fetch() })
    }

    private func updater(_ defaults: MemoryDefaults, writable: Bool = true, tools: Bool = true) -> Updater {
        Updater(
            defaults: defaults, installed: AppVersion("0.3.0"), appBundle: "/Users/jdoe/Applications/Tokenjar.app", paths: .preview,
            temporaryDirectory: nil, fileExists: { _ in false }, folderWritable: { _ in writable }, kegVersion: { _ in nil },
            runner: FakeUpdateRunner(), toolsInstalled: { tools }, swiftVersion: { nil }
        )
    }

    /// Shows accounts, and is inert, so nothing it does leaves the test.
    private func preview(_ defaults: MemoryDefaults, writable: Bool = true) -> AppModel {
        let model = AppModel.preview()
        model.updates = checker(defaults)
        model.updater = updater(defaults, writable: writable)
        return model
    }

    @Test func aMacThatNeverPickedAModeIsOfferedAutomaticUpdates() {
        #expect(preview(MemoryDefaults()).updateOffer == .installs)
    }

    @Test(arguments: [UpdateCheckMode.manual, .automatic])
    func aModeAlreadyPickedIsNeverAskedAbout(mode: UpdateCheckMode) {
        let defaults = MemoryDefaults()
        defaults.set(mode.rawValue, forKey: UpdateChecker.modeKey)
        #expect(preview(defaults).updateOffer == nil)
    }

    @Test func notNowKeepsManualAndIsNotAskedAgainAfterARelaunch() {
        let defaults = MemoryDefaults()
        let model = preview(defaults)
        model.declineUpdateOffer()
        #expect(model.updateOffer == nil)
        #expect(defaults.object(forKey: UpdateChecker.modeKey) as? String == UpdateCheckMode.manual.rawValue)
        #expect(model.updater?.autoInstall == false)
        #expect(preview(defaults).updateOffer == nil)
    }

    @Test func enableTurnsOnBothSettingsAndChecksOnce() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.writeConfig(AppConfig(accounts: []))
        let model = AppModel(paths: home.paths, network: FakeNetworkStatus())
        model.loadState()
        let defaults = MemoryDefaults(), asks = Asks()
        model.updates = checker(defaults, asks: asks)
        model.updater = updater(defaults)

        await model.acceptUpdateOffer()?.value

        #expect(model.updates?.mode == .automatic)
        #expect(model.updater?.autoInstall == true)
        #expect(asks.total == 1)
        #expect(model.updateOffer == nil)
    }

    @Test func showingTheCardSendsNothing() {
        let asks = Asks(), defaults = MemoryDefaults()
        let model = preview(defaults)
        model.updates = checker(defaults, asks: asks)
        #expect(model.updateOffer == .installs)
        #expect(asks.total == 0)
        #expect(defaults.object(forKey: UpdateChecker.modeKey) == nil)
    }

    @Test func aCopyThatCannotReplaceItselfIsOfferedNoticesOnly() {
        let model = preview(MemoryDefaults(), writable: false)
        #expect(model.updateOffer == .notices)
        model.acceptUpdateOffer()
        #expect(model.updates?.mode == .automatic)
        #expect(model.updater?.autoInstall == false)
    }

    @Test func aMacWithoutDeveloperToolsIsOfferedNoticesOnly() async {
        let defaults = MemoryDefaults()
        let model = preview(defaults)
        let blocked = updater(defaults, tools: false)
        model.updater = blocked
        await blocked.refreshPrerequisites().value
        #expect(model.updateOffer == .notices)
    }

    @Test func nothingIsOfferedWithoutAVersionAnAccountOrReadableSettings() {
        let unversioned = preview(MemoryDefaults())
        unversioned.updates = checker(MemoryDefaults(), installed: nil)
        #expect(unversioned.updateOffer == nil)

        let empty = AppModel.previewEmpty()
        empty.updates = checker(MemoryDefaults())
        #expect(empty.updateOffer == nil)

        let failed = preview(MemoryDefaults())
        failed.showFailedLoad(of: "config.json", nothingLoaded: false)
        #expect(failed.updateOffer == nil)
    }

    @Test func thePopoverGrowsByTheCardAndShrinksBackOnceAnswered() {
        let model = AppModel.preview()
        let height = {
            let controller = NSHostingController(rootView: PopoverView().environment(model))
            controller.sizingOptions = .preferredContentSize
            controller.view.layoutSubtreeIfNeeded()
            return controller.preferredContentSize.height
        }
        let without = height()
        model.updates = checker(MemoryDefaults())
        model.updater = updater(MemoryDefaults())
        #expect(height() > without + 40)
        model.declineUpdateOffer()
        #expect(height() == without)
    }
}
