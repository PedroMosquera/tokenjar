# What Filled This Limit Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show which projects and models used the most of the current limit cycle, on the card and in the run-out alert.

**Architecture:** A pure model (`LimitSplit`) does the shares, the window choice, the cycle start and the text. `AppModel` feeds it stored samples and priced usage, and a thin view (`LimitSplitView`) draws it, as `CostSection` and `CostSectionView` do. `AlertEngine` gets the finished sentence through a closure it calls only when the run-out alert is about to fire, so it stays free of storage and prices.

**Tech Stack:** Swift 6 package, SwiftUI, Swift Testing. Built with the Command Line Tools only.

**Spec:** `docs/superpowers/specs/2026-12-15-limit-split-design.md`

## Before Task 1

Wait until the Antigravity history work is on `main`: it changes `AccountCard.swift`, `BurnUpChart.swift`, `PreviewData.swift` and all three docs. Then rebase `feat/limit-split` on `main` and find each anchor below by name, not by line. In that work `SnapshotBody.chart` takes `verdictWindowID: String?` instead of `verdict`.

## Global Constraints

- Test with `env -u XDG_CONFIG_HOME make test 2>&1 | tail -30`. Plain `swift test` does not build here. "Run the tests" below means this command.
- `@State` only through explicit `State<...>` storage.
- Copy, verbatim: `<Label> so far · this Mac`; `Share of API-equivalent cost since <when>, from this Mac's logs.`; `Not counted, no price: <models>`; `Other`; `No project`; `<project> is <n>% of this Mac's use.`
- Percents come from `Format.percent`, as everywhere else in the app: anything above 0 and under 1 reads `<1%`, and 99 to 100 reads `99%`.
- Model names come from `DashboardMath.displayName`, so they read `claude-opus-5-5`, as in API value. The spec's "Opus 5.5" is a sketch; the app has no such names.
- No schema change, scan, setting, config field or `--status` field. No edit to `VERSION` or the changelog.
- Comments say only what the code cannot. No em or en dashes anywhere.
- Change existing test files with Edit, never through a script.
- Commits: Conventional Commits, no `!`, no trailers, made with `TZ=UTC git commit`. Run the staged dash check first, as its own command.
- Never put a window on the screen: check the look with `--render-windows`. Never run `--probe` or `--scan`.

## Review Focus

1. **A week that began seven calendar days ago** (resets later today): "since Mon 10:00" would read as today. Expect the date instead. Pinned by `aStartSevenDaysBackIsNamedByItsDate` (Task 1).
2. **A limit past its reset, before the next check**: the row would describe the cycle that ended. Expect no row. Pinned by `aWindowPastItsResetIsNotChosen` (Task 1).
3. **Only free models used**: the total is $0. Expect no row, not "nan%". Pinned by `useThatCostsNothingHasNoSplit` (Task 1).
4. **One model logged under a dated and a plain id**: expect one line, not two with the same name. Pinned by `datedAndPlainIdsOfOneModelShareALine` (Task 1).
5. **The 5-hour limit's run-out alert**: expect today's text, with no sentence borrowed from the week. Pinned by `aFiveHourRunOutNamesNoProject` (Task 3).

---

### Task 1: The split itself

**Files:**
- Create: `Sources/Tokenjar/Popover/LimitSplit.swift`
- Modify: `Sources/Tokenjar/Shared/Formatting.swift` (beside `clockTime`)
- Test: create `Tests/TokenjarTests/Popover/LimitSplitTests.swift`; add to `Tests/TokenjarTests/Shared/FormattingTests.swift`

**Interfaces:**
- Consumes: `PercentWorth.windows`, `.cycles`, `.cycleLength`, `.floorPercent`; `DashboardMath.displayName`, `.noProject`, `.tokens`; `Format.percent`.
- Produces:

```swift
nonisolated struct LimitSplit: Equatable, Sendable {
    struct Share: Equatable, Sendable { var name: String; var fraction: Double }
    var windowLabel: String
    var start: Date
    var projects: [Share]        // top 3, then "Other"; empty when no use has a project
    var models: [Share]          // top 3, then "Other"
    var unpricedModels: [String] // display names, sorted

    static func make(windowLabel: String, start: Date, rows: [PricedUsageRow]) -> LimitSplit?
    static func window(account: AccountConfig, snapshot: UsageSnapshot, sharesLocalSource: Bool, chartWindowID: String?, now: Date) -> UsageWindow?
    static func cycleStart(of window: UsageWindow, samples: [WindowSample], now: Date) -> Date?

    var top: Share?              // projects.first ?? models.first
    var alertSentence: String?
    var collapsedLabel: String
    func notes(now: Date, locale: Locale = .current, calendar: Calendar = .current) -> [String]
}
// in Format
static func pastClockTime(_ date: Date, now: Date, locale: Locale = .current, calendar: Calendar = .current) -> String
```

