# Tokenjar, for coding agents

Tokenjar is a macOS menu bar app that shows how much of each AI plan's usage limit is left. It is Swift 6.2 or later, built with the Command Line Tools: no Xcode, no package dependencies.

- [docs/design.md](docs/design.md) is the design of record. A change that alters one of its rules updates it in the same commit.
- [docs/privacy.md](docs/privacy.md) lists exactly what the app reads, runs, contacts and writes. Keep it exact.
- [docs/development.md](docs/development.md) has every make target and developer flag, and the release steps.

## Check a change

Do these in order and say which ones you ran. The build, the tests and the renders do not work inside an agent's sandbox: ask for approval to run them outside it. `this SDK is not supported by the compiler` and a render that hangs are signs of the sandbox, not of your change.

1. **Tests.** Run `make check-fast`. It takes about a minute, or two to three on a first build. It passes when it exits 0; the log then has two `Test run with ... passed` lines, and ends with `all get.sh checks passed`. It never touches the real config.
2. **A test that can fail.** For a behaviour change, add or name the test that covers it. Break the code it covers, see that test fail on its assertion, then restore the code.
3. **The screen**, when the change can be seen. Render it from the built-in preview data and open the images:

   ```sh
   make build && .build/debug/Tokenjar --render-windows .build/preview --only popover
   ```

   This draws every popover screen in about a minute and prints the path of each image. If it prints nothing, it drew nothing, even though it exits 0. `--only` takes the start of a screen's name without `-light` or `-dark`, such as `popover-limit-hit`, `dashboard-all-default` or `settings-account-claude-work`. Without `--only` it draws all of them, which takes over four minutes. Nothing appears on the display.

   The preview data never changes with the date or the Mac; only the window backgrounds follow the macOS version. An untouched `popover-light.png` is headed "Claude · Work: 5-hour at 88%", and its Claude Personal card reads 42%, 63% and 12%. Look for cut-off text, wrong numbers and unreadable colours, in light and in dark.
4. **Clean up.** Delete `.build/preview`. `git status --short` should list only the files you meant to change.

## Use made-up data only

Ask before running anything that touches real accounts or history:

- `.build/debug/Tokenjar` with no flag, with `--help` or with a mistyped flag starts the full app on the real accounts. `--status` prints the owner's last numbers.
- `--probe` and `--capture` run the real provider CLI and can spend tokens.
- `--scan` and `--render-windows --real-data` read this Mac's own history. Never commit or share their output.
- `make run` and `make install` start the app on the real accounts. `make install` also replaces the installed copy.

Test fixtures are hand-written or redacted. See [Tests/TokenjarCoreTests/Fixtures/README.md](Tests/TokenjarCoreTests/Fixtures/README.md).

## Rules the app is built on

The [hard rules](docs/design.md#hard-rules) are the reason the app exists, and tests pin them. If one of those tests fails, the change is wrong. Do not loosen the test.

- Never touch the Keychain, never store or refresh a login token, and never ask anyone for a key.
- Never store, log or show prompts, outputs, emails or account ids. History scanners read only numbers, model ids, timestamps, the folder name and the ids that stop double counting.
- No new network request, command or file read without the owner's agreement, and the same change in `docs/privacy.md`.
- Never send anything that spends credits, starts a model turn or changes an account.

## Leave to the owner

- `VERSION`, tags, GitHub releases and the Homebrew formula.
- Merging.

A change to `Scripts/get.sh` is live for every new curl install as soon as it is on `main`. Changes to the `app`, `release` or `install` targets, `Scripts/install.sh` or `Scripts/bundle.sh` reach people at the next release. For any of them, read [Releasing](docs/development.md#releasing) first and say so in the pull request.
