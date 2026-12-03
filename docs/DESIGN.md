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
  Gemini/      GeminiWebClient (fetch chain), GeminiUsageParser, GeminiSignInFlow (sign-in window rules)
  Cookies/     BrowserCookies (Chromium/Firefox/Safari importers, CookieHeaderBuilder)
  Antigravity/ AntigravityClient + AntigravityParser
  Status/      GoogleStatusClient + GoogleStatusParser
  Support/     Formatting (reset text, pace, levels), KeychainStore, PrivateFile,
               NotificationRules + NotificationOwnerMemory (notification decisions, §4.4),
               StoreRules + StoreWiring (UsageStore's decisions and async wiring, §4.2),
               CommandLineRules (CLI grammar, §4.5)

GeminiUsageBar (app)
  App/   main, AppDelegate, StatusItemController, MenuBarIconRenderer, SystemIntegration
         (HotKey, LoginItem, CookieEntryWindow), CommandLineInterface, AppSettings, AppActions,
         UsageStore, NotificationManager, PreviewData
  Web/   WebSessionManager, WebLoginWindowController
  Views/ PopoverView + sections, UsageBarView, StatusSectionView, SettingsView, AccountSetupView, CookieEntryView

GeminiUsageChecks (executable) — fixture-based checks: `swift run GeminiUsageChecks`
                                 (`make check` runs `swift build` first, so the app target must compile too);
                                 StoreChecks drives StoreRules, StoreWiring, NotificationOwnerMemory and
                                 CommandLineRules with fakes and a fake clock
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
- Chromium partitioned (CHIPS) cookies (non-empty `top_frame_site_key`) are kept only when
  partitioned under their own site with no cross-site ancestor: the key is `https://<site>` with the
  cookie's domain equal to or under `<site>` (a google.com cookie keyed `https://google.com`), and
  `has_cross_site_ancestor` is 0 (a database without that column counts as 0). Chrome sends those
  with a top-level request like unpartitioned cookies; every other partitioned row is dropped.
- `CookieHeaderBuilder.header(for:from:)`: RFC 6265 domain/path match, secure-only over https, not
  expired. Among cookies of the same name an unpartitioned one always beats a partitioned one, so
  partitioned cookies can only add names; otherwise the longest domain, then the longest path wins.
- Firefox: `~/Library/Application Support/Firefox/Profiles/*/cookies.sqlite`, table `moz_cookies`
  (`host, name, value, path, expiry (s), isSecure, isHttpOnly`); profile names from `profiles.ini`.
  Every partitioned (`partitionKey=`) and private-window cookie is dropped.
- Safari: `~/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies`
  (fallback `~/Library/Cookies/Cookies.binarycookies`). Binary format: magic `cook`, page count
  (BE), page sizes (BE), pages: `0x00000100`, cookie count (LE), offsets (LE), cookies:
  size, unk, flags (1 secure, 4 httpOnly), unk, domain/name/path/value offsets, 8 bytes end,
  expiry & creation (LE double, seconds since 2001-01-01). Reading needs Full Disk Access →
  `permissionDenied` on EPERM (wording below). Listed when the file exists or `stat` is denied
  (never opened for discovery), always flagged `needsFullDiskAccess`.
- Privacy protection (verified on macOS 27): macOS protects other apps' data folders under TCC's
  `kTCCServiceSystemPolicyAppDataDetailed`, which never prompts. Without Full Disk Access
  (`kTCCServiceSystemPolicyAllFiles`, switched on by the user in System Settings), listing or
  reading `~/Library/Application Support/Firefox` and `…/Google/Chrome` (`profiles.ini`,
  `Profiles/`, `Local State`, the cookie files) fails with EPERM, while `stat` of some files
  inside still works. TCC charges the access to the *responsible* process (a terminal app for a
  CLI run from it; the app itself when opened through LaunchServices). Discovery checks with
  `stat` plus a read-only, non-blocking `open` that reads nothing
  (`CookieFileErrors.readability`), never the Keychain:
  - Chromium: a browser folder that can't be listed, or whose `Local State` can't be read, is
    protected: every profile found is flagged, and `Default` is listed (flagged) unless `stat`
    reports its folder and root-level cookie files missing. A protected profile folder is
    flagged too. Reading a profile whose database can't be found in a protected folder, or
    can't be copied, throws `permissionDenied` before the Safe Storage key is requested.
  - Firefox: protected while `profiles.ini` or `Profiles/` exists but can't be read; then a
    placeholder profile `./default` ("Firefox — default profile", flagged) comes first, and
    every profile found is flagged. The placeholder ID can't name a real profile (real IDs are
    standardized relative paths or absolute paths; IDs with "." or ".." components are refused)
    and is never used as a path: reading it reads the install's default profile
    (`discover().first`), but never while protected (without `profiles.ini` that may be
    another profile), when it throws `permissionDenied`. Any profile read while protected fails
    with `permissionDenied`, not "unknown profile" or "no cookie database".
  - `BrowserProfile.needsFullDiskAccess` (a discovery result, not part of `id`; decodes as false
    from data without it). Menus and `--list-browsers` append "(needs Full Disk Access)".
  - `BrowserProfile.lookup(id, in:)` resolves a saved selection: a listed profile; the Firefox
    placeholder (once access lists the real profiles: "Firefox — default profile (<first
    profile>)", still reading the install default; with no Firefox listed: the bare
    placeholder, whose read says what's wrong); or a saved Chromium/Firefox profile that
    protection hides, while the list flags a profile of that browser: "<Browser> — <profile>",
    flagged, so its read fails with Full Disk Access advice rather than "not configured".
    `availableSelection` (what Settings shows) drops a placeholder with no Firefox listed;
    `listedID(forSelection:)` names the row a selection reads (menu checkmark, "← selected").
  - One wording for every browser: `permissionDenied("GeminiUsageBar can't read <Browser>'s
    cookie file|profiles. Switch GeminiUsageBar on in System Settings → Privacy & Security →
    Full Disk Access. If it's already on (for example after updating the app), remove
    GeminiUsageBar from the list and add it again.")`. The re-grant step is there because an
    ad-hoc signed update no longer matches the existing grant (§4.1).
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
  Disk Access granted for browser cookies. Each stream keeps exactly its first 8 MiB; output beyond
  that is still read (so agy never blocks on a full pipe) and dropped.