- [ ] **Step 1: Write the failing tests**

Helpers in `LimitSplitTests`: `row(project: String?, model: String = "m", cost: Double?, tokens: Int = 100) -> PricedUsageRow`, built like `PercentWorthTests.priced`, and `make(_ rows:) -> LimitSplit?` with label "Week" and a fixed start. `percents(_ shares:)` maps each share to `"\(name) \(Format.percent(fraction * 100))"`.

```swift
@Test func theTopThreeAreListedAndTheRestFoldIntoOther() throws {
    let split = try #require(make([
        row(project: "web-app", cost: 78), row(project: "api", cost: 14), row(project: "docs", cost: 5),
        row(project: "site", cost: 2.5), row(project: "lab", cost: 0.5), row(project: "web-app", cost: 0),
    ]))
    #expect(percents(split.projects) == ["web-app 78%", "api 14%", "docs 5%", "Other 3%"])
    #expect(split.top?.name == "web-app")
}
@Test func aTinyShareReadsUnderOnePercent()        // costs 999 and 1: "b <1%"
@Test func equalSharesKeepOneOrder()               // "b" and "a" at 50 each, in both input orders: ["a 50%", "b 50%"]
@Test func useWithoutAProjectIsNamedSo()           // "p" 60, nil 40: ["p 60%", "No project 40%"]
@Test func withNoProjectsAtAllTheTopModelLeads()   // nil projects, models "m1" 70 and "m2" 30: projects == [], top?.name == "m1"
@Test func datedAndPlainIdsOfOneModelShareALine()  // "claude-opus-5-5" 1 and "claude-opus-5-5-20260901" 1: ["claude-opus-5-5 100%"]
@Test func unpricedModelsAreNamedAndLeftOutOfTheShares() {
    // "p" on "m" at 10, "q" on "mystery" with cost nil, "q" on "empty" with cost nil and 0 tokens
    // projects ["p 100%"], unpricedModels ["mystery"]
}
@Test func onlyUnpricedUseHasNoSplit()             // nil
@Test func useThatCostsNothingHasNoSplit()         // costs 0 and 0: nil

@Test func theAlertNamesAProjectFromHalfUp() {
    // costs 50/50 over "a" and "b": "a is 50% of this Mac's use."
    // costs 49.9 "a", 30 "b", 20.1 "c": nil
    // nil project 80, "a" 20: nil
    // only nil projects: nil
}
@Test func theTextNamesTheWindowTheMacAndTheStart() {
    // collapsedLabel == "Week so far · this Mac"; with label "Month": "Month so far · this Mac"
    // notes(now: start + 3 days, en_GB, UTC), start Mon 2026-12-07 10:00:
    //   ["Share of API-equivalent cost since Mon 10:00, from this Mac's logs."]
    // with unpriced "a" and "b" a second line: "Not counted, no price: a, b"
}
```

Window choice, with a Claude account and windows `session` 90 %, `weekly` 40 %, `monthly` 60 % (43,200 minutes) and `weekly:Opus` 95 %, all resetting later:

```swift
@Test func theChartsWindowWinsElseTheFullest() {
    // chartWindowID "weekly" -> "weekly"; "weekly:Opus", "session" and nil -> "monthly"
}
@Test func aWindowUnderTenPercentIsNotChosen()     // weekly alone: 9.9 -> nil, 10 -> "weekly"
@Test func aWindowPastItsResetIsNotChosen()        // resetsAt == now -> nil
@Test func aSharedLogSourceHasNoWindow()           // sharesLocalSource true -> nil
```

Cycle start, for a week resetting at day 7 with `now` at day 3:

```swift
@Test func withNoHistoryTheCycleStartsAWindowBeforeItsReset()  // samples [] -> day 0
@Test func anEarlyResetStartsTheCycleAtTheLastCheckBeforeIt()  // last sample at day 2 with resetsAt day 4.5 -> day 2
```

In `FormattingTests`, using that file's `kathmandu` calendar and en_GB:

