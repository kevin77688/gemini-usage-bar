# GeminiUsageBar — Design

A macOS menu bar app (Swift, AppKit + SwiftUI, macOS 14+) that shows your **Gemini usage limits**
the way ClaudeUsageBar shows Claude's: the rolling **5-hour** window and the **weekly** limit of the
Gemini app, per-model-group **Antigravity** quotas (the equivalent of Claude's per-model weekly
limits), and **Google service status** for Gemini — with notifications, pace markers and a hotkey.

Unofficial; uses the same private endpoints gemini.google.com uses for its own Usage page.

---

## 1. Data sources (verified live, 2026-12-02)

### 1.1 Gemini app — `gemini.google.com/usage`

Since May 2026 the Gemini app meters compute-based usage on a rolling 5-hour window under a weekly
cap. The Usage page ("Usage limits", Settings → Usage limits) shows **Current usage** (5-hour, e.g.
"0% used · Resets at 6:02 PM"), **Weekly limit** ("1% used · Resets Dec 8 at 11:02 AM"), a plan badge
("PRO") and **Extra usage** (use AI credits after hitting limits: On/Off).

**Request** — cookie-authenticated GET, no XSRF token or extra headers required:

```
GET https://gemini.google.com/u/<n>/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery
    ?query_signature=<percent-encoded signature>
    &variables=<percent-encoded JSON>
Cookie: <google.com session cookies>
Accept: application/json
Referer: https://gemini.google.com/
User-Agent: <UA of the browser the cookies came from>
```

| Query | signature | variables |
|---|---|---|
| current (web build 20261201.10) | `2/kQMkcXOADdujzEdpmM+sSd9GyTeqxydhOIheQmmrcaQ=` | `{"includeUsageLimits":true,"g1Request":{"entrypoints":[…3 entrypoints…]},"workspaceRequest":{…}}` |
| legacy (CodexBar) | `2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g=` | `{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}` |

Exact strings live in `GeminiQuery.current` / `GeminiQuery.legacy`.

**Response** — JSON array (optionally prefixed with `)]}'`). Element with `"path": []` is the main
result; further elements are `__defer__` chunks (ignore). Fields used:

```
data.viewer.rpcs.getUsageInfo.subscriptionTier          "TIER1" (= Pro, verified), "TIER2" (= Ultra)
data.viewer.rpcs.getUsageInfo.pools[].poolType          "GXU_FIVE_HOURLY" | "GXU_WEEKLY"
data.viewer.rpcs.getUsageInfo.pools[].percentageUsed    fraction 0…1 (0.00864372 → page shows "1%")
data.viewer.rpcs.getUsageInfo.pools[].gxu.windowRefreshesAt   ISO-8601 with 6 fractional digits
data.viewer.rpcs.getUsageInfo.useOverageAiCredits       Extra usage on/off
data.viewer.if_extra_usage_enabled.rpcs.getUsageInfo.pools[]  {poolType, remainingCredits:"2400"}
                                                        (legacy query: {pool:"gxu", remainingCredits} in the same order as the main pools)
data.viewer.status.accountAttributes                    isDasherAccount / isTier1ConsumerAccount / isTier2ConsumerAccount / isTierNeonConsumerAccount (current query only)
data.viewer.status.featureGates.canSeeUsageLimits       (current query only)
```

**Outcomes**

| Observation | Meaning | Action |
|---|---|---|
| 200 JSON, usage present | OK | parse |
| 200 JSON, `getUsageInfo: null` + errors code 7 (`PERMISSION_DENIED`) / 16 (`UNAUTHENTICATED`) on that path, or `viewer: null` | not signed in / cookies expired | `UsageError.signedOut` (do **not** try other queries) |
| 404 with Google's HTML error page | signature retired | try next query |
| 200 HTML / redirect to accounts.google.com | cookies rejected | `signedOut` |
| 401/403 | cookies rejected | `signedOut` |
| 429 | rate limited | `rateLimited` |
| 5xx | Google unavailable | `http(code)` |
| JSON without `data.viewer` | schema drift | try next query, then HTML fallback |

**HTML fallback** — `GET https://gemini.google.com/u/<n>/usage` (≈950 KB) contains the same
GraphQL result server-rendered:

