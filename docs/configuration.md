# Configuration

Tokenjar reads `~/.config/tokenjar/config.json` (`$XDG_CONFIG_HOME/tokenjar/config.json` when that variable is set in the app's own environment). It holds no secrets, only references to where API keys live. Settings saves every change to it. You can also edit it by hand; the app picks the change up within 30 seconds, or right away when you click Reload in Settings > General.

## Example

```json
{
  "refreshMinutes": 10,
  "accounts": [
    { "id": "claude", "provider": "claude", "label": "Personal" },
    { "id": "claude-work", "provider": "claude", "label": "Work", "profileDir": "~/.claude-work" },
    { "id": "codex", "provider": "codex", "label": "ChatGPT" },
    { "id": "opencode-go", "provider": "opencode-go", "label": "Go",
      "credential": { "file": { "path": "~/.local/share/opencode/auth.json", "key": "opencode-go" } } }
  ]
}
```

## Fields

`provider` is one of `claude`, `codex`, `opencode-go`, `opencode-zen`, `antigravity`, `copilot`, `higgsfield`, `devin`, `cursor` (Grok Build, formerly Cursor), `kimi`. `profileDir` is `CLAUDE_CONFIG_DIR` for Claude, `CODEX_HOME` for Codex, `GH_CONFIG_DIR` for GitHub Copilot (a second GitHub login needs its own gh folder), `KIMI_CODE_HOME` for Kimi Code, and opencode's data folder for OpenCode. Other account fields: `enabled`, `showInMenuBar`, `refreshMinutes`, `alertThresholds`, `dashboardURL`, `dailyBudget`, `monthlyBudget`. `monthlyBudget` is what a Claude login billed per use (an API key, a gateway or a cloud provider) may spend per calendar month in US dollars, such as `200`; it draws as that account's spend limit against this month's spend estimated from local logs. `dailyBudget` turns on the Today bar of an account billed per use: `{}` uses the recommended amount, `{"amount": 100}` a fixed one in the account's currency, and leaving it out turns it off. Top-level fields: `refreshMinutes`, `menuBar` (`mode`, `icon`, `warnAt`, `criticalAt`, `showResetCountdownWhenFull`, `spendDisplay`), `alerts`, `cliPaths`, `launchAtLogin`, `paceDays`, `accountOrder`, `removedProviders`. `removedProviders` lists the providers whose last account you removed in Settings, so launch-time discovery does not add them back. `menuBar.spendDisplay` is `percent` (the default) or `amount`, what the menu bar shows for an account billed per use. `accountOrder` orders the popover's cards: `manual` (the default, the order of `accounts`), `byProvider` or `tightestFirst`. For either, a value this build does not know reads as the default. Every window alerts at the account's `alertThresholds`, else `alerts.thresholds`. Earlier builds also accepted `hotkey`, `alerts.shortThresholds`, and an account's `shortAlertThresholds` and `creditAllowance`, none of which had an effect; this build does not read them, and a save keeps them in the file like any other key it does not read. `paceDays` has no Settings control, and pace does not use it yet: the popover, alerts and `--status` all count every day. Set to `workingDays`, it only spreads a recommended daily budget over the working days left. Every field but `id` and `provider` has a default; [design.md](design.md#config-and-sync) has the full list. Check provider status pages, in Settings > General, is not a config field: it is kept in each Mac's own preferences, so turning it on on one Mac never turns it on for another that shares the file.

Never rename an account `id` once it has data: it is the key for history and alerts. Each account needs its own `id`: a config.json in which two accounts share one does not load, and the app says which id until one of them is renamed.

## Where Tokenjar looks for CLIs

Tokenjar does not use your shell `PATH`. It looks in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.opencode/bin`, `~/.bun/bin`, `~/.npm-global/bin`, `~/.volta/bin` and `/usr/bin`, and the account's Settings page says where it looked. Anywhere else, set the full path in config: `"cliPaths": { "claude": "/path/to/claude" }`. A `cliPaths` entry is used when that path is an executable on this Mac. Otherwise, as with a path set on another Mac that shares `config.json`, the folders above are searched as if it were not set.

## Model prices

Costs are API-equivalent estimates from the prices in `Resources/pricing.json`, which records a source URL and date for each model. To change a price, or to price a model the bundled file does not know, put a `pricing.json` next to `config.json`. Each model there replaces the bundled entry with the same id, so copy `webSearchPer1k` into it if you want that model's web searches priced too. [design.md](design.md#pricing) describes the format and how model ids are matched.

## Plan prices

The dashboard's Plan value tile compares this month's API-equivalent spend with the monthly list price of the account's plan. The same `pricing.json` sets those prices under `plans`, keyed by provider and then by the plan name the plan pill shows. Each plan there replaces the bundled entry of the same name, and a file may hold only `plans`:

```json
{
  "plans": {
    "claude": { "Pro": { "monthlyUSD": 17 } },
    "codex": { "Pro": { "monthlyUSD": 200 } }
  }
}
```

The bundled prices are US prices for monthly billing, read from each provider's own pricing page on the date recorded with them. A plan billed yearly, priced in another region or with a discount costs a different amount, so set your own. The bundle leaves out a plan name that stands for more than one price, such as Codex's Pro, which covers every Pro tier, and plans with no list price, such as Enterprise. Add those yourself to see the tile for them.

## Several Macs

`config.json` holds no secrets, so it can live in a dotfiles repo and be shared by every Mac.

1. In the dotfiles repo, add a `tokenjar` stow package holding `.config/tokenjar/config.json`.
2. Stow it with `--no-folding`, so `~/.config/tokenjar` stays a real folder and only `config.json` is a link. Without it, stow can link the whole folder, and `config.local.json` would end up in the repo.

```sh
stow --dir=<dotfiles repo> --target="$HOME" --restow --no-folding tokenjar
```

Stow before Tokenjar's first launch on a new Mac. If Tokenjar already wrote a `config.json`, move it into the repo (or out of the way) first, because stow will not replace a real file. Settings saves through the link, so the link survives every save. If the link dangles for a moment, during a branch switch in the repo for example, Tokenjar keeps its current settings and saves nothing until the file is back.

### Values for one Mac

Machine-only values go in `~/.config/tokenjar/config.local.json`, next to the link. It is not stowed, Tokenjar never writes it, and it wins on merge: objects merge key by key, and `accounts` merge by `id`, field by field.

The default `~/.claude` (or `~/.codex`) may hold a different login on each Mac, say a personal account on one and a work account on the other. Keep one account for it in the shared file and give it another label on one Mac with a `config.local.json` like this:

```json
{
  "accounts": [
    { "id": "claude", "label": "Work" }
  ]
}
```

The plan pill comes from the login itself, so each Mac shows the plan it is signed in to.

A local entry whose `id` is not in `config.json` adds an account that exists only on that Mac, and it needs `provider` too. It is listed after the shared accounts and never copied into `config.json`, so edit it in `config.local.json`: a change made in Settings lasts only until the next reload.

### Accounts missing on a Mac

An account is hidden on a Mac that lacks what it reads, and Settings lists it there as "Not on this Mac". That covers Claude, Codex, GitHub Copilot, Higgsfield and Kimi Code accounts whose profile folder is missing (for Copilot, gh's config folder, `~/.config/gh` by default; for Higgsfield, its CLI's `~/.config/higgsfield`; for Kimi Code, `~/.kimi-code` by default), OpenCode Go accounts whose credential file (else opencode's default `auth.json`) is missing, and OpenCode Zen accounts without an `opencode.db`. One shared file can therefore list a second profile folder that exists on only one of your Macs. Antigravity, Devin and Grok Build have no file to check. To turn one of those off on a single Mac, set `"enabled": false` in that Mac's `config.local.json`.

### What Settings saves

Settings writes only `config.json`. Editing a field that `config.local.json` overrides changes the shared value for your other Macs, while this Mac keeps its local one, so change such a field in `config.local.json` by hand.

Settings keeps keys it does not know when it saves, so a setting a newer build added survives an edit on a Mac that has not updated yet. Builds from before that rule drop such keys, so update every Mac that shares the file together.

### What stays on each Mac

History and alert state are never synced. `tokenjar.sqlite` (usage history and limit samples), `alert-state.json` and `probe-latch.json` live in `~/Library/Application Support/Tokenjar/`. The same account `id` on two Macs keeps two separate histories, which is what lets one id stand for a different login on each. Launch at login is set per Mac as well.
