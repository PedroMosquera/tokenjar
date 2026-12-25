# Tokenjar, for coding agents

Tokenjar is a macOS menu bar app that shows how much of each AI plan's usage limit is left. It is Swift 6.2 or later, built with the Command Line Tools: no Xcode, no package dependencies.

- [docs/design.md](docs/design.md) is the design of record. A change that alters one of its rules updates it in the same commit.
- [docs/privacy.md](docs/privacy.md) lists exactly what the app reads, runs, contacts and writes. Keep it exact.
- [docs/development.md](docs/development.md) has every make target and developer flag, and the release steps.

## Check a change

Do these in order and say which ones you ran.

1. **Tests.** Run `make check-fast`. It takes about a minute, or two to three on a first build. It passes when it exits 0; the log then has two `Test run with ... passed` lines, and ends with `all get.sh checks passed`. Run it instead of `make test`: with `XDG_CONFIG_HOME` set, `make test` writes into the real config folder.
2. **A test that can fail.** For a behaviour change, add or name the test that covers it. Break the code it covers, see that test fail on its assertion, then restore the code.
3. **The screen**, when the change can be seen. Render it from the built-in preview data and open the images:

   ```sh
   out=$(mktemp -d)
   make build && .build/debug/Tokenjar --render-windows "$out" --only popover-light --only popover-dark
   ```

   `--only` takes the start of a screen's name, such as `popover-limit-hit`, `dashboard-all-default` or `settings-account-claude-work`. Without it, every screen is drawn. Nothing appears on the display.

   The preview never changes with the date or the Mac. An untouched `popover-light.png` is headed "Claude · Work: 5-hour at 88%", and its Claude Personal card reads 42%, 63% and 12%. Look for cut-off text, wrong numbers and unreadable colours, in light and in dark.
4. **Clean up.** Delete `$out`. `git status --short` should list only the files you meant to change.

## Use made-up data only

Ask before running anything that touches real accounts or history:

- `--probe` and `--capture` run the real provider CLI and can spend tokens.
- `--scan` and `--render-windows --real-data` read this Mac's own history. Never commit or share their output.
- `make run` and `make install` start the app on the real accounts. `make install` also replaces the installed copy.

Test fixtures are hand-written or redacted. See [Tests/TokenjarCoreTests/Fixtures/README.md](Tests/TokenjarCoreTests/Fixtures/README.md).

## Rules the app is built on

The [hard rules](docs/design.md#hard-rules) are the reason the app exists, and tests pin them. If one of those tests fails, the change is wrong. Do not loosen the test.

- Never touch the Keychain, and never store or refresh a login token.
- No new network request, command or file read without the owner's agreement, and the same change in `docs/privacy.md`.
- Never send anything that spends credits, starts a model turn or changes an account.

## Leave to the owner

- `VERSION`, tags, GitHub releases and the Homebrew formula.
- Merging.

Changes to the `app`, `release` or `install` targets, `Scripts/install.sh`, `Scripts/bundle.sh` or `Scripts/get.sh` reach people who already have the app. Say so in the pull request, and read [Releasing](docs/development.md#releasing) first.
