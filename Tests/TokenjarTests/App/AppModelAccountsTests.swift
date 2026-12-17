import Foundation
import Testing
@testable import Tokenjar
import TokenjarCore

@MainActor
struct AppModelAccountsTests {
    /// Every view reads `accounts`, often several times per render; each read used to stat every account's folder.
    @Test func accountsAreCheckedOncePerTickNotOnEveryRead() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.makeDirectory(".claude")
        let personal = AccountConfig(id: "personal", provider: .claude, label: "Personal")
        let work = AccountConfig(id: "work", provider: .claude, label: "Work", profileDir: "~/.claude-work")
        try home.writeConfig(AppConfig(accounts: [personal, work]))
        let log = FetchLog(), clock = TestClock()
        let model = AppModel(paths: home.paths, fetcher: { _ in FakeFetcher(log: log) { .success(usageSnapshot($0)) } }, clock: { clock.now })
        var checks = 0
        model.isAvailable = { account in
            checks += 1
            return AccountDiscovery.isAvailable(account, paths: home.paths)
        }
        model.loadState()
        #expect(model.accounts.map(\.id) == ["personal"])

        checks = 0
        await model.tick()?.value
        for _ in 0..<50 { _ = model.accounts }
        #expect(checks == 2)

        try home.makeDirectory(".claude-work")
        clock.advance(30)
        await model.tick()?.value
        #expect(model.accounts.map(\.id) == ["personal", "work"])
    }

    @Test func linkOnlyAccountsStayOutOfThePopoverAndTheHiddenCount() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let claude = AccountConfig(id: "claude", provider: .claude, label: "Personal")
        let devin = AccountConfig(id: "devin", provider: .devin, label: "Devin")
        let model = try loadedModel(home, [claude, devin]) { .success(usageSnapshot($0)) }
        await model.tick()?.value

        #expect(model.popoverAccounts.map(\.id) == ["claude"])
        #expect(model.hiddenAccounts.isEmpty)
    }

    @Test func anAccountThatNeverConnectedIsHiddenUntilACheckSucceeds() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let claude = AccountConfig(id: "claude", provider: .claude, label: "Personal")
        let codex = AccountConfig(id: "codex", provider: .codex, label: "Work")
        let outcome = Outcome(.failure(.notSignedIn))
        let model = try loadedModel(home, [claude, codex], clock: clock) { account in
            account.id == "codex" ? outcome.value.map { _ in usageSnapshot(account) } : .success(usageSnapshot(account))
        }
        await model.tick()?.value
        #expect(model.popoverAccounts.map(\.id) == ["claude"])
        #expect(model.hiddenAccounts.map(\.id) == ["codex"])

        outcome.value = .success(())
        clock.advance(3600)
        await model.tick()?.value
        #expect(Set(model.popoverAccounts.map(\.id)) == ["claude", "codex"])
        #expect(model.hiddenAccounts.isEmpty)
    }

    /// A warning about an account the popover hides would point at nothing.
    @Test func aNeverConnectedAccountRaisesNoWarning() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let claude = AccountConfig(id: "claude", provider: .claude, label: "Personal")
        let codex = AccountConfig(id: "codex", provider: .codex, label: "Work")
        let model = try loadedModel(home, [claude, codex]) { account in
            account.id == "codex" ? .failure(.notSignedIn) : .success(usageSnapshot(account))
        }
        await model.tick()?.value

        #expect(!model.menuBarState.showsDot)
        let summary = PopoverHeader.summary(of: model, voice: .written)
        #expect(summary.tone == .clear, "\(summary.text)")
        #expect(summary.others.isEmpty)
    }

    /// Signing out of an account that worked is news the user needs, unlike one that was never set up.
    @Test func anAccountThatWorkedStaysVisibleWhenItSignsOut() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let codex = AccountConfig(id: "codex", provider: .codex, label: "Work")
        let outcome = Outcome(.success(()))
        let model = try loadedModel(home, [codex], clock: clock) { account in outcome.value.map { _ in usageSnapshot(account) } }
        await model.tick()?.value

        outcome.value = .failure(.notSignedIn)
        clock.advance(3600)
        await model.tick()?.value
        #expect(model.status(for: codex).error == .notSignedIn)
        #expect(model.popoverAccounts.map(\.id) == ["codex"])
    }

    /// Without its CLI the account cannot connect at all, so an old snapshot is no reason to keep its card.
    @Test func anAccountWhoseCLIIsGoneIsHiddenEvenIfItWorkedBefore() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let codex = AccountConfig(id: "codex", provider: .codex, label: "ChatGPT")
        let outcome = Outcome(.success(()))
        let model = try loadedModel(home, [codex], clock: clock) { account in outcome.value.map { _ in usageSnapshot(account) } }
        await model.tick()?.value

        outcome.value = .failure(.cliNotFound("codex"))
        clock.advance(3600)
        await model.tick()?.value
        #expect(model.status(for: codex).snapshot != nil)
        #expect(model.popoverAccounts.isEmpty)
        #expect(model.hiddenAccounts.map(\.id) == ["codex"])
        #expect(!model.menuBarState.showsDot)
    }

    @Test func aConnectedAccountWithNoPlanStaysVisible() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let go = AccountConfig(id: "go", provider: .opencodeGo, label: "OpenCode Go")
        let model = try loadedModel(home, [go]) { _ in .failure(.noSubscription("No active OpenCode Go subscription for this key")) }
        await model.tick()?.value

        #expect(model.popoverAccounts.map(\.id) == ["go"])
    }

    @Test func aTurnedOffAccountCountsAsHidden() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        let claude = AccountConfig(id: "claude", provider: .claude, label: "Personal")
        let off = AccountConfig(id: "off", provider: .codex, label: "Old", enabled: false)
        let model = try loadedModel(home, [claude, off]) { .success(usageSnapshot($0)) }
        await model.tick()?.value

        #expect(model.popoverAccounts.map(\.id) == ["claude"])
        #expect(model.hiddenAccounts.map(\.id) == ["off"])
    }

    /// A gateway login's budget is drawn as a spend limit, so the menu bar and alerts count it like a seat's own cap.
    @Test func aMonthlyBudgetBecomesTheAccountsSpendLimit() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        var gateway = AccountConfig(id: "gateway", provider: .claude, label: "LiteLLM")
        gateway.monthlyBudget = 200
        let model = try loadedModel(home, [gateway], clock: clock) { account in
            .success(UsageSnapshot(accountID: account.id, provider: .claude, billing: .payAsYouGo, fetchedAt: Date(), source: "test"))
        }
        try model.store?.upsert([UsageEvent(
            dedupeKey: "gateway:1", timestamp: clock.now.addingTimeInterval(-3600), accountID: "gateway", harness: .claudeCode,
            model: "claude-opus-5-5", project: "tokenjar", inputTokens: 100, reportedCostUSD: 50
        )])
        await model.tick()?.value

        let snapshot = try #require(model.status(for: gateway).snapshot)
        #expect(snapshot.spendLimitMoney == MoneyLine(label: "Monthly budget", amount: 50, limit: 200))
        #expect(model.menuBarState.entries.first?.tightest?.usedPercent == 25)
    }

    private let clock = TestClock()

    private func loadedModel(
        _ home: ModelHome, _ accounts: [AccountConfig], clock: TestClock? = nil,
        result: @escaping @Sendable (AccountConfig) -> Result<UsageSnapshot, FetchError>
    ) throws -> AppModel {
        try home.writeConfig(AppConfig(accounts: accounts))
        let clock = clock ?? TestClock()
        let model = AppModel(paths: home.paths, fetcher: { _ in FakeFetcher(log: FetchLog(), result: result) }, clock: { clock.now })
        model.isAvailable = { _ in true }
        model.loadState()
        return model
    }
}