- When only Intel-only builds were found, `resolveBinary` says so ("agy at <path> is an Intel-only
  build, which would need Rosetta. …") instead of "not found"; the app shows that message even for
  an auto-detected agy (§5.2).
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
  via DateFormatter templates `jmm`, `MMMd`); a reset time that has passed → "Resetting…".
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
- Info.plist: `LSUIElement` true, bundle id `com.kevin77688.GeminiUsageBar`, version 1.0.1,
  `LSMinimumSystemVersion` 14.0, `LSRequiresNativeExecution` true (a universal build is never
  opened under Rosetta on Apple silicon), `NSHumanReadableCopyright`.

### 4.2 Data (`app-data`) — `UsageStore`
- Credentials: `.webLogin` → `webSession.cookieHeader(for: usage URL)`, UA = Safari UA;
  `.browser` → importer on a detached task, `CookieHeaderBuilder.header(for:)`, UA per browser;
  `.manual` → Keychain; `.none` → `geminiError = .notConfigured`.
- The async wiring lives in `GeminiUsageCore/Support/StoreWiring.swift`, so the checks drive it
  with fakes. `RefreshGate`, one per source: a pass takes a ticket (credentials epoch, configured
  inputs) when it starts, and every await of a pass goes through `RefreshGate.step`, after which
  the pass goes on only while its ticket is current: no new or removed credentials since (Gemini
  only: a pasted or cleared cookie, a sign-in or Sign Out), the same inputs, not cancelled.
  Otherwise it ends without showing anything, and the drop is recorded. `GeminiRefreshPass`:
  resolve credentials, fetch, at most one web-session recovery, show, then the e-mail lookup.
- `webLogin` auth failure → one `webSession.refreshSession` attempt, then retry once with the
  renewed cookies; after a failed recovery, none for 15 min.
- Timers: usage every `refreshIntervalMinutes` (restart on change); Antigravity at most every
  2 min; status per §1.3. Refresh 5 s after wake (`NSWorkspace.didWakeNotification`) and when the
  popover opens (each source whose last pass started at least 30 s ago; Antigravity 2 min). Never
  overlap refreshes of the same source.