```html
<script type="application/json" data-bg3-relay-preload nonce="…">{"events":[{"id":"usage:0","kind":"chunk","chunk":"[{\"data\":{\"viewer\":{…}}}]"}]}</script>
```

Parse the script body as JSON, take each `events[].chunk` string, parse it as the GraphQL array, and
reuse the GraphQL parser. The page also exposes the account email as `"oPEP7c":"<email>"` inside
`WIZ_global_data` (used only for display in the popover).

**Multi-login** — `/u/<n>/` selects the Google account index. A non-existent index redirects.

### 1.2 Antigravity — `agy` CLI

The Antigravity CLI (`~/.gemini/bin/agy`, v1.5.6 here) prints quotas without running a model turn
(`num_turns: 0`, ~3 s):

```
AGY_CLI_DISABLE_AUTO_UPDATE=true agy -p /usage --output-format json --print-timeout 30s
```

`command.data.groups[]` → `{name, description:"Models within this group: A, B", buckets:[{id, name,
window:"weekly"|"5h", remaining_fraction, reset_time}]}`. Groups seen: **Gemini Models**
(`gemini-weekly`, `gemini-5h`) and **Claude and GPT models** (`3p-weekly`, `3p-5h`).
`used = 1 - remaining_fraction`. `reset_time` = `1970-01-01T00:00:00Z` means the window hasn't
started (show "Not started", no countdown). Fallback: tab-separated `response` text
(`group \t name \t 73% \t reset`). The 73% there is *remaining*.

### 1.3 Status — Google's public dashboards

| Feed | URL | Products (id) |
|---|---|---|
| Workspace | `https://www.google.com/appsstatus/dashboard/incidents.json` | Gemini app `npdyhgECDJ6tB66MxXyo`, Gemini Notebook `sqTm5ZmzCmb66kvyzcNS` |
| Cloud | `https://status.cloud.google.com/incidents.json` | Vertex Gemini API `Z0FZJAMvEB4j3NbCJs6B`, Gemini Code Assist `deUeOEPYanfJ9w8cpyBJ`, Gemini Enterprise `cxUh24jPxEXgyRlaVhuk`, Vertex Veo API `p5rCvyraXdeC6HFE8XJJ`, Vertex Imagen API `zeBmbgdSyHGTvPAiXwVS` |

Same schema for both: `[{id, number, begin, end, created, modified, external_desc, severity
("low"|"medium"|"high"), status_impact, uri ("incidents/<id>"), affected_products:[{id,title}],
currently_affected_products?, most_recent_update:{when,status,text}, updates:[…]}]`. Active =
`end == null`. Severity from `most_recent_update.status` (AVAILABLE / SERVICE_INFORMATION /
SERVICE_DISRUPTION / SERVICE_OUTAGE / …MAINTENANCE), else `status_impact`, else `severity`.
Incident link = feed dashboard URL + `uri`. Feeds are 250–300 KB: fetch only feeds that tracked
services need, every 10 min (3 min while an incident is active). AI Studio's status page has no
feed — link only.

---

## 2. Architecture

```
GeminiUsageCore (library, Foundation/Security/SQLite3/CommonCrypto only)
  Models/      UsageModels, StatusModels                      ← shared contract
  Gemini/      GeminiWebClient (fetch chain), GeminiUsageParser
  Cookies/     BrowserCookies (Chromium/Firefox/Safari importers, CookieHeaderBuilder)
  Antigravity/ AntigravityClient + AntigravityParser
  Status/      GoogleStatusClient + GoogleStatusParser
  Support/     Formatting (reset text, pace, levels), KeychainStore

GeminiUsageBar (app)
  App/   main, AppDelegate, StatusItemController, MenuBarIconRenderer, SystemIntegration
         (HotKey, LoginItem, CookieEntryWindow), CommandLineInterface, AppSettings, AppActions,
         UsageStore, NotificationManager, PreviewData
  Web/   WebSessionManager, WebLoginWindowController
  Views/ PopoverView + sections, UsageBarView, StatusSectionView, SettingsView, AccountSetupView, CookieEntryView

GeminiUsageChecks (executable) — fixture-based checks: `swift run GeminiUsageChecks`
                                 (`make check` runs `swift build` first, so the app target must compile too)
```

Data flow: `UsageStore` resolves credentials (web login / browser / manual) → `GeminiWebClient`;
runs `AntigravityClient`; polls `GoogleStatusClient`; publishes state → `StatusItemController`
(icon/title) and `PopoverView`; `NotificationManager` evaluates thresholds.