```swift
@Test func aPastTimeOnTheSameDayIsTheClockAlone()      // "10:00"
@Test func aPastTimeWithinSixDaysLeadsWithTheWeekday() // one day and six days back, "Fri 10:00" style
@Test func aStartSevenDaysBackIsNamedByItsDate()       // "19 Nov 10:00" style, and no weekday
```

- [ ] **Step 2: Run the tests.** Expected: a build failure, because `LimitSplit` does not exist. Add the declarations with bodies returning `nil`, `[]` or `""`, and run again. Expected: every new test that asserts a value fails on its assertion. The tests expecting `nil` pass already; Step 4 proves those.

- [ ] **Step 3: Implement**
  - `make`: skip rows with no requests; sum `cost` by project (`nil` becomes `DashboardMath.noProject`) and by `displayName(model)`; drop sums of 0; sort by cost, then name. Return nil when the total is 0. `projects` is empty when its only key is `noProject`. A model is unpriced when `cost` is nil and its tokens are above 0.
  - `alertSentence`: from `projects.first` when its fraction is at least 0.5 and its name is not `noProject`.
  - `window`: `PercentWorth.windows`, less those that are not started, past their reset or under `floorPercent`.
  - `cycleStart`: append the live value as a sample at `now`, then take `PercentWorth.cycles(...).last?.start`. The appended sample is what makes it work with no history and right after an early reset.
  - `pastClockTime`: the mirror of `clockTime`: the clock alone today, the weekday up to six calendar days back, else day and month.

- [ ] **Step 4: Run the tests.** Expected: all pass. Then break each guard in turn (the zero total, the 10 % floor, `hasReset`, `sharesLocalSource`, the half) and see its test fail. Restore each one.

- [ ] **Step 5: Commit** `feat(popover): work out which projects and models filled a limit cycle`

### Task 2: The row on the card

**Files:**
- Create: `Sources/Tokenjar/Popover/LimitSplitView.swift`
- Modify: `Sources/Tokenjar/App/AppModel.swift` (beside `costSection` and `expandedCostSections`, and the initializer line that loads the latter)
- Modify: `Sources/Tokenjar/Popover/AccountCard.swift` (`SnapshotBody`)
- Modify: `Sources/Tokenjar/App/PreviewData.swift`, `Sources/Tokenjar/App/WindowRenderer.swift` (wherever `apiValue` appears)
- Modify: `docs/usage.md`, `docs/design.md`, `docs/privacy.md`
- Test: create `Tests/TokenjarTests/App/AppModelLimitSplitTests.swift`; add to `Tests/TokenjarTests/App/PreviewDataTests.swift`

**Interfaces:**
- Consumes: everything Task 1 produces.
- Produces, on `AppModel`:

```swift
/// nil unless `PercentWorth.windows` has the window and this Mac's use in its cycle has a price.
func limitSplit(for account: AccountConfig, snapshot: UsageSnapshot, windowID: String, now: Date) -> LimitSplit?
func cardSplit(for account: AccountConfig, snapshot: UsageSnapshot, chartWindowID: String?, now: Date) -> LimitSplit?
static let limitSplitExpandedKey = "limitSplitExpanded"
func isLimitSplitExpanded(_ accountID: String) -> Bool
func setLimitSplitExpanded(_ accountID: String, _ open: Bool)
static func previewLimitSplit(now: Date) -> AppModel   // same default date as the other previews
```

- [ ] **Step 1: Write the failing tests**

The rig follows `AppModelCurrencyTests`: `AppModel(paths: .preview, clock:, defaults: MemoryDefaults())`, an `InMemoryUsageStore`, and a one-model `PriceTable` at $1 per million input tokens. The account is Claude, with `weekly` at 60 % resetting 5 days after `now`. Set `previewMode` before the config, so `accounts` lists it without a CLI installed.

```swift
@Test func theSplitCountsThisAccountsUseInThisCycleOnly() throws {
    // web-app 81 M tokens and api 19 M at now - 1 day; "old" 500 M at now - 3 days (before the cycle);
    // "other" 500 M at now - 1 day under another account id
    let split = try #require(rig.model.cardSplit(for: account, snapshot: snapshot, chartWindowID: "weekly", now: now))
    #expect(split.projects == [.init(name: "web-app", fraction: 0.81), .init(name: "api", fraction: 0.19)])
}
@Test func useBeforeAnEarlyResetIsLeftOut()     // stored sample at now - 1.5 days with resetsAt now + 2 days: use at now - 1.75 days is out, at now - 1 day is in
@Test func aPerModelWeekHasNoSplit()            // windowID "weekly:Opus" -> nil
@Test func anAccountSharingItsLogsHasNoSplit()  // a second Claude account with profileDir "~/.claude" -> nil for both
@Test func theOpenStateIsRememberedPerAccount() // as theExpandedStateIsRememberedPerAccount, key "limitSplitExpanded"
```

