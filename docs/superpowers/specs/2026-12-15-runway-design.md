# Runway: the next 7 days, one lane per limit

Date: 2026-12-15. Status: approved.

## Why

Each card shows how one account is doing. Nothing shows them side by side in time, so "which tool can I use on Thursday?" means reading every card and comparing dates.

## Goals

1. In the popover, one glance shows which accounts have room over the next 7 days, which stop, and when each comes back.
2. On the dashboard, you can point at any moment and read who is at their limit then.

## Non-goals

- A new forecast. The lanes draw the run-out the cards already work out, with the same thresholds.
- Anything past a limit's next reset, which is not projected.
- Suggesting which account to use, a setting to hide the block, and clicking a lane to jump to its card. These can follow once it has been used for a while.

## Anti-goals

- Replacing or shrinking a card, its chart or any dashboard chart.
- A lane that disagrees with the card under it.

## Approaches

| Placement | Trade-off |
|---|---|
| **Above the cards (chosen)** | Everything stays. The cards start lower, by about a quarter of the popover with six accounts |
| Lanes only, click to open a card | Shorter, but the charts are a click away |
| Dashboard only | The popover stays as it is, and so does the problem there |

| Style for the time at a limit | Trade-off |
|---|---|
| **Line when blocked, tinted bar when paid (chosen)** | A bar means you can work, so the two cases differ by shape as well as by color |
| Flat tint for both | Quiet, but the two cases look the same |
| Outline when blocked, solid when paid | Clear, but the solid orange is too loud |
| Stripes | The first version, not liked |

## What a lane is

One lane per limit that can stop you on its own:

- An account gets one lane, for its limits of a day or longer that cover the whole account.
- A provider with separate pools gets one lane per pool. Antigravity shows Gemini and Claude and GPT apart, because one can be blocked while the other has room.
- With several such limits (a week and a month), the lane shows the run-out of each, since any of them can stop you. With none running out, it follows the one the card's chart shows.
- A weekly limit for a single model, such as Week · Fable, gets no lane, since the other models go on. Its card still shows it.
- Caps on extras beside a plan get no lane. That includes Claude's cap while a plan limit is full, when it stops the extras too: the full limit already shows.
- An account whose long limit has not started has a lane with room all week. A pool that has not started has none, as its card already folds it away.
- No lane without a known reset and length, with a full limit that has no reset date, without data, or once the saved reset has passed.

## What a lane shows

| Part | Meaning |
|---|---|
| Blue bar | Room at today's pace |
| Orange line, "Blocked" | The limit is full, or runs out, until its reset |
| Orange tinted bar, "Extra usage" or "Over limit" | Use goes on but is billed |
| Vertical mark | The reset, when it falls inside the 7 days |
| Thinner, paler blue after the mark | After the reset, not projected |

- The run-out is the one `PaceVerdict` gives for that limit: at least 50% used, at least a tenth of the cycle gone and 15 minutes or more before the reset. Below that the lane is blue up to the reset.
- Every limit on the same account or pool that is full right now, whatever its length, is drawn as blocked or paid from now to its reset. Where two overlap, blocked wins. So "has room now" is never wrong, and "Blocked until" names the reset of the last full limit.
- Nothing is used while a limit blocks. A run-out due before the block ends moves to after it, by the time it had left, and is dropped if that passes its own reset.
- The reset mark is the last of the resets the lane shows. Blue before it is room at the pace of the limits that have not reset yet.
- A limit that is a share of a company's pool is never drawn as blocked, as on its card.
- The dashboard's blocked label adds how long: "Blocked 2d 18h". The popover says "Blocked" and "Extra". A label that does not fit is left out, never cut, and a paid stretch without one gets an orange outline.
- A limit that is full now, for too short a time to see at this scale, gets an orange minus in front of its lane.
- Data too old for its card is dimmed in its lane too.

## Popover

- A "Next 7 days" block above the first card, styled as a card. It scrolls with the cards and uses their order.
- Each lane has the provider's logo and a short name: the account's label when the provider has several accounts, the pool's name for a pool, else the provider's name.
- Shown only with two or more lanes. With one, the card already says it all.
- The tooltip gives the whole sentence, such as "Claude Work: extra usage from Mon 8:05 AM to Wed 1:20 AM".

## Dashboard

- On All accounts only, between the number tiles and Limits over time, also with two or more lanes.
- Moving the pointer along the lanes shows a vertical line, and the title becomes the answer: "Tuesday 7:20 PM: 2 at their limit", with the names below. Lanes at their limit at that moment have a dimmed name. With the pointer away, it reads "Next 7 days" with a one-line summary.
- The line can be moved from the keyboard too.
- The 24h, 7d and 30d picker does not change it, since it looks forward.

## VoiceOver

Each lane is one element that reads the tooltip's sentence with days and times spelled out. The bars themselves are hidden from it.

## Hazards

None. It draws data the app already has: no new file read, command, network call, stored value or setting. Account names appear where they already do.

## Done when

- Tests that were seen to fail first cover: picking the limit, pools, a single-model week, a run-out and a full limit, paid use, a company share, a full 5-hour limit, a reset past 7 days, a passed reset, missing data, one lane only, and who is at their limit at a given moment.
- One test checks, for every preview account and pool, that the lane's run-out equals the verdict for the same limit.
- `make test` passes with `XDG_CONFIG_HOME` unset.
- Rendered snapshots show both places in light and dark, with a long account name and with two, six and ten lanes.
- `docs/usage.md`, `docs/design.md` and the README images show it.
- The owner has tried the build by hand before anything is pushed.

## Order

Next up. The rest of the limit split follows, since its row goes on the same cards.

## Calls made in the design, not by the user

- One lane per Antigravity pool, and none for a single-model week.
- The block hides with fewer than two lanes.
- The block scrolls with the cards instead of staying pinned.
- The labels "Extra" and "Over limit".

## Left to the builder

- Splitting the lane model, which is pure and testable, from its two views.
- Swift Charts or plain shapes for the bars.
- Row height and the width of the name column, within the size of the mockup. A name too long for its column ends in an ellipsis.
