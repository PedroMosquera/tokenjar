import AppKit
import Observation
import os
import TokenjarCore

struct AccountStatus: Equatable {
    var snapshot: UsageSnapshot?
    var error: FetchError?
    var lastAttempt: Date?
    var isRefreshing = false

    func isStale(now: Date, refreshMinutes: Int) -> Bool {
        snapshot?.isStale(now: now, refreshMinutes: refreshMinutes) ?? false
    }

    /// The network error or timeout behind the latest check this launch, whether the card shows it as an error or shows a
    /// saved copy because of it. A saved copy maps to `.network("saved copy")` or `.timeout`, so every surface reads
    /// this one property.
    var connectionFailure: FetchError? {
        if let error {
            switch error {
            case .network, .timeout: return error
            default: return nil
            }
        }
        // The store's snapshot at launch may be a saved copy from an earlier launch, which says nothing about now.
        guard lastAttempt != nil else { return nil }
        switch snapshot?.liveCheckFailure {
        case .network: return .network("saved copy")
        case .timeout: return .timeout
        case .other, nil: return nil
        }
    }

    /// The latest check this launch got the provider's own answer, not a saved copy.
    var hasLiveAnswer: Bool {
        lastAttempt != nil && error == nil && snapshot != nil && snapshot?.liveCheckFailure == nil
    }
}

/// What the banner says about config.json or config.local.json, for the surfaces that need more than its text.
struct SettingsProblem: Equatable {
    var message: String
    /// "config.json" or "config.local.json" when a file is at fault; nil for the Headroom move.
    var file: String?
    /// No settings loaded at all this launch, so no account can be checked.
    var nothingLoaded: Bool
}

/// Single source of truth for every view. Views read it and call its actions; they never fetch on their own.
@Observable
final class AppModel {
    struct Presenter {
        var showDashboard: (String?) -> Void = { _ in }
        var showSettings: (String?) -> Void = { _ in }
        var closePopover: () -> Void = {}
        var requestQuit: () -> Void = {}
        /// The Dashboard or Settings is open. The popover is `isPopoverShown`. True when not wired, so a silent
        /// install never quits the app over a window nobody reported.
        var hasOpenWindows: () -> Bool = { true }
    }

    var config = AppConfig() {
        didSet { refreshAccounts() }
    }
    private(set) var baseConfig = AppConfig()
    var hasLocalOverrides = false
    /// The one banner the popover and Settings show: a config problem first, else a history database problem.
    var configError: String? { configProblem ?? historyProblem }
    private var configProblem: String?
    private var configProblemFile: String?
    private var historyProblem: String?
    var settingsProblem: SettingsProblem? {
        configProblem.map { SettingsProblem(message: $0, file: configProblemFile, nothingLoaded: !hasLoadedConfig) }
    }

    /// False while the last load of config.json or config.local.json failed: an edit is then neither applied nor
    /// saved, so Settings should not offer one.
    var canEditConfig: Bool { !configLoadFailed }

    /// Keyed by AccountConfig.id.
    var statuses: [String: AccountStatus] = [:]
    var isRefreshing = false
    /// When the last batch of checks ended, failed or not. Only the popover-open rule reads it; every surface that says
    /// "Updated" reads `lastUpdated`.
    var lastRefreshAt: Date?
    /// Settable so previews can show each cause; the app recomputes it after every path report, settle and fetch.
    var connectivity: Connectivity = .online
    /// What each provider's status page last said, in memory only until Tokenjar quits or the switch goes off.
    /// Settable so previews can show each row.
    var providerHealth: [ProviderID: ProviderHealth] = [:]
    /// Check provider status pages, kept in this Mac's preferences. Change it with `setProviderStatus`.
    private(set) var providerStatusOn: Bool
    private(set) var healthInFlight: Set<ProviderID> = []
    /// Ticks every 30 s so countdowns and "updated 2m ago" stay current.
    var now: Date
    /// `now` for the popover's views. It moves only while the popover is shown, so the popover's long-lived content
    /// does not redraw every 30 seconds while closed; opening it brings the clock up to date first.
    var popoverNow: Date
    /// The tallest the popover may be under its status item, set as it opens. nil leaves only the cards' own cap.
    var popoverMaxHeight: CGFloat?
    /// Set by the popover's delegate.
    @ObservationIgnored var isPopoverShown = false
    /// Bumped whenever stored samples or usage rows change, and when the local day turns over, so history views reload.
    var historyRevision = 0
    /// The local day of the last tick. History views total "today" from their last reload, and an idle account stores
    /// no sample to trigger one after midnight.
    @ObservationIgnored private var historyDay: Date
    /// nil until the app has asked macOS; see `refreshNotificationPermission`.
    var notificationPermission: NotificationPermission?

    var dashboardSelection: String?
    var settingsSelection: String?
    /// A pane another part of the app wants Settings to show; SettingsView consumes it, so an open window switches too.
    var settingsPaneRequest: SettingsPane?