---

## 3. Core components

### 3.1 Gemini (`core-gemini`)
- `GeminiWebClient.graphQLURL` must percent-encode `+ / = { } " : ,` (use an allowed set of
  RFC 3986 unreserved characters only).
- `fetchUsage`: for each query → GET; classify per §1.1; on success return. After the GraphQL chain
  is exhausted by 404/drift, `fetchUsageFromHTML`. Map URLError → `.network(localizedDescription)`.
  Never include cookie values in errors or logs.
- Redirects: do not follow cross-host redirects to accounts.google.com — treat as `signedOut`
  (implement `URLSessionTaskDelegate.willPerformHTTPRedirection` or inspect the final URL).
- Parser: tolerant of key order, numbers as Int/Double/String, missing `gxu`, unknown pool types
  (ignore), `remainingCredits` as string or number. Window ids: `gemini.fiveHour`, `gemini.weekly`;
  titles "5-hour limit", "Weekly limit". `extraUsageEnabled` = main `useOverageAiCredits`
  (fallback: extra branch). Plan via `GeminiPlan.from(subscriptionTier:attributes:)`.
  Dates: ISO-8601 with or without fractional seconds (any number of digits).

### 3.2 Cookies (`core-cookies`)
- Chromium family on macOS — profiles under `~/Library/Application Support/`:
  Chrome `Google/Chrome`, Arc `Arc/User Data`, Brave `BraveSoftware/Brave-Browser`,
  Edge `Microsoft Edge`, Chromium `Chromium`, Vivaldi `Vivaldi`, Opera `com.operasoftware.Opera`.
  Profiles = `Default`, `Profile N` dirs containing `Cookies`; display names from `Local State`
  (`profile.info_cache.<dir>.name`). Keychain generic password service/account:
  Chrome `Chrome Safe Storage`/`Chrome`, Arc `Arc Safe Storage`/`Arc`, Brave `Brave Safe Storage`/`Brave`,
  Edge `Microsoft Edge Safe Storage`/`Microsoft Edge`, Chromium `Chromium Safe Storage`/`Chromium`,
  Vivaldi `Vivaldi Safe Storage`/`Vivaldi`, Opera `Opera Safe Storage`/`Opera`.
- Decrypt `v10`: key = PBKDF2-HMAC-SHA1(password, salt "saltysalt", 1003 iterations, 16 bytes);
  AES-128-CBC, IV = 16 × 0x20, PKCS7. If the DB `meta.version >= 24`, drop the first 32 bytes
  (SHA-256 of host_key) of the plaintext. Unencrypted `value` column used when non-empty.
- Copy `Cookies` (+ `-wal`, `-shm`) to a private temp dir before opening with SQLite (the browser
  holds a lock); delete the copy afterwards. Chromium `expires_utc` = microseconds since 1601-01-01.
- Firefox: `~/Library/Application Support/Firefox/Profiles/*/cookies.sqlite`, table `moz_cookies`
  (`host, name, value, path, expiry (s), isSecure, isHttpOnly`); profile names from `profiles.ini`.
- Safari: `~/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies`
  (fallback `~/Library/Cookies/Cookies.binarycookies`). Binary format: magic `cook`, page count
  (BE), page sizes (BE), pages: `0x00000100`, cookie count (LE), offsets (LE), cookies:
  size, unk, flags (1 secure, 4 httpOnly), unk, domain/name/path/value offsets, 8 bytes end,
  expiry & creation (LE double, seconds since 2001-01-01). Reading needs Full Disk Access →
  `UsageError.permissionDenied("Allow Full Disk Access …")` on EPERM.
- Imported cookies are never persisted; they are re-read on every refresh (Chrome rotates them).
- `KeychainStore`: `kSecClassGenericPassword`, service `com.kevin77688.GeminiUsageBar`,
  update-or-add, `kSecAttrAccessibleAfterFirstUnlock`.

### 3.3 Antigravity (`core-logic`)
- `locateBinary` order in the contract; verify executable bit. On Apple silicon agy must be the
  Apple silicon (or universal) build: an Intel-only Mach-O is skipped and the search continues
  with the next candidate, so agy is never run under Rosetta.
