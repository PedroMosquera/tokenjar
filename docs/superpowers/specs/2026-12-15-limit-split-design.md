# What filled this limit

Date: 2026-12-15. Status: approved.

## Why

A card says how full a limit is and when it runs out. It does not say which work filled it, so the run-out alert arrives without the one thing you need to act on it: what to pause, or move to another account or a cheaper model.

A check against real history supported this. The run-out rule was already met 2 to 4.5 days before each weekly limit that filled, so a better forecast would add little. One project made up more than half of the local cost in most cycles. In six of ten cycles, local cost per 6 hours followed the provider's percent closely (correlation 0.84 to 0.98).

## Goals

1. A collapsed row on the card names the project that used the most of the current limit cycle.
2. Opened, it splits the cycle by project and by model.
3. The run-out alert names that project when one clearly dominates.

## Non-goals

- Splitting the provider's percent ("this project used 40 points of the week"). Other Macs, the web and other apps add to that percent and leave no local log.
- Past cycles, a split by session or subagent, new dashboard views, and new `--status` fields.
- A setting. There is nothing to configure.

## Anti-goals

- Reading as if it covered use on other Macs. Every surface says "this Mac".
- A taller card by default. Closed, this is one line.

## Approaches

| | What it is | Trade-off |
|---|---|---|
| **A. A row on the card (chosen)** | A collapsible row under the burn-up chart | The answer sits under the run-out warning. One more line on the card |
| B. Inside API value | A new part of that section | No new row, but it mixes a 30-day view with a limit cycle and hides the answer behind a click |
| C. Dashboard only | A "This limit cycle" range for Top projects | The smallest change, but the card still does not say why |

## The row

Placement: in `SnapshotBody` (`Sources/Tokenjar/Popover/AccountCard.swift`), straight after the burn-up chart.

```
> Week so far · this Mac                web-app 81%

v Week so far · this Mac                web-app 81%
    web-app      81%        Opus 5.5     46%
    api          14%        Fable 5.2    27%
    Other         5%        Sonnet 5.5   25%
                            Other         2%
    Share of API-equivalent cost since Mon 10:00, from this Mac's logs.
```

- "Week" is the window's own label, so a monthly limit reads "Month so far".
- Each list shows the top 3 and folds the rest into Other. Shares are whole percents; a share above 0 that rounds to 0 reads "<1%".
- Use without a project is "No project", as on the dashboard. If that is all there is, the project list is left out and the closed row names the top model.
- Models without a price cannot be counted. When there are any, the note adds "Not counted, no price: <models>".
- Open or closed is remembered per account on this Mac, as for API value.

## When it shows

All of these must hold:

- The limit covers the whole account, lasts a day or more and has local logs no other account shares. `PercentWorth.windows` already decides this, so per-model weeks and pools never get a split.
- The limit is at least 10% used, the floor What 1% buys uses.
- Some of this Mac's use in the cycle has a price.

With several eligible limits, the card uses the one its burn-up chart shows, or else the fullest.

## The numbers

- The cycle starts one window before its reset, or at the last check before an early reset. Not `PercentWorth.cycles`: it also cuts a cycle when one check answers oddly or the reset time moves, and the alert would then blame the wrong project. Use counts from the cycle's start to now.
- Rows come from `UsageStore.usage(accountIDs:in:)`, priced by `PriceTable.priced`. That query already groups by model and project, so there is no schema change and no new scan.
- Shares are of API-equivalent cost, not tokens: cache reads are most of the tokens and little of the cost.
- Logs are scanned every 5 minutes, so the split can trail the percent by that much.

## The alert

The run-out alert gains a second sentence when the top project has at least half of the cycle's local cost:

> Week will run out about 2d before it resets (09:00). web-app is 81% of this Mac's use.

- Below half, when the top entry is "No project", or when some of the use has no price, the text stays as it is today.
- `AlertEngine` stays free of storage and prices: `AppModel` passes the finished sentence in, as it already passes `daily`.
- No other alert changes, and the alert still fires once per cycle.

## Hazard: personal data

Project folder names would appear in notification banners, Notification Center and, depending on macOS settings, the lock screen, where someone near the screen can read them. Today they appear only on the dashboard. Nothing new is stored or sent. `docs/privacy.md` must say that the popover and the run-out alert show them.

## Done when

- Tests that were seen to fail first cover: the shares and the fold into Other, the 10% floor, a shared log source, a per-model window, an unpriced model, use with no project, an early reset, and the alert just below and at half.
- `make test` passes with `XDG_CONFIG_HOME` unset.
- Rendered snapshots show the row closed and open, in light and dark, with a long project name.
- The split for a real cycle matches a direct query of the history database.
- `docs/usage.md`, `docs/design.md` and `docs/privacy.md` describe it.
- The owner has tried the build by hand before anything is pushed.

## Order

This starts after the Antigravity history work lands, because both change `AccountCard.swift`.

## Calls made in the design, not by the user

- The wording "so far · this Mac", and placement above API value.
- Top 3 plus Other, and the 10% floor.
- The half threshold for naming a project in the alert.
- The alert names a project but not a model.
- No switch to keep project names out of alerts.

## Left to the builder

- Naming and splitting the pure text model from the view, following `CostSection` and `CostSectionView`.
- Whether the two lists sit side by side or stack when a name is long. Check it in the rendered snapshots.
- VoiceOver labels, matching the API value row.