In `PreviewDataTests`, add `.previewLimitSplit()` to `previewModels`, plus:

```swift
@Test func theLimitSplitPreviewIsOpenWithALongNameAndAnUnpricedModel() {
    // one account, "claude-personal"; isLimitSplitExpanded; cardSplit's top name has over 30 characters;
    // unpricedModels is not empty; projects and models both end in "Other"
}
```

- [ ] **Step 2: Run the tests.** Expected: FAIL, first to build, then on the assertions once the members are stubbed.

- [ ] **Step 3: Implement the model and the preview**
  - Samples come from `samples(accountID:windowID:since:)`, reaching back two cycle lengths. Usage comes from `store.usage(accountIDs: [account.id], in: DateInterval(start: start, end: now))`, mapped through `priceTable.priced`. Shares have no currency, so there is no conversion.
  - `sharesLocalSource` is `PercentWorth.sharesLocalSource(account, among: accounts, paths: paths)`, as the dashboard passes it.
  - No cache: the same query over a real week took 10 ms, and API value already runs a 30-day one on each draw.
  - `previewLimitSplit`: `preview` with only `claude-personal`, the split open, and extra events in the current week that put one made-up project with a long name at more than half of the cost and add a model with no price.

- [ ] **Step 4: Run the tests.** Expected: all pass.

- [ ] **Step 5: Draw it**
  - `LimitSplitView(accountID: String, split: LimitSplit, now: Date)` copies `CostSectionView`'s button, chevron, font and animation. Trailing text: `split.top`'s name, then its percent. The name truncates in the middle; the label and the percent never do.
  - Open: two equal columns, projects left and models right, each line a name (middle truncation, the full name in `.help`) and a right-aligned monospaced percent. With no projects, the models take the full width. Under them, `split.notes(now:)` in caption, secondary, wrapping.
  - VoiceOver: label `"<Label> so far, this Mac"`, value `"<name> <percent>"`, and hints `Shows the split` and `Hides the split`. Each line reads as one element.
  - In `SnapshotBody`, work out the chart's window once, pass its id to `cardSplit`, and place the row right after `chart(...)`, before the money rows. The choice stays the same when the chart is too short to draw.
  - Renderer: a `limitSplit` model, drawn as `popover-limit-split-<theme>`.

- [ ] **Step 6: Look at it.** Run `make build && .build/debug/Tokenjar --render-windows <scratch folder> --only popover` and open `popover-*` (closed) and `popover-limit-split-*` (open), light and dark. Expected: the closed row is one line, no percent is cut, and the long name truncates in the middle. If model names are cut at half width, stack the two lists instead.

- [ ] **Step 7: Document it**
  - `docs/usage.md`: a `## What filled a limit` section before `## API value`, with a contents entry. Cover what the row and the open lists show, when it appears (the limit covers the whole account, lasts a day or more and is at least 10 % used, and no other account shares the logs), that it covers this Mac only, and that it can trail by 5 minutes.
  - `docs/design.md`: a **Limit split** bullet after **Burn-up chart** with the window choice, the cycle start, shares by cost, the top 3 plus Other, and unpriced models.
  - `docs/privacy.md`: `limitSplitExpanded` in the preferences row, worded like `costSectionExpanded`. After the opening paragraph's sentence on what Tokenjar keeps: "Project folder names show on the dashboard and in the popover."

- [ ] **Step 8: Run the tests, then commit** `feat(popover): show which projects and models filled the current limit`

### Task 3: The run-out alert

**Files:**
- Modify: `Sources/TokenjarCore/Alerts/AlertEngine.swift` (both `evaluate` functions for windows)
- Modify: `Sources/Tokenjar/App/AppModel.swift` (`apply`)
- Modify: `docs/usage.md`, `docs/design.md`, `docs/privacy.md`
- Test: `Tests/TokenjarCoreTests/Alerts/AlertEngineTests.swift`, `Tests/TokenjarTests/App/AppModelLimitSplitTests.swift`

