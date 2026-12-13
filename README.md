<p align="center"><img src="docs/icon.png" alt="Vitals icon" width="128"></p>

# Vitals

A macOS menu bar app for CPU, memory, Grok, and Antigravity usage. It has no Dock icon and no main window. Click the status item to open the panel, and quit from that panel.

Requires macOS 13 or later. The status item is a SwiftUI `MenuBarExtra` with the `.window` style, and the app is an agent (`LSUIElement`).


## Screenshots

<p align="center">
  <img src="docs/screenshots/screenshot.png" alt="Vitals status item in the menu bar and the open usage panel" width="400">
</p>

The menu bar status item (CPU and memory) and the open panel: CPU with temperature, memory with swap, network, disk free and used of total, battery, and AI usage for Grok and Antigravity.

## Build and run

Open `Vitals.xcodeproj` and run the Vitals scheme, or from the repo root:

```bash
xcodebuild -project Vitals.xcodeproj -scheme Vitals -configuration Debug -destination 'platform=macOS' -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Vitals.app
```

Tests:

```bash
xcodebuild -project Vitals.xcodeproj -scheme Vitals -destination 'platform=macOS' -derivedDataPath build/DerivedData test
```

The Debug build is ad-hoc signed so it can run on the machine that built it. For a copy you hand to someone else, sign it with your Apple Development team in Xcode (Signing & Capabilities).

The built app is an agent, so it shows in the menu bar and not the Dock. Quit with the Quit button in the panel.

Finder, Launchpad, and Applications use the icon in `Vitals/Assets.xcassets/AppIcon.appiconset`. The menu bar status item is still the CPU and memory symbols, not this icon.

A non-interactive check prints CPU, memory, the auth source, usage rows, and Antigravity pools, then exits. It does not print the session token:

```bash
build/DerivedData/Build/Products/Debug/Vitals.app/Contents/MacOS/Vitals --dump
```

The status item is one template image laid out by AppKit: a monochrome `cpu` symbol, the CPU percent, a middle dot, a monochrome `memorychip` symbol, and the memory percent. Inspect that image before installing:

```bash
build/DerivedData/Build/Products/Debug/Vitals.app/Contents/MacOS/Vitals --dump-status-image /tmp/status.png
```

That writes a 4× preview of the `36%` / `68%` label. It does not spell CPU or Mem, and it does not include the chart-bars icon. Network, disk, battery, and AI usage stay in the panel.

## What the panel shows

The panel opens on this Mac. CPU, memory, network, and disk with battery are the first group. Grok and Antigravity usage follow in a shorter **AI usage** section. There is no "Usage" title and no plan badge at the top. The plan name is a caption on the AI section. The footer opens Activity Monitor.

- **CPU**: percent from Mach host CPU ticks, an “All cores” line, and a graph of recent samples scaled from 0 to 100. Refreshed about every 3 seconds while the panel is open, and about every 5 seconds while it is closed. The first percent arrives after the second tick, about a second after launch. Sampling pauses while the Mac is asleep, the displays are asleep, or the session is locked.
- **Memory**: used and total, and a graph of recent used percent on the same scale and cadence. Used memory is active + wired + compressed pages; the total is `ProcessInfo.physicalMemory`.
- **Network**: down and up rates for the primary interface, with a short sparkline of recent samples. Same cadence as CPU. The primary interface name is cached for about 45 seconds.
- **Disk**: used percent of the startup volume. Captions are free space, then used space of the total. It shares one row with battery: equal columns when the Mac has a battery, and the full width of that row when it does not. No graph. Read from `/` about every 30 seconds, and again when the panel opens. The read runs off the main thread and uses the free-space figure Finder shows for that volume. A failed read keeps the last number, or hides the disk side if there has never been one.
- **Battery**: percent and a source caption (`Charging · X W` while charging when watts are known, otherwise `Charging`, `AC power`, or `On battery`). Time to full or time left is a second caption only when the system reports it. Shown beside disk, with no sparkline. Desktops with no battery omit the battery side and leave disk full width. Checked about every 30 seconds and when the power source changes.
- **AI usage**: a collapsible **Grok** row and, when Antigravity is installed on this Mac, a collapsible **Antigravity** row. Both start collapsed, and the panel remembers which ones you expanded. About every 90 seconds while the panel is open, and about every 12 minutes while it is closed. Opening the panel refreshes immediately when the last result is more than a minute old. Plan info is requested at most once an hour. A transport failure backs off, up to 30 minutes.