- Browser profiles (filesystem only, off the main thread, never the Keychain) are scanned at
  launch, from Settings / the profile menu (Rescan Browsers), and when the popover opens while
  browser cookies are in use or the setup card is up (`StoreRules.rescansBrowsersOnPopoverOpen`;
  each scan makes macOS log a denied access per protected browser folder). That is how a Full
  Disk Access grant that reaches the running app shows up; macOS may instead ask to quit and
  reopen the app. `StoreRules.profileScanFinished`: only the latest scan is published, and only
  a changed list; when a profile the previous list flagged is no longer flagged while browser
  cookies are in use and the last refresh failed with `permissionDenied`, the refresh runs again.
  A saved profile resolves through `BrowserProfile.lookup` (§3.2), so one that protection hides
  fails with `permissionDenied`, not `notConfigured`.
- Settings changes, debounced (Gemini account, source, profile or switch: 300 ms; agy path or
  switch: 700 ms; tracked status services: 500 ms), start a pass when the inputs differ from the
  latest pass's or that pass's result was dropped, so changing a setting and back (A → B → A)
  while a refresh runs still refreshes. Another account's Gemini numbers go at once.
- Cache the last good `GeminiAppUsage`/`AntigravityUsage`/`StatusSnapshot` as JSON in
  `~/Library/Application Support/GeminiUsageBar/snapshot.json` (mode 0600 in a 0700 folder) and
  restore it at start. No secrets, but it does hold the plan and the account e-mail, plus the
  identity (source, account index, browser profile) that produced the Gemini numbers. Cached
  Gemini numbers are restored only while that source is on and their identity matches the current
  settings; Antigravity's only while agy is found; status only while services are tracked.
  Keep showing the last good data when a refresh fails (with the error line).
- Account e-mail (display only; the GraphQL answer has none, the `/u/<n>/usage` page has, §1.1;
  `StoreRules.planEmail` / `emailLookupFinished`): a result fetched from the HTML page confirms its
  own e-mail; otherwise the page is looked up, when due, after the numbers are shown. The session
  can't be compared across launches, so the first result of each launch looks it up: until that
  lookup answers, the restored e-mail stays visible, but it is never saved with the fresh numbers
  and is dropped if the lookup finds none. Another session under the same settings
  (`CookieHeaderBuilder.sessionFingerprint`, kept in memory only) drops the e-mail and looks it up.
  A confirmed e-mail is re-checked every 6 h and kept if a re-check fails. A lookup that fails or
  finds none is retried after 30 min. Only finding the e-mail sets the snapshot's
  `geminiEmailCheckedAt`.
- Status: when a feed fails (partial snapshot, §3.4), the status section names the tracked
  services that couldn't be checked. The failed feed's incidents from the previous check are kept
  until it loads again, but only when that check is under 6 h old (`maxStatusBaselineAge`,
  `NotificationRules.mergePartialStatus`). After a longer gap, such as a stale snapshot restored at
  launch, the failed feed's services are only reported as unchecked and its old incidents aren't
  shown.
- Notifications are evaluated after each successful refresh (the Gemini app's through
  `NotificationManager.evaluateGemini`, §4.4).
- `menuBarFraction` (`StoreRules.menuBarFraction`): per `settings.menuBarSource` (Gemini app /
  Antigravity) and `settings.menuBarWindow` (5-hour / weekly / highest). From the Gemini app: that
  window (`.highest` = max of its 5-hour and weekly), falling back to Antigravity's windows of the
  same kind when the Gemini app source is off or has no data. From Antigravity: the highest of its
  model groups' windows of that kind, nil while agy has no data (never the Gemini app's number).
  Settings keep the window in `menu_bar_metric` and the source in `menu_bar_source`; v1.0.0's
  `menu_bar_metric = antigravity` is read as Antigravity + highest and written back in the new form
  (`StoreRules.menuBarChoice`).