    @ObservationIgnored var presenter = Presenter()
    @ObservationIgnored let paths: AppPaths
    @ObservationIgnored private let fetcher: (ProviderID) -> any UsageFetcher
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let network: any NetworkStatus
    @ObservationIgnored private let healthFetcher: @Sendable (ProviderID) async throws -> ProviderHealthAnswer
    /// Where the provider status switch is kept: the app passes its own preferences, everything else an in-memory store.
    @ObservationIgnored let preferences: any DefaultsStoring
    @ObservationIgnored private let healthSetting: ProviderHealthSetting
    /// Bumped when the switch goes off, so an answer still in flight is dropped instead of shown.
    @ObservationIgnored private var healthGeneration = 0
    /// The last batch of status checks, for tests to wait on.
    @ObservationIgnored private(set) var healthCheck: Task<Void, Never>?
    @ObservationIgnored private let rateFetcher: @Sendable () async throws -> ExchangeRates
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private var lastFruitlessRateAttempt: Date?
    /// The last ECB fetch, for tests to wait on.
    @ObservationIgnored private(set) var rateCheck: Task<Void, Never>?
    @ObservationIgnored private var networkWatch = NetworkWatch()
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var lastBackOnlineRefresh: Date?
    @ObservationIgnored private var firstPathWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var store: (any UsageStore)?
    @ObservationIgnored var priceTable = PriceTable()
    @ObservationIgnored var notifications: NotificationManager?
    @ObservationIgnored var updates: UpdateChecker?
    @ObservationIgnored var updater: Updater?
    /// Set by `AppModel.preview()`: shows every configured account regardless of what exists on this Mac.
    @ObservationIgnored var previewMode = false {
        didSet { refreshAccounts() }
    }
    /// Whether what an account reads exists on this Mac. Tests replace it.
    @ObservationIgnored var isAvailable: (AccountConfig) -> Bool
    /// Set by `loadReadOnly`: the local settings and history, shown without saving, fetching, scanning or asking macOS.
    @ObservationIgnored private(set) var readOnly = false
    /// What General shows for launch at login. Window renders replace it so they never ask macOS.
    @ObservationIgnored var launchAtLoginState: () -> LaunchAtLogin.State = { LaunchAtLogin.state }
    /// Asked once per launch by the Headroom move; tests replace it.
    @ObservationIgnored var legacyAppIsRunning: () -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: LegacyMigration.legacyBundleIdentifier).isEmpty
            || LegacyMigration.isProcessRunning(named: LegacyMigration.legacyProcessName)
    }

    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var sleeping = false
    /// From the sleep notification to the wake notification, a shorter span than `sleeping`, which lasts until the
    /// wake refresh. A settle that comes due in it would count the hours asleep, so it waits for the restart at wake.
    @ObservationIgnored private var systemAsleep = false
    @ObservationIgnored private var alertState = AlertState()
    @ObservationIgnored private var scheduler = RefreshScheduler()
    @ObservationIgnored private var probeLatch = ProbeLatch()
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var lastScanAt: Date?
    @ObservationIgnored private var configStamp: [Date?] = []
    /// config.json or config.local.json did not load. Saving would overwrite whatever is in the file, which may be a
    /// merge conflict or a hand edit in progress, so nothing is saved until a load succeeds.
    private var configLoadFailed = false
    private var hasLoadedConfig = false
    /// Headroom's data is still under its old names. Nothing loads for the rest of this launch: a config, database or
    /// alert state written under Tokenjar's names would take them, and the move never runs onto a taken name.
    @ObservationIgnored private var waitingForLegacyMove = false

    /// `paths`, `fetcher`, `clock`, `network` and `healthFetcher` are seams for tests; the app uses the defaults. Only
    /// `start` starts the network monitor, so previews, renders, developer flags and tests never run one. Only the app
    /// passes its own preferences as `defaults`; everything else keeps the provider status switch in memory, off.
    init(
        paths: AppPaths = AppPaths(), fetcher: @escaping (ProviderID) -> any UsageFetcher = FetcherRegistry.fetcher(for:),
        clock: @escaping () -> Date = { Date() }, network: any NetworkStatus = PathMonitorNetworkStatus(),
        healthFetcher: @escaping @Sendable (ProviderID) async throws -> ProviderHealthAnswer = { try await ProviderHealthFetcher().fetch($0) },
        defaults: any DefaultsStoring = MemoryDefaults(),
        rateFetcher: @escaping @Sendable () async throws -> ExchangeRates = { try await ExchangeRateFetcher().fetch() },
        locale: Locale = .autoupdatingCurrent
    ) {
        self.paths = paths
        self.fetcher = fetcher
        self.clock = clock
        self.network = network
        self.healthFetcher = healthFetcher
        preferences = defaults
        healthSetting = ProviderHealthSetting(defaults: defaults)
        providerStatusOn = healthSetting.isOn
        pinnedAccountID = defaults.object(forKey: Self.pinnedAccountKey) as? String
        expandedCostSections = Set(defaults.object(forKey: Self.costSectionExpandedKey) as? [String] ?? [])
        expandedLimitSplits = Set(defaults.object(forKey: Self.limitSplitExpandedKey) as? [String] ?? [])
        self.rateFetcher = rateFetcher
        self.locale = locale
        currencyPick = defaults.object(forKey: Self.currencyPickKey) as? String
        exchangeRates = (defaults.object(forKey: Self.exchangeRatesKey) as? Data).flatMap { try? JSONDecoder().decode(ExchangeRates.self, from: $0) }
        let start = clock()
        now = start
        popoverNow = start
        historyDay = Calendar.current.startOfDay(for: start)
        isAvailable = { AccountDiscovery.isAvailable($0, paths: paths) }
    }

    /// Accounts to show on this Mac: enabled, and with their profile dir or credential present. Views read this many
    /// times per render, so it is kept rather than computed with a stat per account; it is redone when the config
    /// changes and on every tick, which picks up a profile folder that appears or goes away.
    private(set) var accounts: [AccountConfig] = []

    private func refreshAccounts() {
        let visible = config.accounts.filter { $0.enabled && (previewMode || isAvailable($0)) }
        if visible != accounts {
            accounts = visible
            updateConnectivity()
        }
    }

    /// `accounts` in config order without link-only accounts, which have nothing to show, and accounts that cannot
    /// connect: no CLI, or signed out with no data ever saved. One that worked and then signed out stays, since that is a
    /// problem the user needs to see. The cards, the header and the menu bar all read this, so none of them warns
    /// about an account the others hide.
    var shownAccounts: [AccountConfig] {
        accounts.filter { !$0.provider.isLinkOnly && !cannotConnect($0) }
    }

    /// `shownAccounts` in the order the user picked for the popover's cards.
    var popoverAccounts: [AccountConfig] {
        let shown = shownAccounts
        let fullness = shown.reduce(into: [String: Double]()) { result, account in
            result[account.id] = MenuBarRule.window(of: statuses[account.id]?.snapshot, now: popoverNow)?.usedPercent
        }
        return config.accountOrder.sorted(shown, fullness: fullness)
    }

    /// Set-up accounts the popover does not show: turned off, missing their files, or unable to connect. Link-only
    /// accounts are left out by design, so they are not counted.
    var hiddenAccounts: [AccountConfig] {
        let shown = Set(shownAccounts.map(\.id))
        return config.accounts.filter { !$0.provider.isLinkOnly && !shown.contains($0.id) }
    }

    private func cannotConnect(_ account: AccountConfig) -> Bool {
        let status = status(for: account)
        return switch status.error {
        case .cliNotFound: true
        case .notSignedIn: status.snapshot == nil
        default: false
        }
    }

    func status(for account: AccountConfig) -> AccountStatus {
        statuses[account.id] ?? AccountStatus()
    }

    /// Nothing leaves the model: no save, fetch, scan, state file or permission request.
    private var isInert: Bool { previewMode || readOnly }

    /// The newest successful check among the accounts that report windows, else among every account shown. A saved
    /// copy counts with its own date, which is the honest age of what is on screen.
    var lastUpdated: Date? {
        func newest(_ accounts: [AccountConfig]) -> Date? { accounts.compactMap { statuses[$0.id]?.snapshot?.fetchedAt }.max() }
        return newest(accounts.filter(\.provider.reportsWindows)) ?? newest(accounts)
    }

    /// The soonest an automatic check of an account that needs the network can run.
    var nextNetworkCheck: Date? {
        scheduler.nextCheck(accounts.filter(\.provider.checkUsesNetwork).map(\.id))
    }

    /// Providers with an account here whose status page reports a partial or major outage of a product Tokenjar watches,
    /// with the worse of the two. Degraded performance, maintenance and incidents matched only by name stay on the card.
    /// The header shows no age, so an answer old enough for the card to show its age counts only there.
    var statusOutages: [ProviderID: ProviderHealthItem.Level] {
        let tracked = Set(accounts.map(\.provider))
        var outages: [ProviderID: ProviderHealthItem.Level] = [:]
        for (provider, health) in providerHealth where tracked.contains(provider) {
            guard let answer = health.answer, !answer.showsAge(now: popoverNow) else { continue }
            let levels = Set(answer.items.map(\.level))
            if levels.contains(.majorOutage) {
                outages[provider] = .majorOutage
            } else if levels.contains(.partialOutage) {
                outages[provider] = .partialOutage
            }
        }
        return outages
    }

    static let pinnedAccountKey = "menuBarPinnedAccount"

    /// The account pinned to the menu bar on this Mac. A preference rather than config: config.json is shared between
    /// Macs, and the account worth watching differs from one to the next.
    private(set) var pinnedAccountID: String?

    func setPinnedAccount(_ id: String?) {
        pinnedAccountID = id
        preferences.set(id, forKey: Self.pinnedAccountKey)
    }

    /// The pinned account while the menu bar shows it; a pin on an account that is off, missing or hidden from the
    /// menu bar does nothing.
    var pinnedAccount: AccountConfig? {
        accounts.first { $0.id == pinnedAccountID && $0.showInMenuBar && $0.provider.reportsWindows }
    }

    var menuBarState: MenuBarState {
        MenuBarState.make(
            accounts: shownAccounts.filter(\.showInMenuBar), statuses: statuses, config: config, now: now,
            connectivity: connectivity, settingsProblem: settingsProblem, pinned: pinnedAccountID
        )
    }

    // MARK: Lifecycle

    func start() {
        signal(SIGPIPE, SIG_IGN)
        loadState()

        ticker = Timer.scheduledTimer(withTimeInterval: RefreshScheduler.tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.systemWillSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.systemDidWake() }
            },
        ]
        network.start { [weak self] path in self?.networkPathChanged(path) }
        Task { await launchRefresh(adoptingNewProviders: true) }
        scanHistory()
    }

    /// The launch refresh waits for the monitor's first report, or `firstPathWait` without one, so a launch while
    /// offline spawns nothing that needs the network. Accounts adopted here wait with it.
    @discardableResult
    func launchRefresh(firstPathWait: Duration = .seconds(1), adoptingNewProviders: Bool = false) async -> Task<Void, Never>? {
        if networkWatch.path == nil {
            await withCheckedContinuation { continuation in
                firstPathWaiters.append(continuation)
                Task { [weak self] in
                    try? await Task.sleep(for: firstPathWait)
                    self?.resumeFirstPathWaiters()
                }
            }
        }
        if adoptingNewProviders { adoptNewlyDetectedProviders() }
        return refresh(force: true)
    }

    private func resumeFirstPathWaiters() {
        let waiters = firstPathWaiters
        firstPathWaiters = []
        waiters.forEach { $0.resume() }
    }

    // MARK: Network

    /// Each report from the path monitor. Tests call it directly, so no test touches the Mac's network.
    @discardableResult
    func networkPathChanged(_ path: NetworkPath) -> Task<Void, Never>? {
        let event = networkWatch.report(path, at: clock())
        resumeFirstPathWaiters()
        return networkStateChanged(event)
    }

    /// Runs when `NetworkWatch` said a settle was due. Tests move their clock and call it themselves.
    @discardableResult
    func settleNetwork() -> Task<Void, Never>? {
        guard !systemAsleep else { return nil }
        return networkStateChanged(networkWatch.settle(at: clock()))
    }

    private func networkStateChanged(_ event: NetworkWatch.Event?) -> Task<Void, Never>? {
        scheduleSettle()
        updateConnectivity()
        // Between sleep and the delayed wake refresh, that refresh does the work.
        guard let event, !sleeping else { return nil }
        switch event {
        case .wentOffline:
            return nil
        case .blipEnded:
            return refresh(force: false)
        case .cameBackOnline:
            // Accounts that failed in the seconds before offline was declared were pushed a full interval out, so the
            // first return checks every account. A network that drops and returns every few seconds must not respawn
            // every CLI each time.
            let now = clock()
            if let last = lastBackOnlineRefresh, now.timeIntervalSince(last) < RefreshScheduler.popoverRefreshAge {
                return refresh(force: false)
            }
            lastBackOnlineRefresh = now
            return refresh(force: true)
        }
    }

    private func scheduleSettle() {
        settleTask?.cancel()
        guard let due = networkWatch.nextSettle else { return }
        let delay = max(0, due.timeIntervalSince(clock()))
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.settleNetwork()
        }
    }

    /// Previews set `connectivity` themselves.
    private func updateConnectivity() {
        guard !isInert else { return }
        let current = Connectivity.make(
            watch: networkWatch, accounts: accounts, statuses: statuses, isLatched: probeLatch.isLatched, previous: connectivity
        )
        if current != connectivity { connectivity = current }
    }

    /// Everything `start` reads from disk, without timers or observers. The Headroom move comes first, so the config and
    /// the database open under their new names.
    func loadState() {
        if let banner = moveLegacyData() {
            waitingForLegacyMove = true
            configLoadFailed = true
            setConfigProblem(banner, file: nil)
            return
        }
        loadConfig(firstRunAllowed: true)
        do {
            store = try SQLiteUsageStore(url: paths.databaseFile)
            historyProblem = nil
        } catch {
            store = nil
            historyProblem = "History is unavailable: could not open the database."
        }
        priceTable = PriceTable.load(bundled: ProviderLogo.resourceURL("pricing.json"), override: paths.pricingOverrideFile)
        seedFromStore()
        loadAlertState()
        loadProbeLatch()
    }

    /// What `loadState` shows, for `--render-windows --real-data`: config.json without a first run or the Headroom move,
    /// history from `store` (a copy the caller made), and the probe latch. The model is read-only from here on.
    func loadReadOnly(store: any UsageStore) {
        readOnly = true
        loadConfig()
        self.store = store
        priceTable = PriceTable.load(bundled: ProviderLogo.resourceURL("pricing.json"), override: paths.pricingOverrideFile)
        seedFromStore()
        loadProbeLatch()
    }

    func popoverWillOpen() {
        now = clock()
        popoverNow = now
        checkProviderHealth(userInitiated: false)
        checkExchangeRates(userInitiated: false)
        checkForUpdatesIfDue()
        guard RefreshScheduler.shouldRefreshOnPopoverOpen(lastRefreshAt: lastRefreshAt, now: now) else { return }
        refresh(force: true)
    }

    @discardableResult
    func checkForUpdatesIfDue() -> Task<Void, Never>? {
        guard !isInert else { return nil }
        return updates?.checkIfDue(holdsChecks: networkWatch.holdsChecks)
    }

    @discardableResult
    func tick() -> Task<Void, Never>? {
        now = clock()
        if isPopoverShown { popoverNow = now }
        let day = Calendar.current.startOfDay(for: now)
        if day != historyDay {
            historyDay = day
            historyRevision += 1
        }
        guard !sleeping else { return nil }
        checkForUpdatesIfDue()
        if !isInert {
            updater?.installIfIdle(windowOpen: isPopoverShown || presenter.hasOpenWindows(), automatic: updates?.mode == .automatic)
        }
        refreshAccounts()
        reloadConfigIfChanged()
        let fetches = refresh(force: false)
        if RefreshScheduler.shouldScan(lastScanAt: lastScanAt, now: now) { scanHistory() }
        return fetches
    }

    /// Ticks pause from sleep until the delayed wake refresh. A tick in the first seconds after wake would fetch
    /// every overdue account before the network is back, and that failure would hold for a full interval.
    func systemWillSleep() {
        sleeping = true
        systemAsleep = true
    }

    @discardableResult
    func systemDidWake(networkDelay: Duration = .seconds(8)) async -> Task<Void, Never>? {
        systemAsleep = false
        networkWatch.restart(at: clock())
        scheduleSettle()
        try? await Task.sleep(for: networkDelay)
        sleeping = false
        // This refresh checks every account, so it pays the return an outage still owes; checking them all again a
        // few seconds later, when the path settles, would only respawn every CLI.
        if networkWatch.returnPending, !networkWatch.holdsChecks { lastBackOnlineRefresh = clock() }
        return refresh(force: true)
    }

    /// nil once nothing of Headroom's is left to move, else the banner that says why it stayed.
    private func moveLegacyData() -> String? {
        let log = Logger(subsystem: AppPaths.bundleIdentifier, category: "legacy-move")
        let running = legacyAppIsRunning()
        for event in LegacyMigration.run(paths: paths, legacyAppIsRunning: running) {
            if case .failed(let reason) = event {
                log.error("Headroom data not moved: \(reason, privacy: .public)")
            } else {
                log.notice("Headroom data: \(String(describing: event), privacy: .public)")
            }
        }
        guard LegacyMigration.hasDataToMove(paths: paths) else { return nil }
        return running
            ? "Headroom is still running, so its settings and history were not moved. Quit Headroom, then reopen Tokenjar."
            : "Headroom's settings and history could not be moved, so neither is loaded. Tokenjar tries again when it next opens."
    }

    // MARK: Config

    /// Only `start` passes `firstRunAllowed`: discovery then writes a new config.json, and only when nothing at all,
    /// not even a dangling stow link, is at its path. A reload never writes, so a config.json missing for a moment
    /// (a branch switch in the dotfiles repo) keeps the current settings instead of replacing the user's.
    func loadConfig(firstRunAllowed: Bool = false) {
        guard !waitingForLegacyMove else { return }
        let configStore = ConfigStore(paths: paths)
        defer { configStamp = currentConfigStamp() }
        do {
            if let loaded = try configStore.load() {
                config = loaded.merged
                baseConfig = loaded.base
                hasLocalOverrides = loaded.hasLocalOverrides
                configLoaded()
            } else if firstRunAllowed, !configPathIsTaken {
                // CodexBar's settings are imported only from Settings > General, which shows the changes first.
                var fresh = AppConfig()
                fresh.accounts = AccountDiscovery.discover(paths: paths, cli: cliLocator(for: fresh))
                config = fresh
                baseConfig = fresh
                configLoaded()
                do { try configStore.write(fresh) } catch { setConfigProblem("Could not create config.json.") }
            } else {
                configLoadFailed = true
                setConfigProblem("config.json is missing or its link is broken. Keeping the current settings and saving nothing until it is back.")
            }
        } catch {
            configLoadFailed = true
            setConfigProblem(loadFailureMessage(error), file: Self.fileAtFault(error))
        }
    }

    /// Adds an account for each detected provider the config neither has nor lists in `removedProviders`. A failed save is
    /// retried at the next launch; `updateConfig` adds nothing after a failed load.
    func adoptNewlyDetectedProviders() {
        let discovered = AccountDiscovery.discover(paths: paths, cli: cliLocator(for: config))
        let add = AccountDiscovery.adoptNewlyDetected(discovered: discovered, existing: config.accounts, removed: config.removedProviders)
        if !add.isEmpty { updateConfig { $0.accounts.append(contentsOf: add) } }
    }

    /// Removes an account in Settings. The provider is recorded against config.json's own accounts, not the merged view.
    func removeAccount(id: String) {
        let record = AppConfig.providerToRecord(removing: id, shared: baseConfig.accounts)
        updateConfig { config in
            config.accounts.removeAll { $0.id == id }
            if let record, !config.removedProviders.contains(record) { config.removedProviders.append(record) }
        }
    }

    /// What the app shows after a load of `file` fails, for window renders: nothing is read, and edits stop.
    /// `nothingLoaded` is the launch failure, with no settings from before to keep.
    func showFailedLoad(of file: String, nothingLoaded: Bool) {
        hasLoadedConfig = !nothingLoaded
        configLoadFailed = true
        setConfigProblem(loadFailureMessage(ConfigError.invalidJSON(file: file, detail: "render")), file: file)
    }

    private func setConfigProblem(_ message: String?, file: String? = "config.json") {
        configProblem = message
        configProblemFile = message == nil ? nil : file
    }

    private func configLoaded() {
        configLoadFailed = false
        hasLoadedConfig = true
        setConfigProblem(nil)
    }

    /// An error that names no file is shown against config.json, whose folder also holds config.local.json.
    private static func fileAtFault(_ error: Error) -> String {
        switch error as? ConfigError {
        case .invalidJSON(let name, _), .duplicateAccountID(let name, _): name
        default: "config.json"
        }
    }

    private func loadFailureMessage(_ error: Error) -> String {
        var problem = "Could not read config.json or config.local.json."
        if case ConfigError.invalidJSON(let name, _) = error { problem = "Could not read \(name)." }
        if let message = (error as? ConfigError)?.userMessage { problem = message }
        let fallback = hasLoadedConfig ? "Using the last good settings" : "No settings are loaded"
        return "\(problem) \(fallback), and nothing is saved until it is fixed and reloaded."
    }

    /// lstat, not stat: a stow link whose target is gone still takes the path.
    private var configPathIsTaken: Bool {
        (try? FileManager.default.attributesOfItem(atPath: paths.configFile.path)) != nil
    }

    /// Picks up edits made outside the app, e.g. a `git pull` in the dotfiles repo the config is stowed from.
    private func reloadConfigIfChanged() {
        guard !isInert, currentConfigStamp() != configStamp else { return }
        let before = config.accounts
        loadConfig()
        refreshEditedAccounts(from: before)
    }

    private func currentConfigStamp() -> [Date?] {
        [paths.configFile, paths.localConfigFile].map { url in
            (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.modificationDate] as? Date
        }
    }

    /// Applies an edit from Settings and saves it to config.json (through the stow symlink if there is one).
    /// While the last load failed, the edit is neither applied nor saved, and an edit whose save fails is undone; the
    /// banner says why.
    func updateConfig(_ edit: (inout AppConfig) -> Void) {
        // An outside change since the last tick is the base of this edit, or saving would revert it.
        reloadConfigIfChanged()
        guard isInert || !configLoadFailed else { return }
        let old = config
        var new = config
        edit(&new)
        guard new != old else { return }
        config = new
        guard !isInert else { return }
        do {
            baseConfig = try ConfigStore(paths: paths).save(old: old, new: new, base: baseConfig)
            setConfigProblem(nil)
        } catch {
            config = old
            setConfigProblem("Could not save config.json.")
        }
        configStamp = currentConfigStamp()
        refreshEditedAccounts(from: old.accounts)
        // Quiet grant only: the Alerts pane's "Allow banners" is the one place the system prompt appears.
        if config.alerts.enabled, !old.alerts.enabled { requestNotificationPermission(prominent: false) }
    }

    private func refreshEditedAccounts(from old: [AccountConfig]) {
        guard config.accounts != old else { return }
        scheduler.invalidate(config.accounts.filter { !old.contains($0) }.map(\.id))
        refresh(force: false)
    }

    // MARK: Refresh

    /// `force` skips the refresh interval (popover open, wake, the header button) but not a rate-limit backoff.
    /// `userInitiated` is what the user asked for, which macOS's path status never holds back.
    @discardableResult
    func refresh(force: Bool, userInitiated: Bool = false) -> Task<Void, Never>? {
        // Launch, wake and a return from offline force a refresh too, and must not ask the status pages.
        if userInitiated {
            checkProviderHealth(userInitiated: true)
            checkExchangeRates(userInitiated: true)
        }
        // Read once: a later reading for the start would push every next check back by the time this one took to begin.
        let current = clock()
        scheduler.followClockSetBack(now: current)
        // Removed before `due`, so a held account is not begun (but for the probe below), keeps its next due time,
        // and stays due.
        let held = !userInitiated && networkWatch.holdsChecks
        let candidates = held ? accounts.filter { !$0.provider.checkUsesNetwork } : accounts
        var due = Set(scheduler.due(candidates.map(\.id), now: current, force: force))
        // A live answer from the probe lifts the hold in `fetch`; a failed one leaves it for the next probe. The account
        // tried longest ago goes first, so one that fails for its own reasons (signed out) cannot keep the hold on.
        // A latched account would be dropped in `fetch` after spending the probe.
        if held, networkWatch.probeDue(at: current) {
            let networked = accounts.filter { $0.provider.checkUsesNetwork && !probeLatch.isLatched($0.id) }
            let oldestFirst = scheduler.due(networked.map(\.id), now: current, force: force)
                .sorted { (statuses[$0]?.lastAttempt ?? .distantPast) < (statuses[$1]?.lastAttempt ?? .distantPast) }
            if let probe = oldestFirst.first {
                networkWatch.probed(at: current)
                due.insert(probe)
            }
        }
        return fetch(accounts.filter { due.contains($0.id) }, startedAt: current)
    }

    /// An explicit per-account check, such as Settings > Test: it overrides the interval and a rate-limit backoff.
    @discardableResult
    func refresh(accountID: String) -> Task<Void, Never>? {
        let targets = accounts.filter { $0.id == accountID && !scheduler.inFlight.contains($0.id) }
        return fetch(targets, startedAt: clock())
    }

    /// The one way to probe an account again after its probe spent tokens or quota: one run, latched again if it
    /// repeats.
    @discardableResult
    func retryProbe(accountID: String) -> Task<Void, Never>? {
        if probeLatch.release(accountID) { saveProbeLatch() }
        return refresh(accountID: accountID)
    }

    private func fetch(_ targets: [AccountConfig], startedAt: Date) -> Task<Void, Never>? {
        guard !isInert else { return nil }
        let targets = withoutLatchedProbes(targets)
        guard !targets.isEmpty else { return nil }
        scheduler.begin(targets.map(\.id), at: startedAt)
        for account in targets {
            statuses[account.id, default: AccountStatus()].isRefreshing = true
        }
        isRefreshing = true
        let startedUnusable = networkWatch.path == .unusable
        let context = FetchContext(cli: cliLocator(for: config), paths: paths)
        let jobs = targets.map { ($0, fetcher($0.provider)) }
        return Task {
            var dropped = false, stored = false
            await withTaskGroup(of: (AccountConfig, Result<UsageSnapshot, FetchError>).self) { group in
                for (account, fetcher) in jobs {
                    group.addTask {
                        do {
                            let snapshot = try await fetcher.fetch(account, context: context)
                            return (account, .success(snapshot))
                        } catch let error as FetchError {
                            return (account, .failure(error))
                        } catch {
                            return (account, .failure(.network(String(describing: type(of: error)))))
                        }
                    }
                }
                for await (account, result) in group {
                    switch apply(result, to: account) {
                    case .dropped: dropped = true
                    case .applied(let sampled): stored = stored || sampled
                    }
                    if startedUnusable, account.provider.checkUsesNetwork, case .success(let snapshot) = result, snapshot.liveCheckFailure == nil {
                        // macOS called the path unusable, yet a provider answered: a VPN or tunnel it misreads. Trusting
                        // the report would stop every automatic check for good.
                        networkWatch.trustAnswers()
                        scheduleSettle()
                    }
                    updateConnectivity()
                    isRefreshing = !scheduler.inFlight.isEmpty
                }
            }
            lastRefreshAt = clock()
            now = clock()
            if isPopoverShown { popoverNow = now }
            if stored { historyRevision += 1 }
            if dropped { refresh(force: false) }
        }
    }

    private enum Applied {
        /// The account was edited, disabled or removed while its fetch ran. The result describes the old settings, so
        /// it is not shown, stored or alerted on, and the account is due again at once.
        case dropped
        /// `sampled` is true when the store kept a new window sample.
        case applied(sampled: Bool)
    }

    private func apply(_ result: Result<UsageSnapshot, FetchError>, to account: AccountConfig) -> Applied {
        let current = clock()
        let result = result.map { withInPlaceResets(withMonthlyBudget($0, account: account, now: current)) }
        var modelTurn: ProbeLatch.CLI?, rateLimited = false
        if case .failure(let error) = result {
            modelTurn = ProbeLatch.CLI(modelTurn: error)
            if case .rateLimited = error { rateLimited = true }
        }
        let live = config.accounts.first { $0.id == account.id }
        // A model turn has already spent tokens or quota whatever changed meanwhile, so it always latches.
        guard live == account || modelTurn != nil else {
            scheduler.finish(account.id, at: current, delay: nil, rateLimited: false)
            statuses[account.id]?.isRefreshing = false
            return .dropped
        }

        var status = statuses[account.id] ?? AccountStatus()
        status.isRefreshing = false
        status.lastAttempt = current
        var sampled = false
        switch result {
        case .success(let snapshot):
            status.snapshot = snapshot
            status.error = nil
            sampled = (try? store?.record(snapshot)) ?? false
        case .failure(let error):
            status.error = error
        }
        statuses[account.id] = status
        let delay = RefreshScheduler.retryDelay(
            accountMinutes: account.refreshMinutes, globalMinutes: config.refreshMinutes,
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, result: result
        )
        scheduler.finish(account.id, at: current, delay: delay, rateLimited: rateLimited)
        if let modelTurn {
            probeLatch.latch(account.id, cli: modelTurn, binary: ProbeLatch.fingerprint(ofBinaryAt: cliLocator(for: config).locate(modelTurn.rawValue)))
            saveProbeLatch()
        }

        let previousAlertState = alertState
        let outcome = alertOutcome(for: live ?? account, result: result, now: current)
        notifications?.handle(outcome)
        if alertState != previousAlertState { saveAlertState() }
        return .applied(sampled: sampled)
    }

    func alertOutcome(for account: AccountConfig, result: Result<UsageSnapshot, FetchError>, now: Date) -> AlertOutcome {
        let daily = (try? result.get()).flatMap { dailySpend(for: account, snapshot: $0, now: now) }
        return AlertEngine.evaluate(
            account: account, result: result, config: config, state: &alertState, now: now, daily: daily,
            runOutNote: { window in
                (try? result.get()).flatMap { limitSplit(for: account, snapshot: $0, windowID: window.id, now: now) }?.alertSentence
            }
        )
    }

    /// Added before the snapshot is stored, so its samples feed the Today bar and the dashboard as a seat's cap does.
    private func withMonthlyBudget(_ snapshot: UsageSnapshot, account: AccountConfig, now: Date) -> UsageSnapshot {
        guard account.monthlyBudget != nil, let monthStart = Calendar.current.dateInterval(of: .month, for: now)?.start else { return snapshot }
        let usd = DashboardMath.cost(pricedUsage(accountIDs: [account.id], since: monthStart), since: monthStart).amount
        let currency = account.budgetCurrency ?? "USD"
        guard let spent = currency == "USD" ? usd : exchangeRates?.convert(usd: usd, to: currency) else {
            guard MonthlyBudget.applies(to: snapshot) else { return snapshot }
            var out = snapshot
            out.notes.append(MonthlyBudget.untrackedNote(budgetCurrency: currency, displayCurrency: effectiveCurrency))
            return out
        }
        return MonthlyBudget.apply(account.monthlyBudget, spent: spent, currency: currency, to: snapshot, now: now)
    }

    /// Set on the snapshot, so every surface that computes a pace, `--status` included, agrees on where it starts.
    private func withInPlaceResets(_ snapshot: UsageSnapshot) -> UsageSnapshot {
        var out = snapshot
        let last = statuses[snapshot.accountID]?.snapshot
        for (index, window) in snapshot.windows.enumerated() {
            guard let start = BurnUpChart.cycleStart(of: window) else { continue }
            var checks = samples(accountID: snapshot.accountID, windowID: window.id, since: start)
            var known: Date?
            // The store holds a repeated reading back until the next change, which may be this one.
            if let last, let held = last.windows.first(where: { $0.id == window.id }) {
                checks.append(WindowSample(accountID: last.accountID, windowID: held.id, timestamp: last.fetchedAt, usedPercent: held.usedPercent, resetsAt: held.resetsAt))
                known = InPlaceReset.settledStart(of: held, for: window, checkedAt: snapshot.fetchedAt)
            }
            out.windows[index].startedAt = InPlaceReset.startedAt(of: window, samples: checks, checkedAt: snapshot.fetchedAt) ?? known
        }
        return out
    }

    /// Accounts whose last probe spent tokens or quota stay out, unless the binary of the CLI that ran it has changed.
    private func withoutLatchedProbes(_ targets: [AccountConfig]) -> [AccountConfig] {
        guard !probeLatch.isEmpty else { return targets }
        let locator = cliLocator(for: config)
        if probeLatch.releaseAll(unlessBinary: { ProbeLatch.fingerprint(ofBinaryAt: locator.locate($0.rawValue)) }) { saveProbeLatch() }
        return targets.filter { !probeLatch.isLatched($0.id) }
    }

    private func cliLocator(for config: AppConfig) -> CLILocator {
        CLILocator(home: paths.home, overrides: config.cliPaths)
    }

    // MARK: Provider status

    /// Settings > General's switch. Turning it on sends nothing by itself; the next popover open or refresh asks.
    /// Turning it off forgets every answer at once and drops those still in flight.
    func setProviderStatus(_ on: Bool) {
        healthSetting.isOn = on
        providerStatusOn = on
        guard !on else { return }
        healthGeneration += 1
        healthInFlight = []
        providerHealth = [:]
    }

    /// Asks the status page of each provider with an account here, once per provider. Popover open asks only a provider
    /// last asked `ProviderHealth.askAgainAfter` ago or more, answered or not, and nothing while checks are held offline;
    /// a refresh the user starts asks every one. The outcome never reaches connectivity, an account or the menu bar.
    @discardableResult
    func checkProviderHealth(userInitiated: Bool) -> Task<Void, Never>? {
        guard !isInert, providerStatusOn, userInitiated || !networkWatch.holdsChecks else { return nil }
        let current = clock()
        var providers: [ProviderID] = []
        for provider in accounts.map(\.provider) where provider.statusFeedURL != nil && !providers.contains(provider) {
            guard !healthInFlight.contains(provider) else { continue }
            if userInitiated || (providerHealth[provider] ?? ProviderHealth()).isDue(now: current) { providers.append(provider) }
        }
        guard !providers.isEmpty else { return nil }
        for provider in providers {
            providerHealth[provider, default: ProviderHealth()].asked(at: current)
            healthInFlight.insert(provider)
        }
        let generation = healthGeneration, fetch = healthFetcher
        let task = Task {
            await withTaskGroup(of: (ProviderID, Result<ProviderHealthAnswer, FetchError>).self) { group in
                for provider in providers {
                    group.addTask {
                        do {
                            return (provider, .success(try await fetch(provider)))
                        } catch let error as FetchError {
                            return (provider, .failure(error))
                        } catch {
                            return (provider, .failure(.network(String(describing: type(of: error)))))
                        }
                    }
                }
                for await (provider, result) in group where generation == healthGeneration {
                    healthInFlight.remove(provider)
                    providerHealth[provider, default: ProviderHealth()].record(result)
                    if case .failure(let error) = result {
                        let line = Self.healthLogLine(provider, error)
                        Logger(subsystem: AppPaths.bundleIdentifier, category: "provider-status").log(level: line.level, "\(line.message, privacy: .public)")
                    }
                }
            }
        }
        healthCheck = task
        return task
    }

    /// One line per failed check: the host and the kind of failure, never the answer. An answer that does not decode
    /// means the feed changed under Tokenjar, a bug rather than an outage, so it is an error; the rest are notices.
    static func healthLogLine(_ provider: ProviderID, _ error: FetchError) -> (level: OSLogType, message: String) {
        let host = provider.statusFeedURL?.host() ?? provider.rawValue
        switch error {
        case .parse(let detail): return (.error, "\(host): the answer did not decode (\(detail))")
        case .timeout: return (.default, "\(host): no answer within \(Int(ProviderHealthFetcher.timeout)) s")
        case .network(let detail): return (.default, "\(host): \(detail)")
        default: return (.default, "\(host): \(error)")
        }
    }

    // MARK: Currency

    static let currencyPickKey = "displayCurrency"
    static let exchangeRatesKey = "exchangeRates"

    /// The currency picked in Settings; nil is Automatic. A preference rather than config: config.json is shared between
    /// Macs, and the currency worth showing follows the Mac's region.
    private(set) var currencyPick: String?

    /// The latest ECB rates seen on this Mac, kept across launches so the first open after a launch can convert at once.
    private(set) var exchangeRates: ExchangeRates?

    var effectiveCurrency: String { DisplayCurrency.effective(pick: currencyPick, locale: locale) }

    /// The region's code, for the Automatic row's label.
    var regionCurrency: String { DisplayCurrency.regionDefault(locale) }

    var costCurrency: CostCurrency { CostCurrency.resolve(effectiveCurrency, rates: exchangeRates) }

    /// Picking a currency is a request, so it fetches at the user cooldown rather than the automatic one.
    func setCurrencyPick(_ code: String?) {
        currencyPick = code
        preferences.set(code, forKey: Self.currencyPickKey)
        checkExchangeRates(userInitiated: true)
    }

    /// Asks the ECB when the rates are older than its latest publication. USD never asks, so a Mac set to USD sends
    /// nothing. Automatic triggers wait while checks are held offline; a refresh or a pick the user made does not.
    @discardableResult
    func checkExchangeRates(userInitiated: Bool) -> Task<Void, Never>? {
        guard !isInert, effectiveCurrency != "USD", rateCheck == nil, userInitiated || !networkWatch.holdsChecks else { return nil }
        let current = clock()
        guard ExchangeRateSchedule.isDue(rates: exchangeRates, lastFruitlessAttempt: lastFruitlessRateAttempt, now: current, userInitiated: userInitiated) else { return nil }
        let fetch = rateFetcher
        let task = Task {
            let result: Result<ExchangeRates, FetchError>
            do {
                result = .success(try await fetch())
            } catch let error as FetchError {
                result = .failure(error)
            } catch {
                result = .failure(.network(String(describing: type(of: error))))
            }
            applyRates(result, askedAt: current)
            rateCheck = nil
        }
        rateCheck = task
        return task
    }

    private func applyRates(_ result: Result<ExchangeRates, FetchError>, askedAt: Date) {
        switch result {
        case .success(let rates) where exchangeRates.map({ rates.date > $0.date }) ?? true:
            exchangeRates = rates
            lastFruitlessRateAttempt = nil
            preferences.set(try? JSONEncoder().encode(rates), forKey: Self.exchangeRatesKey)
            reapplyBudgets()
        case .success:
            lastFruitlessRateAttempt = askedAt
        case .failure(let error):
            lastFruitlessRateAttempt = askedAt
            let host = ExchangeRateFetcher.url.host() ?? "ecb.europa.eu"
            let detail: String
            switch error {
            case .parse(let text): detail = "the answer did not decode (\(text))"
            case .timeout: detail = "no answer within \(Int(ExchangeRateFetcher.timeout)) s"
            case .network(let text): detail = text
            default: detail = "\(error)"
            }
            Logger(subsystem: AppPaths.bundleIdentifier, category: "exchange-rates").log("\(host, privacy: .public): \(detail, privacy: .public)")
        }
    }

    /// A budget outside USD is measured at the rates the snapshot was fetched with, so new rates re-measure it from
    /// the store without asking any provider.
    private func reapplyBudgets() {
        let current = clock()
        for account in accounts where (account.budgetCurrency ?? "USD") != "USD" {
            guard let snapshot = statuses[account.id]?.snapshot else { continue }
            statuses[account.id]?.snapshot = withMonthlyBudget(MonthlyBudget.removed(from: snapshot), account: account, now: current)
        }
    }

    // MARK: History

    /// Reads local harness logs incrementally off the main thread and stores per-response token counts.
    func scanHistory() {
        guard !scanning, !isInert, let store else { return }
        scanning = true
        let jobs = accounts.compactMap { account in FetcherRegistry.scanner(for: account.provider).map { (account, $0) } }
        let paths = self.paths
        let startedAt = clock()
        // Swift 6.2.3 rejects `self` inside `MainActor.run` from a detached task, so the scan is awaited from here.
        Task { [weak self] in
            let changed = await Task.detached(priority: .utility) { HistoryScanJob.run(jobs, store: store, paths: paths) }.value
            guard let self else { return }
            self.scanning = false
            self.lastScanAt = RefreshScheduler.scanStamp(startedAt: startedAt, endedAt: self.clock())
            if changed { self.historyRevision += 1 }
        }
    }

    /// Today against the account's daily budget; nil when the budget is off or the account has no spend limit.
    /// `budget` replaces the account's own, so Settings can show the recommended amount while a fixed one is set.
    func dailySpend(for account: AccountConfig, snapshot: UsageSnapshot, now: Date, budget: DailyBudget? = nil) -> DailySpend? {
        guard let budget = budget ?? account.dailyBudget else { return nil }
        // A month and a day back covers the cycle and the check before local midnight on its first day.
        let samples = samples(accountID: account.id, windowID: UsageWindow.spendCapID, since: now.addingTimeInterval(-32 * 86_400))
        return DailySpend.make(snapshot: snapshot, budget: budget, samples: samples, now: now, calendar: .current, workWeek: WorkWeek(config.paceDays))
    }

    func samples(accountID: String, windowID: String?, since: Date) -> [WindowSample] {
        (try? store?.samples(accountID: accountID, windowID: windowID, since: since)) ?? []
    }

    /// The card's cost line for an account billed per use; nil, without reading the store, for every other account.
    func monthCostLine(snapshot: UsageSnapshot, now: Date) -> MonthCostLine.Lines? {
        guard CostLine.applies(to: snapshot), let monthStart = Calendar.current.dateInterval(of: .month, for: now)?.start else { return nil }
        return MonthCostLine.text(snapshot: snapshot, rows: pricedUsage(accountIDs: [snapshot.accountID], since: monthStart), now: now, currency: costCurrency)
    }

    /// The card's API value section for an account on a plan; nil, without reading the store, for every other account.
    func costSection(for account: AccountConfig, snapshot: UsageSnapshot, now: Date) -> CostSection.Content? {
        guard CostSection.applies(to: snapshot), let start = CostSection.start(now: now) else { return nil }
        let currency = costCurrency
        let planPrice = snapshot.plan.flatMap { priceTable.planPrice(provider: account.provider, plan: $0) }
        return CostSection.make(
            snapshot: snapshot, rows: currency.converted(pricedUsage(accountIDs: [account.id], since: start)), planPrice: planPrice,
            currency: currency, now: now
        )
    }

    static let costSectionExpandedKey = "costSectionExpanded"

    /// Accounts whose API value section is open on this Mac. A preference rather than config, like the menu bar pin.
    private(set) var expandedCostSections: Set<String> = []

    func isCostSectionExpanded(_ accountID: String) -> Bool { expandedCostSections.contains(accountID) }

    func setCostSectionExpanded(_ accountID: String, _ open: Bool) {
        if open { expandedCostSections.insert(accountID) } else { expandedCostSections.remove(accountID) }
        preferences.set(expandedCostSections.sorted(), forKey: Self.costSectionExpandedKey)
    }

    /// nil unless the window covers the whole account for a day or more and this Mac's use in its cycle has a price.
    func limitSplit(for account: AccountConfig, snapshot: UsageSnapshot, windowID: String, now: Date) -> LimitSplit? {
        PercentWorth.windows(account: account, snapshot: snapshot, sharesLocalSource: sharesLocalSource(account))
            .first { $0.id == windowID }
            .flatMap { limitSplit(of: $0, in: snapshot, now: now) }
    }

    /// The split of the limit the card charts, else of the fullest one that has a split.
    func cardSplit(for account: AccountConfig, snapshot: UsageSnapshot, chartWindowID: String?, now: Date) -> LimitSplit? {
        LimitSplit.window(
            account: account, snapshot: snapshot, sharesLocalSource: sharesLocalSource(account), chartWindowID: chartWindowID, now: now
        ).flatMap { limitSplit(of: $0, in: snapshot, now: now) }
    }

    private func sharesLocalSource(_ account: AccountConfig) -> Bool {
        PercentWorth.sharesLocalSource(account, among: accounts, paths: paths)
    }

    private func limitSplit(of window: UsageWindow, in snapshot: UsageSnapshot, now: Date) -> LimitSplit? {
        // Two cycles back, so the last check before an early reset is among them.
        let since = now.addingTimeInterval(-2 * PercentWorth.cycleLength(of: window)(window.resetsAt ?? now))
        let checks = samples(accountID: snapshot.accountID, windowID: window.id, since: since)
        guard let start = LimitSplit.cycleStart(of: window, samples: checks, checkedAt: snapshot.fetchedAt), start < now else { return nil }
        let rows = (try? store?.usage(accountIDs: [snapshot.accountID], in: DateInterval(start: start, end: now))) ?? []
        return LimitSplit.make(windowLabel: window.label, start: start, rows: rows.map(priceTable.priced))
    }

    static let limitSplitExpandedKey = "limitSplitExpanded"

    /// Accounts whose limit split is open on this Mac, kept as `expandedCostSections` is.
    private(set) var expandedLimitSplits: Set<String> = []

    func isLimitSplitExpanded(_ accountID: String) -> Bool { expandedLimitSplits.contains(accountID) }

    func setLimitSplitExpanded(_ accountID: String, _ open: Bool) {
        if open { expandedLimitSplits.insert(accountID) } else { expandedLimitSplits.remove(accountID) }
        preferences.set(expandedLimitSplits.sorted(), forKey: Self.limitSplitExpandedKey)
    }

    func pricedUsage(accountIDs: [String]?, since: Date) -> [PricedUsageRow] {
        let rows = (try? store?.dailyUsage(accountIDs: accountIDs, since: since)) ?? []
        return rows.map(priceTable.priced)
    }

    private func seedFromStore() {
        guard let snapshots = try? store?.latestSnapshots() else { return }
        let ids = Set(config.accounts.map(\.id))
        for snapshot in snapshots where ids.contains(snapshot.accountID) {
            statuses[snapshot.accountID, default: AccountStatus()].snapshot = snapshot
        }
    }

    // MARK: Persisted state

    private var alertStateFile: URL { paths.supportDirectory.appending(path: "alert-state.json") }
    private var probeLatchFile: URL { paths.supportDirectory.appending(path: "probe-latch.json") }

    private func loadAlertState() {
        guard let data = try? Data(contentsOf: alertStateFile), let state = try? JSONDecoder().decode(AlertState.self, from: data) else { return }
        alertState = state
    }

    private func saveAlertState() {
        guard !isInert, let data = try? JSONEncoder().encode(alertState) else { return }
        writeOwnerOnly(data, to: alertStateFile)
    }

    private func loadProbeLatch() {
        guard let data = try? Data(contentsOf: probeLatchFile), let latch = try? JSONDecoder().decode(ProbeLatch.self, from: data) else { return }
        probeLatch = latch
        // Nothing probes a latched account, so without this its card would not say why it stopped updating.
        for id in latch.accountIDs {
            statuses[id, default: AccountStatus()].error = latch.cli(of: id)?.modelTurnError
        }
    }

    private func saveProbeLatch() {
        guard !isInert, let data = try? JSONEncoder().encode(probeLatch) else { return }
        writeOwnerOnly(data, to: probeLatchFile)
    }

    /// A new file lands at the umask's 0644 until the chmod; later atomic rewrites keep 0600. The 0700 folder covers that first moment.
    private func writeOwnerOnly(_ data: Data, to file: URL) {
        try? AppPaths.createOwnerOnlyDirectory(file.deletingLastPathComponent())
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Notifications

    /// Without `prominent` this is the quiet provisional grant (no prompt). `prominent` shows the system prompt
    /// and is only called from an explicit user action.
    func requestNotificationPermission(prominent: Bool) {
        guard let notifications, !isInert else { return }
        Task {
            notificationPermission = await notifications.requestAuthorization(prominent: prominent)
        }
    }

    /// Reads the current grant without asking, so Settings can show whether alerts arrive as banners or quietly.
    func refreshNotificationPermission() {
        guard let notifications, !isInert else { return }
        Task {
            notificationPermission = await notifications.permission()
        }
    }

    // MARK: Actions

    func openProviderDashboard(_ account: AccountConfig) {
        NSWorkspace.shared.open(account.resolvedDashboardURL)
    }

    /// Selects `file` (config.json or config.local.json) in the Finder through its link, or its folder when it is gone.
    func revealConfigFile(_ file: String) {
        let url = (file == "config.local.json" ? paths.localConfigFile : paths.configFile).resolvingSymlinksInPath()
        let exists = FileManager.default.fileExists(atPath: url.path)
        NSWorkspace.shared.activateFileViewerSelecting([exists ? url : url.deletingLastPathComponent()])
    }

    func openStatusPage(_ account: AccountConfig) {
        if let url = account.provider.statusPageURL { NSWorkspace.shared.open(url) }
    }

    func showDashboard(accountID: String? = nil) {
        checkExchangeRates(userInitiated: false)
        presenter.showDashboard(accountID)
    }
    func showSettings(accountID: String? = nil) { presenter.showSettings(accountID) }
    func closePopover() { presenter.closePopover() }

    /// The popover's Quit button and its Command-Q. The app asks first; see `QuitConfirmation`.
    func quit() { presenter.requestQuit() }
}

/// Preferences held in memory: the default for every model but the app's, so tests and renders never read or write
/// this Mac's.
final class MemoryDefaults: DefaultsStoring {
    private var values: [String: Any] = [:]

    func object(forKey defaultName: String) -> Any? { values[defaultName] }
    func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
}