/// A fetch result a test changes between checks; fetches read it on task-group threads.
private nonisolated final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Void, FetchError>

    init(_ value: Result<Void, FetchError>) { stored = value }

    var value: Result<Void, FetchError> {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
struct AppModelNewProviderTests {
    private func model(_ home: ModelHome) -> AppModel {
        let model = AppModel(paths: home.paths, fetcher: { _ in FakeFetcher(log: FetchLog()) { .success(usageSnapshot($0)) } }, network: FakeNetworkStatus())
        model.loadState()
        return model
    }

    private func sharedRemoved(_ home: ModelHome) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: home.configFile)) as? [String: Any]
        return object?["removedProviders"] as? [String] ?? []
    }

    /// Other providers found on the Mac running the tests (a real gh or kimi on the search path) may be added too, so the
    /// assertions look only at Claude, whose folder the test controls.
    @Test func aProviderFoundAfterFirstRunIsAddedAndStaysRemovedOnAnotherLaunchOrMac() throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.makeDirectory(".claude")
        try home.writeConfig(AppConfig(accounts: [AccountConfig(id: "copilot", provider: .copilot, label: "GitHub")]))

        let first = model(home)
        first.adoptNewlyDetectedProviders()
        #expect(first.config.accounts.contains { $0.provider == .claude })

        first.removeAccount(id: "claude")
        #expect(try sharedRemoved(home).contains("claude"))

        // Another launch, or a second Mac reading the same config.json, has no other record to consult.
        let second = model(home)
        second.adoptNewlyDetectedProviders()
        #expect(!second.config.accounts.contains { $0.provider == .claude })
    }

    @Test func removingASharedAccountIsRecordedEvenWhenAMacHoldsALocalOneOfTheSameProvider() throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.writeConfig(AppConfig(accounts: [AccountConfig(id: "claude", provider: .claude, label: "Personal")]))
        try home.write(".config/tokenjar/config.local.json", #"{"accounts":[{"id":"claude-here","provider":"claude","label":"Here"}]}"#)
        let model = model(home)
        #expect(model.config.accounts.map(\.id) == ["claude", "claude-here"])
        model.removeAccount(id: "claude")
        #expect(try sharedRemoved(home) == ["claude"])
    }

    @Test func removingALocalOnlyAccountWritesNothingToTheSharedFile() throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.writeConfig(AppConfig(accounts: [AccountConfig(id: "copilot", provider: .copilot, label: "GitHub")]))
        try home.write(".config/tokenjar/config.local.json", #"{"accounts":[{"id":"kimi-here","provider":"kimi","label":"Here"}]}"#)
        let model = model(home)
        model.removeAccount(id: "kimi-here")
        #expect(try sharedRemoved(home).isEmpty)
    }

    @Test func aFailedConfigLoadAddsNothing() throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.makeDirectory(".claude")
        try home.write(".config/tokenjar/config.json", "{ not json")
        let model = model(home)
        model.adoptNewlyDetectedProviders()
        #expect(model.config.accounts.isEmpty)
    }

    @Test func aFailedSaveLeavesTheProviderForTheNextLaunch() throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.makeDirectory(".claude")
        try home.writeConfig(AppConfig(accounts: [AccountConfig(id: "copilot", provider: .copilot, label: "GitHub")]))
        let model = model(home)
        let folder = home.paths.configDirectory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        model.adoptNewlyDetectedProviders()
        #expect(!model.config.accounts.contains { $0.provider == .claude })

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        model.adoptNewlyDetectedProviders()
        #expect(model.config.accounts.contains { $0.provider == .claude })
    }

    @Test func theLaunchRefreshAdoptsOnlyWhenAsked() async throws {
        let home = try ModelHome()
        defer { home.remove() }
        try home.makeDirectory(".claude")
        try home.writeConfig(AppConfig(accounts: [AccountConfig(id: "copilot", provider: .copilot, label: "GitHub")]))
        let plain = model(home)
        await plain.launchRefresh(firstPathWait: .milliseconds(1))?.value
        #expect(!plain.config.accounts.contains { $0.provider == .claude })
        let adopting = model(home)
        await adopting.launchRefresh(firstPathWait: .milliseconds(1), adoptingNewProviders: true)?.value
        #expect(adopting.config.accounts.contains { $0.provider == .claude })
    }
}