- Run with stdout/stderr pipes (read asynchronously to avoid pipe-buffer deadlock),
  stdin `/dev/null`, cwd `~/Library/Application Support/GeminiUsageBar/agy-workdir` (create),
  env = current env + `AGY_CLI_DISABLE_AUTO_UPDATE=true`, terminate on timeout. agy runs as its own
  responsible process, so it does not inherit the app's privacy (TCC) permissions, e.g. the Full
  Disk Access granted for Safari cookies.
- Window ids `antigravity.<bucket id>`; titles "5-hour" / "Weekly"; kind from `window` ("5h" →
  fiveHour, "weekly" → weekly) or bucket id suffix.

### 3.4 Status (`core-logic`)
- `GoogleStatusClient.fetch` fetches the needed feeds concurrently, 15 s timeout, merges. When one
  feed fails it returns a partial snapshot: `checkedServiceIDs` lists only the services of the
  feeds that loaded (the app's handling is in §4.2).
- Incident `serviceIDs`/`serviceNames` = tracked services found in `currently_affected_products`
  (if present) else `affected_products`.

### 3.5 Formatting & pace (`core-logic`)
- `resetDescription(.countdown)`: "Resets in 2h 13m" / "Resets in 4d 3h" / "Resets in 12m";
  `.absolute`: same day → "Resets at 6:02 PM"; else "Resets Dec 8 at 11:02 AM" (locale-aware
  via DateFormatter templates `jmm`, `MMMd`).
- `updatedDescription`: <60 s "Updated just now", <60 min "Updated N min ago", else "Updated N hr ago".
- Pace per contract comments.

---

## 4. App components

### 4.1 Shell (`app-shell`)
- `NSStatusItem(variableLength)`; button image from `MenuBarIconRenderer`, title " 24%" with
  monospaced digits; left click toggles an `NSPopover` (`.transient`, `NSHostingController(PopoverView)`),
  right click menu: Refresh Now, Open Gemini Usage Page, Quit (Settings live in the popover: gear
  or ⌘,).
- Before showing the popover `NSApp.activate()` so text fields/keyboard work.
- Hidden main menu with an Edit menu (⌘Z ⌘X ⌘C ⌘V ⌘A) — required for paste in an accessory app.
- `HotKeyManager`: Carbon `RegisterEventHotKey` ⌥⌘G, reacts to `settings.hotKeyEnabled`.
- `LoginItemManager`: `SMAppService.mainApp` register/unregister/status.
- Apply `settings.appearance` to `NSApp.appearance` (nil for system).
- Observe store/settings (Combine) to refresh the status item.
- Build: `scripts/build-app.sh` (release build, bundle, Info.plist from `Resources/Info.plist`,
  icon `Resources/AppIcon.icns` generated by `scripts/make-icon.swift` if missing, codesign,
  output `dist/GeminiUsageBar.app`, `UNIVERSAL=1` for arm64+x86_64 via lipo),
  `Makefile` (build, app, run, install, check = `swift build` then the checks, preview, icon,
  clean), `scripts/install.sh`.
- Signing: always with the hardened runtime and no entitlements — ad hoc
  (`codesign --force --options runtime --sign -`) by default, `CODESIGN_IDENTITY` for a real
  identity (hardened runtime + `--timestamp`). Then `codesign --verify --deep --strict`, and the
  build fails unless the CodeDirectory flags include `runtime`. Without the hardened runtime dyld
  honours `DYLD_INSERT_LIBRARIES`, so injected code would inherit the app's Full Disk Access and
  "Always Allow" Keychain grants. Optional `NOTARY_PROFILE` (only with `CODESIGN_IDENTITY`): zip
  with `ditto`, `xcrun notarytool submit --wait`, `xcrun stapler staple`.
- An ad-hoc signature's designated requirement is the cdhash, so a rebuilt app no longer matches
  earlier Full Disk Access grants or the pasted cookie's Keychain access list; the README tells
  users to re-grant after an update.
- Info.plist: `LSUIElement` true, bundle id `com.kevin77688.GeminiUsageBar`, version 1.0.0,
  `LSMinimumSystemVersion` 14.0, `LSRequiresNativeExecution` true (a universal build is never
  opened under Rosetta on Apple silicon), `NSHumanReadableCopyright`.

### 4.2 Data (`app-data`) — `UsageStore`
- Credentials: `.webLogin` → `webSession.cookieHeader(for: usage URL)`, UA = Safari UA;
  `.browser` → importer on a detached task, `CookieHeaderBuilder.header(for:)`, UA per browser;
  `.manual` → Keychain; `.none` → `geminiError = .notConfigured`.
- `webLogin` auth failure → one `webSession.refreshSession` attempt, then retry once.
- Timers: usage every `refreshIntervalMinutes` (restart on change); Antigravity at most every
  2 min; status per §1.3. Refresh on wake (`NSWorkspace.didWakeNotification`) and when the
  popover opens if data is older than 60 s. Never overlap refreshes of the same source.
- Cache the last good `GeminiAppUsage`/`AntigravityUsage`/`StatusSnapshot` as JSON in
  `~/Library/Application Support/GeminiUsageBar/snapshot.json` (mode 0600 in a 0700 folder) and
  restore it at start. No secrets, but it does hold the plan and the account e-mail, plus the
  identity (source, account index, browser profile) that produced the Gemini numbers.
  Keep showing the last good data when a refresh fails (with the error line).
- Status: when a feed fails (partial snapshot, §3.4), the status section names the tracked
  services that couldn't be checked, and the incidents of the unchecked feed are kept until it
  loads again instead of disappearing.
- Notifications are evaluated after each successful refresh.
- `menuBarFraction`: per `settings.menuBarMetric`; `.highest` = max of Gemini 5-hour/weekly,
  falling back to Antigravity windows when the Gemini app source is off. Windows whose `resetsAt`
  has passed are ignored (their numbers are pre-reset), and a refresh is scheduled shortly after
  the earliest known reset.

### 4.3 Web login (`app-data`)
- One persistent `WKWebsiteDataStore.default()`; `customUserAgent` = Safari UA (version from
  `/Applications/Safari.app/Contents/Info.plist`).
- Login window (~480×720, titled "Sign in to Google"), loads `gemini.google.com/u/<n>/usage` for
  the account index `<n>` from Settings. Success = navigation finished on host `gemini.google.com`
  on that account index, and the store has `SID` or `__Secure-1PSID` for `.google.com` → close +
  `onFinish(true)`. If Google opens another account instead (account `<n>` isn't in the app's
  store yet), the window loads Google's "add account" page once, so accounts 1–4 can be added
  from the sign-in window.
- `cookieHeader(for:)` uses `httpCookieStore.allCookies()` → `CookieHeaderBuilder`.
- `refreshSession`: hidden WKWebView loads the usage page (20 s timeout) so Google rotates
  `__Secure-1PSIDTS`; never rotate cookies imported from a browser.
- Sign Out (`UsageStore.signOut`): remove **all** website data from the app's WebKit store (not
  only Google's, so e.g. an SSO identity provider's session from the sign-in window goes too),
  delete the pasted cookie, set the credential source to none, forget the chosen browser profile
  and drop the Safe Storage keys cached in memory.