**Interfaces:**
- Consumes: `AppModel.limitSplit(for:snapshot:windowID:now:)`, `LimitSplit.alertSentence`.
- Produces:
  - `AlertEngine.evaluate(..., daily: DailySpend? = nil, runOutNote: (UsageWindow) -> String? = { _ in nil }, locale: ...)`
  - `AppModel.alertOutcome(for account: AccountConfig, result: Result<UsageSnapshot, FetchError>, now: Date) -> AlertOutcome`: the `dailySpend` and `AlertEngine.evaluate` lines moved out of `apply`, so that a test can read the text.

- [ ] **Step 1: Write the failing tests**

`AlertEngineTests`, with `run` gaining a `runOutNote` argument that defaults to `{ _ in nil }`:

```swift
@Test func aRunOutAlertEndsWithTheNoteForItsWindow() {
    // the setup of projectsExhaustionOncePerCycle, with the note "web-app is 81% of this Mac's use."
    #expect(event.body == "5-hour will run out about 1h 40m before it resets (11:00). web-app is 81% of this Mac's use.")
}
@Test func theNoteIsAskedForOnlyWhenTheAlertFires() {
    // count the calls: 0 after the baseline, ["session"] after the alert, still one on the next poll,
    // and none while a threshold alert fires with projectedExhaustion off
}
```

`projectsExhaustionOncePerCycle` stays as it is and pins today's text without a note.

`AppModelLimitSplitTests`, calling `alertOutcome` twice: a baseline at 10 %, then 60 %:

```swift
@Test func theRunOutAlertNamesTheTopProject()  // 81/19: body.hasSuffix("). web-app is 81% of this Mac's use.")
@Test func belowHalfTheAlertNamesNoProject()   // 49/30/21: body.hasSuffix(")")
@Test func aFiveHourRunOutNamesNoProject()     // only "session" runs out, web-app 81 % of the week: body.hasSuffix(")")
```

- [ ] **Step 2: Run the tests.** Expected: FAIL to build, then, with the parameter added but unused, the two tests expecting a sentence fail on the body.

- [ ] **Step 3: Implement.** Call `runOutNote(window)` only past the last guard of the projection branch, and join with `". "`. Change no other alert. `alertOutcome` passes a closure that returns `limitSplit(...)?.alertSentence` for the window's id; a failed result passes none.

- [ ] **Step 4: Run the tests.** Expected: all pass. Nothing new may reach `alert-state.json`: `AlertState` is unchanged.

- [ ] **Step 5: Document it**
  - `docs/usage.md`, the run-out bullet under Alerts: it names the project when one made up at least half of this Mac's use.
  - `docs/design.md`, the Projected exhaustion bullet: the same rule, that "No project" is never named, and that 5-hour and per-model limits get no name.
  - `docs/privacy.md`: extend Task 2's sentence to "Project folder names show on the dashboard, in the popover and in the run-out alert, so one can appear in a notification banner and in Notification Center."

- [ ] **Step 6: Commit** `feat(alerts): name the project behind a limit that will run out`

### Task 4: Check it on real history and hand it over

**Files:**
- Modify: `docs/images/*.png` through `make readme-images`, `README.md` (image descriptions), `docs/development.md` only if a render it lists changed

- [ ] **Step 1: Compare with the database.** In the session scratchpad, write a script that opens `tokenjar.sqlite` read-only, takes the current weekly cycle of each Claude and Codex account (its reset less 7 days, or the last sample before an early reset), prices the events with `Resources/pricing.json`, and prints the shares by project and by model. Render the same moment with `--render-windows renders --real-data --only popover`. Expected: each closed row's name and percent match the script. Keep the script's table for Step 5, delete the renders, and put no real project name in a commit.
- [ ] **Step 2: Redraw the README images** with `make readme-images`. Look at each changed image, and update the popover and API value descriptions in `README.md` to mention the new row.
- [ ] **Step 3: Run the tests and `make app`.** Expected: both succeed. Commit `docs: redraw the README images with the limit split row`.
- [ ] **Step 4: Review.** Run `agent-gates:squad-reviewer` on the whole branch, fix what it confirms, and record its PASS for the commit.
- [ ] **Step 5: Hand over.** Give the owner the build and the one-line command to open it, and ask them to open the row and compare it with the script's table. Stop there: no merge to `main` and no push until they say so. Say that the alert's text is covered by tests only, since a real run-out cannot be staged.

## Calls made in this plan

- Model names read `claude-opus-5-5`, not "Opus 5.5", to match the rest of the app.
- `<1%` covers everything under 1 %, where the spec had only shares that round to 0, also to match the app.
- The alert names no project when some of the use has no price. The card leaves that use out too, but says so when opened.
