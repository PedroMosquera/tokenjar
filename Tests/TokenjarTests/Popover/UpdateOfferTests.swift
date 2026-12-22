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

    private func updater(
        _ defaults: MemoryDefaults, writable: Bool = true, folderWritable: ((String) -> Bool)? = nil, tools: Bool = true
    ) -> Updater {
        Updater(
            defaults: defaults, installed: AppVersion("0.3.0"), appBundle: "/Users/jdoe/Applications/Tokenjar.app", paths: .preview,
            temporaryDirectory: nil, fileExists: { _ in false }, folderWritable: folderWritable ?? { _ in writable }, kegVersion: { _ in nil },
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

    @Test func enableTurnsOnBothSettingsAsksForBannersAndChecksOnce() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.writeConfig(AppConfig(accounts: []))
        let model = AppModel(paths: home.paths, network: FakeNetworkStatus())
        model.loadState()
        let defaults = MemoryDefaults(), asks = Asks()
        model.updates = checker(defaults, asks: asks)
        model.updater = updater(defaults)
        model.notifications = NotificationManager()
        #expect(model.notificationPermission == nil)

        await model.acceptUpdateOffer(.installs)?.value
        for _ in 0..<200 where model.notificationPermission == nil { try await Task.sleep(for: .milliseconds(10)) }

        // Outside an app bundle the manager answers without asking macOS.
        #expect(model.notificationPermission == .unavailable)

        #expect(model.updates?.mode == .automatic)
        #expect(model.updater?.autoInstall == true)
        #expect(asks.total == 1)
    }

    @Test func showingTheCardChecksForDeveloperToolsAndSendsNothing() async throws {
        let asks = Asks(), defaults = MemoryDefaults()
        let model = preview(defaults)
        model.updates = checker(defaults, asks: asks)
        model.updater = updater(defaults, tools: false)
        #expect(model.updateOffer == .installs)

        let controller = NSHostingController(rootView: PopoverView().environment(model))
        controller.view.layoutSubtreeIfNeeded()
        // The card's own check for the developer tools has run once the offer changes, so anything else it starts has too.
        for _ in 0..<200 where model.updateOffer != .notices { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.updateOffer == .notices)
        try await Task.sleep(for: .milliseconds(50))
        #expect(asks.total == 0)
        #expect(defaults.object(forKey: UpdateChecker.modeKey) == nil)
    }

    @Test func aCopyThatCannotReplaceItselfIsOfferedNoticesOnly() async {
        let model = preview(MemoryDefaults(), writable: false)
        #expect(model.updateOffer == .notices)
        await model.acceptUpdateOffer(.notices)?.value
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

    /// Enable can be clicked before the card's check for the developer tools is back.
    @Test func enableLeavesInstallsOffWhenTheToolsTurnOutMissing() async {
        let defaults = MemoryDefaults()
        let model = preview(defaults)
        model.updater = updater(defaults, tools: false)
        #expect(model.updateOffer == .installs)
        await model.acceptUpdateOffer(.installs)?.value
        #expect(model.updates?.mode == .automatic)
        #expect(model.updater?.autoInstall == false)
    }

    @Test func enableOnTheNoticesCardNeverTurnsOnInstalls() async {
        let defaults = MemoryDefaults()
        let model = preview(defaults)
        var writable = false
        model.updater = updater(defaults, folderWritable: { _ in writable })
        #expect(model.updateOffer == .notices)
        writable = true
        await model.acceptUpdateOffer(.notices)?.value
        #expect(model.updates?.mode == .automatic)
        #expect(model.updater?.autoInstall == false)
    }

    @Test func goingBackToManualBeforeTheToolsCheckReturnsLeavesInstallsOff() async {
        let model = preview(MemoryDefaults())
        let enabling = model.acceptUpdateOffer(.installs)
        model.pickUpdateMode(.manual)
        await enabling?.value
        #expect(model.updates?.mode == .manual)
        #expect(model.updater?.autoInstall == false)
    }

    @Test func installsAreOnBeforeTheFirstCheckRuns() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.writeConfig(AppConfig(accounts: []))
        let model = AppModel(paths: home.paths, network: FakeNetworkStatus())
        model.loadState()
        let defaults = MemoryDefaults()
        let updater = updater(defaults)
        model.updater = updater
        var onAtCheck: Bool?
        model.updates = UpdateChecker(defaults: defaults, installed: AppVersion("0.3.0"), fetch: {
            await MainActor.run { onAtCheck = updater.autoInstall }
            return UpdateFetcher.releaseInfo(for: AppVersion("0.3.0")!)!
        })
        await model.acceptUpdateOffer(.installs)?.value
        #expect(onAtCheck == true)
    }

    @Test(arguments: [UpdateCheckMode.manual, .automatic])
    func pickingAModeInSettingsAsksForBannersOnlyOnAutomatic(mode: UpdateCheckMode) async throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.writeConfig(AppConfig(accounts: []))
        let model = AppModel(paths: home.paths, network: FakeNetworkStatus())
        model.loadState()
        model.updates = checker(MemoryDefaults())
        model.notifications = NotificationManager()
        await model.pickUpdateMode(mode)?.value
        for _ in 0..<20 where model.notificationPermission == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.notificationPermission == (mode == .automatic ? .unavailable : nil))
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