### 4.4 Notifications (`app-data`)
- `UNUserNotificationCenter`; guard `Bundle.main.bundleIdentifier != nil`.
- Per window id: remember the highest threshold notified (UserDefaults); notify when crossing a
  higher enabled threshold ("Gemini app 5-hour limit at 75%" — body with reset time). When usage
  drops back below the lowest threshold (window reset) clear the memory and, if it had reached
  ≥ 90% and `resetNotificationsEnabled`, notify "limit reset".
- The Gemini window ids are the same for every account, so that memory is kept per Google
  account/credential: one account's usage is never compared with another's, and switching
  accounts causes no false "limit reset" alerts.
- Status: notify new active incidents for tracked services and their resolution.

### 4.5 CLI (`app-shell`)
- `--render-preview <png> [--dark] [--state data|setup|error|incident]` — renders `PopoverView`
  populated by `PreviewData.makeStore` via `ImageRenderer` at 2× scale.
- `--diagnose [gemini|antigravity|status|all]` — runs the real fetchers with the saved settings
  and prints a redacted summary (plan, percentages, reset times, fetch path, error); never cookies.
- `--list-browsers` — prints detected browser profiles (no Keychain access).
- Also `--help`, `--version` and `--render-icons <png> [--dark]`. Exit status 0 / 1 (a check
  failed) / 2 (invalid arguments). Any other `--option` (unknown, mistyped, or a modifier such as
  `--state` without its action) exits 2 instead of launching the app; single-dash system
  arguments (`-psn_…`, `-NS…`) still launch it.

