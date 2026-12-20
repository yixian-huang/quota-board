# Quota Board

[中文](README.md)

A macOS menu-bar app for remaining quota. It reads the Claude, Codex, Cursor, and Grok logins already on this machine, plus a running Antigravity app, and Codex accounts on `sub2api`, `new-api`, and CPA. The panel is one dark screen: each card shows the tightest window, when it resets, and the next billing day.

The quota endpoints are the ones those clients already use. The fields are not a stable public API. A failed read keeps the last successful result on the card. When a whole gateway cannot be read, its accounts also keep their last reading. The last reading is saved to `~/Library/Caches/QuotaBoard/last-reading.json`; the app shows it at launch and replaces it after the first refresh. A file older than 7 days is ignored.

## Run

macOS 14 and Swift 6. `swift run` has to disable the sandbox, or it cannot read the logins in your home directory. The built binary itself has no App Sandbox.

```sh
swift test --disable-sandbox
swift run --disable-sandbox QuotaBoard --self-test
swift run --disable-sandbox QuotaBoard --dump
swift build --disable-sandbox
"$(swift build --disable-sandbox --show-bin-path)/QuotaBoard"
```

The panel uses SwiftUI. A Command Line Tools `swift` fails with a missing `SwiftUIMacros` plugin. Point the developer directory at Xcode, then run the commands above:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export PATH="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
```

`swift test` runs the full suite: parsing, de-duplication, sorting, meters, remaining value, reset-feed documents, refresh timing and the cache. It does not use the network. `--self-test` checks only the built program: icons are found, a reading parses, the cache encodes, and local snapshots round-trip. The packaging script runs it inside the app. Neither opens the menu bar. `--dump` prints one reading in the terminal. The last command leaves the app in the menu bar.

### Read from local tools

While the menu-bar app is running, `QuotaBoard --snapshot` prints one JSON line with the visible cards held in memory. It makes no upstream, Keychain or cache requests. If the app is offline, the read times out or the reply is invalid, the command exits with status 1 and empty stdout. A Unix socket in the user's private temporary directory checks the user ID on both ends.

`version` is 1. The optional `asOf` is the time the last refresh finished. When `refreshing` is true, some cards may already have updated. Each entry in `cards` includes `provider`, a random `sessionID` stable for this app session, `stale`, `failed` and `windows`. Check those flags before dispatching work. Each window includes `kind`, `usedPercent`, `remainingPercent` and an optional `resetsAt`. Dates use ISO 8601. Account names, email addresses, raw IDs, diagnostic text, billing data and credentials are omitted.

Why a reading failed goes to the unified log: the request's method, host, path and status, and which card failed and why. The log hides details such as response bodies by default. With `--verbose` the same diagnostics, details included, also go to stderr, for example `swift run --disable-sandbox QuotaBoard --dump --verbose`. While the app runs in the background, watch them with:

```sh
log stream --level info --predicate 'subsystem == "io.github.yixian-huang.quota-board"'
```

The menu bar still shows the window that expires soonest and its remaining percent, and it follows the system appearance. The panel is a warm plate around one dark screen. Meter bars light by what remains; a full bar is unused. 70% used turns amber and 90% turns red. The app reads quota every 5 minutes, or about ten seconds after a window resets if that comes first. Waking from sleep or getting the network back triggers one more read. Refresh in the panel reads again immediately. After Claude rate-limits a login refresh, the app waits 5 minutes before trying again, doubling the wait on each further limit up to an hour. The app has no Dock icon.

The screen has two pages. Quota can switch between a list and a chart. A list card is the name, the meters, a note, then the billing day. Windows that reset at the same moment share one countdown. The chart lines the accounts up as a meter bridge, with a log-scaled reset timeline underneath. The timeline stays hidden when nothing resets in the future. Reset notices are a placeholder and do not call a feed. Panel appearance can follow the system, or stay light or dark. That choice changes only the panel. When the app runs as `QuotaBoard.app`, the appearance menu also has Open at Login (shown as 登录时打开). The first time, macOS may ask you to approve it in System Settings › General › Login Items.

## Local logins

- Claude: `~/.claude/.credentials.json`, and the Keychain item `Claude Code-credentials`. When the login expires, the app exchanges the existing refresh token and writes the new login back after a successful refresh.
- Codex: `$CODEX_HOME/auth.json`, or `~/.codex/auth.json`. The local reader uses that one file.
- Cursor: `cursorAuth/accessToken` and `cursorAuth/stripeMembershipType` in `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`.
- Grok: `$GROK_HOME/auth.json`, or `~/.grok/auth.json`. When the login expires, open `grok` once and let it refresh the login.
- Antigravity: prefers the running Antigravity.app `language_server` (`RetrieveUserQuotaSummary`). Quota is unavailable while the app is closed.

## Gateways

Configuration lives in `~/.quota-board/upstreams.json`. The sample in the repo is `upstreams.example.json`. `QUOTA_BOARD_UPSTREAMS` can point at another file.

`baseURL` is the site root. It can include a path prefix but must omit the query and fragment. `kind` is `sub2api`, `new-api`, or `cpa`. `new-api` requires `userID`. The Keychain service defaults to `quota-board`. Set `keychainService` to use another one.

Admin credentials go in the Keychain, not in the config file. These commands prompt for the password:

```sh
security add-generic-password -U -s quota-board -a sub2api -w
security add-generic-password -U -s quota-board -a new-api -w
security add-generic-password -U -s quota-board -a cpa -w
```

sub2api uses an admin API key in the `x-api-key` header. An admin JWT still in the Keychain is sent as `Authorization: Bearer`. The app sends only one of the two. new-api uses an admin access token, and CPA a management key. The app requests the account list and usage only.

Each refresh requests up to 20 pages of 100 entries per sub2api or new-api gateway. If a page repeats, a later request fails, or more entries remain at the limit, the board shows available readings and marks cached readings for missing accounts as stale.

One subscription that shows up both locally and on these gateways becomes one card. A local login or a new-api reading wins over sub2api, then CPA.

## Local settings

Billing days, and Codex card names, hidden accounts, and sort order, live in `~/.quota-board/`.

In `billing.json` the key is the account id and the value is `yyyy-MM-dd`. Automatic billing days come from Cursor `billingCycleEnd`, Grok `billingPeriodEnd`, and the Codex subscription end. Claude has none. The card menu can change a day. A manual day wins; clearing it restores the automatic day.

`accounts.json` stores Codex `hidden`, `names`, and `sort`. `sort` is `expiry` or `name`. A missing value sorts by expiry. A name can be at most 32 characters. A removed account stays hidden after refresh. Restore it from “已隐藏” at the bottom of the list. The chart only says how many are hidden. Claude, Cursor, and Grok card menus contain only the billing day.

Remaining value uses built-in monthly USD list prices, checked around 2026-10-29. The prices exclude tax and ignore annual discounts. A card shows a value only when its plan matches. The total at the top of the screen appears only when at least one card has a price. Value is the monthly price times the tightest window's remaining share, shown as a whole unit.

| Platform | Plan | Per month |
| --- | --- | --- |
| Claude | Pro / Max 5x / Max 20x | $20 / $100 / $200 |
| Codex | Go / Plus / Pro 100 / Pro 200 / Pro 500 | $8 / $20 / $100 / $200 / $500 |
| Cursor and Grok | Plus / Premium / Super / Ultra | $8 / $30 / $100 / $200 |
| Legacy Cursor | Pro / Pro+ | $20 / $60 |
| Legacy Grok | SuperGrok | $30 |
| Antigravity | Plus / Pro / Ultra 5x / Ultra 20x | $5 / $20 / $100 / $200 |

A Claude card that only says Max has no price, because Max 5x and Max 20x differ. An Antigravity card that only says Ultra is the same. Team, Enterprise, and per-seat team plans also have no single monthly price. Free is $0.

`fees.json` can replace a built-in price. The sample is `fees.example.json`. It marks the local Claude account as Max 20x at $200. An `accounts` key is the same account id as in `billing.json`, and it wins over the plan price. A `plans` key is the plan name trimmed, lowercased, with spaces replaced by `-` and `+` replaced by `-plus`. That override applies to every platform. A number is US dollars. An object is `{"amount": 200, "currency": "USD"}`.

The reset-notices page is a placeholder. The panel does not request a feed. Quota Board does not read x.com.

## Releases

Pushes to `main` and pull requests make GitHub Actions run `swift test` and `--self-test`. Pushing a `v*` tag runs the tests, then `scripts/package-app.sh`, which builds a universal `QuotaBoard.app`, runs the self-test inside it, and publishes `QuotaBoard-macos.zip` on [Releases](https://github.com/yixian-huang/quota-board/releases). Run the same script locally to get the app in `dist/`.

Unzip and move `QuotaBoard.app` to Applications. The app is ad-hoc signed and not notarized, so macOS blocks a browser download. Run `xattr -d com.apple.quarantine /Applications/QuotaBoard.app`, then open it again.

## License

[MIT](LICENSE)