- Resets, one rule (`UsageWindow.hasReset`): from a window's reset time on, its old usage no
  longer counts anywhere. The menu bar drops it, the tooltip says "5-hour reset", and the popover
  rows grey the bar and say "Resetting…" for 2 min, then "Reset — waiting for new data"
  (Antigravity's compact rows: "Resetting…" / "Reset — waiting"). `ResetRefreshTimer` re-renders at
  the earliest reset time ahead among the windows on screen and refreshes 30 s later.

### 4.3 Web login (`app-data`)
- One persistent `WKWebsiteDataStore.default()`; `customUserAgent` = Safari UA (version from
  `/Applications/Safari.app/Contents/Info.plist`).
- Login window (~480×720, titled "Sign in to Google"), loads `gemini.google.com/u/<n>/usage` for
  the account index `<n>` from Settings. Success (`GeminiSignInFlow`) = a navigation finished on an
  https `gemini.google.com` page of account `<n>`, the store has an unexpired `SID` or
  `__Secure-1PSID` for `google.com`, and the page doesn't show its signed-out state (a probe script
  reads only whether `WIZ_global_data` carries an e-mail address; only an explicit "signed out"
  blocks success). When the store already held a session as the window opened ("Sign In
  Again…"), a main-frame navigation must also have gone through `accounts.google.com`. Until then
  a signed-in page of account `<n>` keeps the window open with the hint "Account n is already
  signed in. Use it, or sign out of Google on this page and sign in with the account you want."
  next to a **Use This Account** button, shown only while that page is on screen.
- If Google opens another account instead (account `<n>` isn't in the app's store yet), the window
  loads Google's "add account" page (`accounts.google.com/AddSession`, continuing to account `<n>`)
  once, so accounts 1–4 can be added from the sign-in window; a second mismatch only says that
  Google has no account `<n>`.
- The window reports a `GeminiSignInFlow.Outcome`: `.signedIn` on success; `.keptSession` from
  "Use This Account", only if the store still holds a Google session (else `.cancelled`);
  `.cancelled` when it is closed, replaced by another account's window or closed by Sign Out. The
  app then (`GeminiSignInFlow.followUp`): `.signedIn` → adopt the session (source `.webLogin`; the
  numbers on screen and the in-app sign-in's notification memory are dropped; refresh).
  `.keptSession` with the in-app sign-in already the source → only refresh, without adopting the
  session again; with another source → adopt. `.cancelled` with the in-app sign-in as the source →
  refresh at once (a plain refresh, no credential reset); otherwise nothing. "Sign in with Google"
  while the store already has a session and another source is selected adopts it without opening
  a window.
- Navigation policy: only https and `about:` pages may replace the main frame (no `data:`,
  `javascript:`, `file:`, plain-http or app-scheme page where the password is typed); subframe
  navigations aren't limited. `target=_blank` / `window.open` (only user-initiated ones:
  `javaScriptCanOpenWindowsAutomatically` is off) load in the same view: from the main frame any
  https page; from a subframe only when the frame is Google's own (https `google.com` /
  `*.google.com` origin) and the target an https `google.com` / `*.google.com` page, such as the
  account menu's "Add another account". Everything else is refused
  (`GeminiSignInFlow.loadsNewWindowRequest(to:from:)`).
- `cookieHeader(for:)` uses `httpCookieStore.allCookies()` → `CookieHeaderBuilder`.
- `refreshSession`: hidden WKWebView loads the usage page (20 s timeout) so Google rotates
  `__Secure-1PSIDTS`; it fails when the page ends on accounts.google.com. Never rotate cookies
  imported from a browser.
- Sign Out (`UsageStore.signOut`): remove **all** website data from the app's WebKit store (not
  only Google's, so e.g. an SSO identity provider's session from the sign-in window goes too),
  delete the pasted cookie, set the credential source to none, forget the chosen browser profile
  and drop the Safe Storage keys cached in memory. `WebSessionManager.signOut` drops the session
  before the wipe starts (`hasSession` false, `isSigningOut` true) and closes an open sign-in
  window. Until the wipe is done, no cookie header is handed out and no hidden refresh starts, and
  a sign-in window requested meanwhile opens only afterwards (the wipe first waits for a running
  hidden refresh, up to its 20 s timeout).