---

## 5. UI (`app-ui`)

### 5.1 Menu bar
Four-point sparkle (Gemini-style) + " 24%". Colour by `UsageLevel` (green < 70 %, yellow < 90 %,
red ≥ 90 %) when `colorizeMenuBar`, else template. Status dot (orange minor/major, red critical)
bottom-right of the sparkle. While Gemini refreshes fail, the value is shown uncoloured and the
tooltip names the error. Windows past their reset time are left out (§4.2).

### 5.2 Popover (360 pt wide, height fits content up to 600 pt, scrolls beyond)
1. **Header** — "Gemini Usage", plan badge pill (`PRO`), account email (secondary, if known),
   refresh spinner.
2. **Setup card** (when `needsSetup`) — "Connect your Google account": buttons
   *Sign in with Google*, *Use browser cookies* (menu of detected profiles), *Paste cookie…*.
3. **Gemini app** section — rows for 5-hour ("Current usage · 5-hour") and Weekly: title, reset
   text right-aligned, capsule `UsageBarView` with pace tick + hover tooltip, "42% used" left and
   "1,392 credits left" right (if `showRemainingCredits`). Footer line "Extra usage: Off" linking to
   the usage page. Error line (orange) when `geminiError` (with "Sign in again" button for auth
   errors).
4. **Antigravity** section (when enabled & available) — per group: name + models tooltip, two
   compact bars (5-hour, Weekly); "Not started" for windows without a reset time.
5. **Status** — dot + headline; expandable list of incidents (severity badge, services, summary,
   updated time, link). Names the tracked services that couldn't be checked when a feed failed.
   Links: Workspace / Cloud / AI Studio status pages.
6. **Footer** — "Updated 1 min ago", buttons: Refresh, Open usage page, Settings (gear), Quit.
7. **Settings** (inline, toggled by the gear; `ChoicePills` control like ClaudeUsageBar):
   Account (source picker, browser profile menu, sign in / paste / sign out, account index),
   Sources (Gemini app, Antigravity + agy path), Menu bar (metric, style, colourize),
   Refresh interval, Reset time style, Pace marker, Remaining credits, Notifications (thresholds
   25/50/75/90/100, resets, status, Test notification), Status services (checkboxes from
   `StatusService.catalog`), Keyboard shortcut ⌥⌘G, Open at login, Appearance, version + repo link.

Colours: secondary text like ClaudeUsageBar (`secondaryLabelColor` dark / white 0.24 light).
Usage bar: deterministic capsule (not ProgressView), 6 pt tall, track `primary.opacity(0.12)`.

---

## 6. Security & privacy rules (all agents)
- Cookie values, Keychain secrets and decrypted browser data are **never** logged, printed,
  written to disk (except the user's own Keychain item), or included in error messages.
- Diagnostics print cookie *names* only.
- The app's own requests go only to `gemini.google.com`, `www.google.com/appsstatus` and
  `status.cloud.google.com`. The WebKit views load Google's own pages, which also reach
  accounts.google.com and other Google hosts: in the sign-in window, and (Sign in with Google) in
  the hidden web view of `refreshSession`, which ends on accounts.google.com when the session has
  expired. No window is shown for the hidden one.
- Temporary cookie DB copies live in a 0700 temp dir and are deleted immediately.
- `snapshot.json` holds no secrets, but it does hold the plan and the account e-mail (§4.2).
- Every app bundle from `scripts/build-app.sh` is signed with the hardened runtime (§4.1); agy runs
  as its own responsible process and only as a native build (§3.3).
- Never commit cookies or captures: `.gitignore` excludes `*.cookies`, `cookies.txt`, `captures/`,
  `*.har` and `*.curl`.

## 7. Verification
- `swift build` and `swift run GeminiUsageChecks` must pass (`make check` runs both).
- `./scripts/build-app.sh` → `dist/GeminiUsageBar.app`; `codesign -dvv` on it shows
  `flags=0x10002(adhoc,runtime)`, and `codesign --verify --deep --strict` passes;
  `dist/GeminiUsageBar.app/Contents/MacOS/GeminiUsageBar --render-preview /tmp/p.png --state data`.
- `… --diagnose antigravity` and `… --diagnose status` work without credentials.