Legacy Cursor plans (Pro, Pro+, and the other monthly plans) keep separate pools:

- **Grok Build models**: `autoPercentUsed`, reset at `billingCycleEnd`.
- **Other models**: `apiPercentUsed`, when that pool is separate.
- **Grok Bot**, with its reset.

These are the children of the **Grok** row, in that order, and the hint beside **Grok** counts them, for example `3 pools`. Collapsed, the row shows the pool with the highest percent, with its bar and a reset line that names the pool, for example `Grok Build models · resets Dec 14, 2026 · in 3 days`. Each percent is green below 75%, orange from 75%, and red from 90%. Expanded, each child shows its percent, a thin bar, and its own reset.

The X Subscription shares one weekly Cursor-model pool across Cursor and Grok Bot. On that plan the **Grok** row holds a single **Included AI usage** row, plus **Other models** only when that pool is actually separate. The same percentage is not drawn twice. A weekly plan whose monthly pools are both sitting at 0 while the week is partly spent does not show a fake 0% Other models row.

`totalPercentUsed` is the included figure only when the two pools are not reported. `plan.used` / `plan.limit` is a different denominator and is not shown next to the pool percentages.

## Authentication

No token is committed, logged, or copied into the repo. The app has no token field and stores nothing in its own Keychain.

The app reads `cursorAuth/accessToken` from Cursor's local `state.vscdb` on each refresh and builds a `WorkosCursorSessionToken` cookie from the JWT `sub` and the token. The token stays in memory for that request. The database is read again on the next refresh, so a rotated token is picked up.

Current Cursor builds seal that row when `cursor.storage.authTokenEncryptionAtRest` is on. The cell is `cursor-safe-storage:v1:` plus the base64 of an Electron `safeStorage` ciphertext (`v10` or `v11`, AES-128-CBC). The password is the login Keychain item Cursor already created: service `Cursor Safe Storage`, account `Cursor Key` (older Electron builds used the account `Cursor`). The app derives the AES key from those bytes and decrypts the row. macOS asks the first time the panel is open. Choose Allow, or Always Allow so later launches stay quiet. A denial stays quiet until Refresh or the next time the panel opens. Background polling does not raise the dialog. The derived key stays in memory for this launch. The JWT is read from the database on each refresh.

A plaintext JWT from an older Cursor install is still accepted and does not read that Keychain item. The same `Cursor Safe Storage` item is used for every database above.

Databases, first match that has a usable token:

- `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`
- `~/Library/Application Support/Cursor - Insiders/User/globalStorage/state.vscdb`
- `~/Library/Application Support/Cursor Nightly/User/globalStorage/state.vscdb`

The database is opened read-only. The only row read is `cursorAuth/accessToken`.