### 4.4 Notifications (`app-data`)
- `UNUserNotificationCenter`; guard `Bundle.main.bundleIdentifier != nil`.
- Per window id: remember the highest threshold notified (UserDefaults
  `notification_window_memory_v1`); notify when crossing a higher enabled threshold ("Gemini app ·
  5-hour limit at 75%" — body with reset time). A window has reset when its usage drops below
  `min(lowest enabled threshold, 25%)` (25% when none is enabled; `NotificationRules`), or when its
  remembered reset time has passed and it reports a later one (it reset unseen, e.g. during
  sleep). Then its memory is cleared and, if it had reached ≥ 90%, its "at N%" banner is removed
  from Notification Center (delivered or pending) and, with `resetNotificationsEnabled`, a "limit
  reset" banner is posted.
- The Gemini window ids are the same for every account, so that memory has an owner: the
  credential identity (source, account index, browser profile; setting values only,
  `notification_gemini_owner_v1`). Other accounts' memory is parked, most recently used first
  (`notification_gemini_parked_v1`), for up to 8 accounts in all; the least recently used go first.
  Switching accounts swaps the memory silently, so one account's usage is never compared with
  another's (no false "limit reset") and returning to an account doesn't repeat its alerts. Memory
  without an owner (an older version's) is adopted, so upgrading repeats nothing.
- New credentials (a sign-in, a pasted or cleared cookie) forget the memory of every account of
  that credential source; Sign Out forgets every source's. A session change seen while the app
  runs (the browser switched Google accounts: `CookieHeaderBuilder.sessionFingerprint`) forgets
  every account index of that browser profile or credential. A Gemini result goes through one
  forget, bind, evaluate step (`NotificationOwnerMemory.evaluate`).
- Status: notify new active incidents for tracked services and their resolution. Announced
  incident ids are persisted, so restarts never repeat a banner. An id is kept until a check that
  loaded its feed no longer lists it (or its services are no longer tracked); an id whose feed is
  unknown goes once a check loads every feed. So a feed that fails after a long quit or sleep
  doesn't repeat the banner when it loads again. Incidents are carried through a partial check
  (§4.2), and "Resolved" is trusted, only against a previous check under 6 h old.

### 4.5 CLI (`app-shell`)
- `--render-preview <png> [--dark] [--state data|setup|error|incident|permission]` — renders
  `PopoverView` populated by `PreviewData.makeStore` via `ImageRenderer` at 2× scale. `setup` lists
  browsers as macOS 27 does without Full Disk Access; `permission` is a Firefox read that failed
  for lack of it.
- `--diagnose [gemini|antigravity|status|all]` — runs the real fetchers with the saved settings
  and prints a redacted summary (plan, percentages, reset times, fetch path, error); never cookies.
  The account e-mail is masked (`k•••@example.com`; "(hidden)" without a name before the `@`).
- `--list-browsers` — prints detected browser profiles (no Keychain access), "(needs Full Disk
  Access)" for flagged ones and "← selected" for the saved choice; a saved profile that
  protection hides gets a row of its own (`CommandLineRules.browserListLines`).
- TCC charges file access to the responsible process: run from a terminal, `--diagnose` and
  `--list-browsers` have that terminal app's permissions. A process whose parent is launchd
  (`getppid() == 1`, as after `open`) has the app's own. Run from a terminal, `--list-browsers`
  ends with a note and `--diagnose` (after a `permissionDenied` browser read) with the command
  that runs it through LaunchServices (`CommandLineRules.launchServicesCommand`:
  `open -W -n --stdout "$TMPDIR/…" -a <app> --args … && cat "$TMPDIR/…"`; the output goes to the
  user's private temporary folder).
- Also `--help`, `--version` and `--render-icons <png> [--dark]`. Exit status 0 / 1 (a check
  failed) / 2 (invalid arguments). `CommandLineRules.request(for:)` decides: `--help` / `-h` win
  over everything else; otherwise every `--option` must be ours and used where it belongs, or the
  CLI exits 2 instead of launching the app: an unknown or mistyped option, two actions in one
  call, an option given twice, a value on a flag that takes none (`--dark=yes`, `--version=1`), or
  a modifier without its action or with another one (`--state data` alone,
  `--render-icons x.png --state data`, `--version --dark`, `--diagnose --dark`). Single-dash
  system arguments (`-psn_…`, `-NS…`) still launch it.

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
   *Sign in with Google*, *Use browser cookies* (menu of detected profiles, flagged ones marked
   "(needs Full Disk Access)"), *Paste cookie…*. Its note mentions Full Disk Access, with an
   "Open Privacy Settings…" link, while a listed profile other than Safari is flagged
   (`StoreRules.setupCardMentionsFullDiskAccess`).
3. **Gemini app** section — rows for 5-hour ("Current usage · 5-hour") and Weekly: title, reset
   text right-aligned, capsule `UsageBarView` with pace tick + hover tooltip, "42% used" left and
   "1,392 credits left" right (if `showRemainingCredits`). From the reset time on, the bar is grey
   and the reset text says "Resetting…" (2 min), then "Reset — waiting for new data" (§4.2).
   Footer line "Extra usage: Off" linking to the usage page. Error line (orange) when
   `geminiError`; for auth errors its button depends on the credential source: "Sign in again"
   (Sign in with Google, or none), "Paste New Cookie…" (pasted cookie rejected; "Paste Cookie…"
   when none is stored), "Retry" (browser cookies, re-read on every refresh). A
   `permissionDenied` browser read shows a short message ("Can't read Firefox's cookies:
   GeminiUsageBar needs Full Disk Access." plus the re-grant step) with "Open Privacy Settings…"
   (System Settings → Privacy & Security → Full Disk Access) under it; the menu bar tooltip has
   the full text.
4. **Antigravity** section (when enabled and agy is found, a custom agy path is set, or an
   auto-detected agy is unusable, i.e. Intel-only: its message plus "Or set the path of an Apple
   silicon agy in Settings → Sources.") — per group: name + models tooltip, two compact bars
   (5-hour, Weekly); "Not started" for windows without a reset time, "Resetting…" / "Reset —
   waiting" after a reset.
5. **Status** — dot + headline; expandable list of incidents (severity badge, services, summary,
   updated time, link). Names the tracked services that couldn't be checked when a feed failed.
   Links: Workspace / Cloud / AI Studio status pages.
6. **Footer** — "Updated 1 min ago", buttons: Refresh, Open usage page, Settings (gear), Quit.
7. **Settings** (inline, toggled by the gear; `ChoicePills` control like ClaudeUsageBar):
   Account (source picker, browser profile menu, sign in / paste / sign out, account index;
   "Open Privacy Settings…" per `StoreRules.offersFullDiskAccessSettings`: the selected profile is
   flagged, the last read failed with `permissionDenied`, or a profile is to be chosen and a
   listed one is flagged, not merely because Safari is installed),
   Sources (Gemini app, Antigravity + agy path; the Antigravity subtitle says why an agy that was
   found can't be used), Menu bar (metric, style, colourize), Refresh interval, Reset time
   style, Pace marker, Remaining credits, Notifications (thresholds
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
  expired. No window is shown for the hidden one. The sign-in window's main frame shows only
  https (and `about:`) pages, and pop-ups load in it only as §4.3 allows.
- Temporary cookie DB copies live in a 0700 temp dir and are deleted immediately.
- `snapshot.json` holds no secrets, but it does hold the plan and the account e-mail (§4.2).
- Every app bundle from `scripts/build-app.sh` is signed with the hardened runtime (§4.1); agy runs
  as its own responsible process and only as a native build (§3.3).
- Never commit cookies or captures: `.gitignore` excludes `*.cookies`, `cookies.txt`, `captures/`,
  `*.har` and `*.curl`.

## 7. Verification
- `swift build` and `swift run GeminiUsageChecks` must pass (`make check` runs both). The agy
  runner's signal checks use fake `agy` scripts and cancel each once it is set up (trap set,
  helper started); a fake that ended before that is started again, within 120 s per check, and
  "(fake agy ended before it was set up; starting it again)" is printed.
- `./scripts/build-app.sh` → `dist/GeminiUsageBar.app`; `codesign -dvv` on it shows
  `flags=0x10002(adhoc,runtime)`, and `codesign --verify --deep --strict` passes;
  `dist/GeminiUsageBar.app/Contents/MacOS/GeminiUsageBar --render-preview /tmp/p.png --state data`.
- `… --diagnose antigravity` and `… --diagnose status` work without credentials.