If Cursor is signed out, the session is expired, the Keychain prompt is denied, or the sealed blob does not open, the panel says so and leaves the percentages blank. Nothing is filled in as a guess. This build does not read the browser cookie database. Opening Cursor schedules the same usage refresh as the panel. It does not rewrite a sealed token as plaintext. The usage dashboard remains available at [cursor.com/dashboard/usage](https://cursor.com/dashboard/usage).

The app is not sandboxed, because a sandboxed app cannot read Cursor's Application Support database.

The app was called MenuBarUsage before it was renamed to Vitals. The bundle identifier is still `com.jxzheng.menubar-usage`, so the Keychain Always Allow choice for `Cursor Safe Storage` and the panel settings carry over without a new prompt.

## Usage requests

These are the dashboard calls the Cursor site already makes. They are undocumented and can change.

- `GET https://cursor.com/api/usage-summary` with the `WorkosCursorSessionToken` cookie. `billingCycleEnd` is the reset. Pool percentages are `autoPercentUsed`, `apiPercentUsed`, and `totalPercentUsed`.
- `POST https://cursor.com/api/dashboard/get-plan-info` to see whether included usage is weekly. This is sent at launch and then at most once an hour.
- `POST https://cursor.com/api/dashboard/get-current-period-usage` for the weekly included percent when the plan says the pool is weekly.
- `POST https://cursor.com/api/dashboard/get-sand-usage-status` for Grok Bot's own allowance. The row is omitted when the account has no included Bot allowance.

Redirects are not followed, so the session cookie is not sent on to another host.

The footer labels the session source `Grok Build`, because the token comes from Cursor's `state.vscdb`.

## Antigravity usage

The **Antigravity** row reads quota from the language server that Antigravity runs on this Mac first. When Antigravity is closed it falls back to Google's Cloud Code API, then to the last good reading on disk (see below). On each AI usage refresh the app reads `~/.gemini/antigravity/daemon/hub_*.json`, picks the newest hub file whose process is still alive, and takes its `httpPort` and CSRF token. It then sends:

```
POST http://127.0.0.1:<httpPort>/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary
Content-Type: application/json
Connect-Protocol-Version: 1
X-Codeium-Csrf-Token: <token from the hub file>
```

with the body `{}`. The port must be between 1 and 65535. The request goes only to `127.0.0.1`, does not use a proxy, does not follow redirects, and times out after 5 seconds. It runs off the main thread and alongside the Grok request, so a closed or slow Antigravity does not hold up Grok. The CSRF token is used only for this request. It is not stored or printed.

The response has two groups, shown as **Gemini models** and **Claude & GPT models**, and each group has a 5-hour bucket and a weekly bucket. The percent used is `(1 - remainingFraction) * 100`, kept between 0 and 100. A bucket that has a `resetTime` but no `remainingFraction` counts as 100% used. A bucket with neither shows `—`.

- Collapsed, the row shows the highest percent across all four limits, with a bar and a line naming that limit, for example `Gemini 5-hour limit · resets in 3 hr 20 min`.
- Expanded, a legend marks the `5-hour limit` and the `Weekly limit`. Each pool then shows `<5h%> 5h · <wk%> wk`, a 6 pt bar for the 5-hour limit, a 3 pt bar for the weekly limit, and one reset line, for example `5-hour resets in 3 hr 20 min · weekly Dec 15`. A missing reset time leaves its part out, with no stray `·`. A pool with no reset times reads `Unused`.

If Antigravity is installed but no reading is available from the language server, the direct API, or the disk cache, the row shows `—` and `Antigravity not running` (or `Antigravity usage didn't load.` when the language server answered without usage). If `~/.gemini/antigravity` does not exist, the row is hidden and nothing else is tried. Antigravity still appears when the Grok session needs sign-in.

### When Antigravity is closed

1. **Direct API.** The app reads the OAuth token Antigravity already saved in the login Keychain (service `gemini`, account `antigravity`) with a read-only `/usr/bin/security find-generic-password` call. That is the tool Antigravity stored it with, so no Keychain dialog appears. It then calls Antigravity's AI Code quota RPC over HTTPS gRPC (`https://aicode.googleapis.com/google.gca.aicode.v1alpha.PredictionService/FetchQuotaStatus`, empty request). That response includes both the **Gemini Models** and **Claude and GPT models** groups with their 5-hour and weekly buckets, matching what the language server shows while Antigravity is open. If the access token has expired, the app refreshes it with Google and keeps the new token only in its own memory. It never writes to Antigravity's Keychain item. The refresh uses Antigravity's desktop OAuth client, and the app reads that client's secret from Antigravity's installed `language_server` binary at runtime. Nothing is hard-coded or stored on disk. A successful Keychain read is reused for 10 minutes. A failed or denied read backs off from 1 minute up to 30 minutes, so it never spins or prompts.
2. **Disk cache.** Every good reading from the language server or the API is saved to `~/Library/Application Support/Vitals/antigravity-quota.json` (mode 0600, under 64 KB, quota numbers and reset times only, never a token). It is written only when the numbers change. Builds from before the rename to Vitals kept this file in `~/Library/Application Support/MenuBarUsage/`; on first launch Vitals moves it to the new folder once, keeping mode 0600, and never overwrites a newer Vitals copy. If both sources fail, the row shows the cached pools with `Antigravity offline · as of <time>`. Any 5-hour or weekly window whose reset time has passed is dropped, and a snapshot older than 8 days is ignored.

`--dump` adds an `antigravity` object with `state` (`ok`, `cached` with an `asOf` time, `not-running`, or `unavailable`) and, for each pool, the 5-hour and weekly percents and reset times. It leaves the object out when Antigravity is not installed.

## License

MIT. See [LICENSE](LICENSE).
