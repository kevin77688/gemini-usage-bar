# GeminiUsageBar

A native macOS menu bar app that shows your **Gemini usage limits** at a glance — the rolling
**5-hour** window and the **weekly** limit of the Gemini app, per-model-group **Antigravity**
quotas, and **Google service status** for Gemini — the way ClaudeUsageBar does it for Claude.

Swift, AppKit + SwiftUI, macOS 14+. No Dock icon, no telemetry, no third-party servers.

> Unofficial. GeminiUsageBar reads the same private endpoints gemini.google.com uses for its own
> Usage page, so it can break whenever Google changes them. Not affiliated with Google.

## What it looks like

**Menu bar** — a four-point sparkle plus the number you care about:

```
 ✦ 24%      green below 70 %, yellow below 90 %, red from 90 %
 ✦• 24%     orange/red dot: an active incident on a Google status page you track
```

**Popover** (click the sparkle, or press **⌥⌘G** anywhere):

```
┌──────────────────────────────────────────────┐
│ Gemini Usage  [PRO]          you@example.com │  header: plan badge, account
├──────────────────────────────────────────────┤
│ Gemini app                                   │
│ Current usage · 5-hour     Resets in 2h 13m  │
│ ██████████▌░░░░░│░░░░░░░░░░░░░░░             │  bar + pace tick (hover for details)
│ 42% used                 1,392 credits left  │
│ Weekly limit               Resets in 5d 3h   │
│ ████▌░░░░░░░░░░░░░░░░░░░░░░░░░░              │
│ 18% used                39,674 credits left  │
│ Extra usage: Off                             │
├──────────────────────────────────────────────┤
│ Antigravity                                  │
│ Gemini         5-hour 27%  ·  Weekly 9%      │
│ Claude + GPT   Not started                   │
├──────────────────────────────────────────────┤
│ ● All tracked Gemini services operational    │  incidents expand here
├──────────────────────────────────────────────┤
│ Updated 1 min ago          ↻   ↗   ⚙   ⏻     │  refresh, usage page, settings, quit
└──────────────────────────────────────────────┘
```

Settings live inline in the popover (the gear). Right-click the menu bar icon for a short menu:
Refresh Now, Open Gemini Usage Page, Quit. `make preview` renders the popover in every state into
`dist/previews/`.

## Features

- **Gemini app limits** — the 5-hour "Current usage" window and the weekly limit, with the same
  percentages as [gemini.google.com/usage](https://gemini.google.com/usage), plan badge
  (PRO / ULTRA / …), remaining AI credits and whether *Extra usage* is on.
- **Antigravity quotas** — per model group (Gemini models; Claude and GPT models), 5-hour and
  weekly, read from the Antigravity CLI (`agy`) without running a model turn.
- **Google service status** — active incidents for the Gemini products you choose, from Google's
  public Workspace and Cloud status dashboards, with a status dot in the menu bar.
- **Reset times** as a countdown ("Resets in 2h 13m") or absolute time ("Resets Dec 8 at 11:02 AM").
- **Pace marker** on every bar: where your usage would be if spread evenly over the window, with an
  under / on / over pace tooltip.
- **Notifications** when a window crosses 25 / 50 / 75 / 90 / 100 % (pick any), when a window you
  had nearly used up resets, and when a tracked service has an incident (and when it is resolved).
- **Menu bar options** — show the 5-hour, weekly, highest or Antigravity number; icon + %, % only or
  icon only; colour-coded or monochrome.
- **Global shortcut** ⌥⌘G toggles the popover (Carbon hot key — no Accessibility permission).
- **Open at Login**, light / dark / system appearance, configurable refresh interval (1–30 min).
- **Multiple Google accounts** — pick the signed-in account index (`/u/0/`, `/u/1/`, …).
- Keeps showing the last good numbers (with the error underneath) when a refresh fails.

## Connecting your Google account

Gemini has no public usage API, so the app uses your Google session cookies — exactly what your
browser sends when you open the Usage page. Pick one of three ways in the popover's setup card or
in Settings → Account:

1. **Sign in with Google (recommended).** Opens a small sign-in window (WebKit) at
   gemini.google.com. The session lives in the app's own WebKit data store, separate from your
   browsers. The app keeps it fresh by loading the usage page in a hidden web view when Google
   rotates its short-lived cookies.
2. **Use browser cookies.** Re-imports the Google cookies from a browser profile on every refresh
   (they are never stored). Supported: Chrome, Arc, Brave, Edge, Chromium, Vivaldi, Opera, Firefox
   and Safari.
   - *Chromium browsers* encrypt cookies with a key in your login Keychain. macOS asks once whether
     GeminiUsageBar may use "‹Browser› Safe Storage" — choose **Always Allow**. A rebuilt (re-signed)
     app may be asked again.
   - *Safari* keeps cookies in a protected container: grant GeminiUsageBar **Full Disk Access** in
     System Settings → Privacy & Security → Full Disk Access.
   - *Firefox* needs no permissions.
3. **Paste a cookie.** Open [gemini.google.com/usage](https://gemini.google.com/usage) in your
   browser, open the developer tools' **Network** tab, reload, right-click the `usage` (or
   `executeQuery`) request → **Copy → Copy as cURL**, and paste the whole thing into
   *Paste cookie…*. The app keeps only the Cookie header, in your macOS Keychain. Google rotates
   session cookies, so a pasted cookie eventually needs pasting again — options 1 and 2 don't.

If you are signed in to several Google accounts, set the account index in Settings (the number in
`gemini.google.com/u/<n>/`).

## Antigravity

Install Google Antigravity and its `agy` CLI, and sign in to it once. GeminiUsageBar then runs

```sh
AGY_CLI_DISABLE_AUTO_UPDATE=true agy -p /usage --output-format json
```

at most every two minutes (a quota check — no prompt is sent, nothing is consumed). It looks for
`agy` in a custom path from Settings, `$ANTIGRAVITY_CLI_PATH`, `~/.gemini/bin/agy`,
`~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, and the helpers bundled with the
Gemini / Antigravity apps. The Antigravity section only appears when `agy` is found; turn it off in
Settings → Sources.

## Service status

| Dashboard | Products you can track |
|---|---|
| [Google Workspace Status](https://www.google.com/appsstatus/dashboard/) | Gemini app ✓, Gemini Notebook |
| [Google Cloud Service Health](https://status.cloud.google.com/) | Vertex Gemini API ✓, Gemini Code Assist, Gemini Enterprise, Vertex Veo API, Vertex Imagen API |
| [AI Studio status](https://aistudio.google.com/status) | link only (no machine-readable feed) |

✓ = tracked by default. Only the feeds you need are fetched: every 10 minutes, every 3 minutes
while an incident is active.

## Install

Requirements: macOS 14 Sonoma or later and a Swift 5.9+ toolchain — Xcode 15+ or just the
Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/kevin77688/gemini-usage-bar.git
cd gemini-usage-bar
make install
```

`make install` builds a release, assembles and ad-hoc signs `GeminiUsageBar.app`, copies it to
`/Applications` (or `~/Applications` if `/Applications` isn't writable; override with
`INSTALL_DIR=…`), quits a running copy and launches the new one. Look for the sparkle in the menu bar.

| Command | What it does |
|---|---|
| `make` / `make build` | debug build |
| `make app` | release bundle at `dist/GeminiUsageBar.app` |
| `UNIVERSAL=1 make app` | universal (arm64 + x86_64) bundle — only needed for Intel Macs |
| `make run` | build the bundle and (re)launch it |
| `make install` | build, install and launch |
| `make check` | fixture-based checks (`swift run GeminiUsageChecks`) |
| `make preview` | render the popover (light + dark, every state) into `dist/previews/` |
| `make icon` | regenerate `Resources/AppIcon.icns` |
| `make clean` | remove `.build` and `dist` |

`scripts/build-app.sh` also honours `CODESIGN_IDENTITY="Developer ID Application: …"` (hardened
runtime instead of ad-hoc signing), `VERSION` and `BUILD_NUMBER`. The app is built and signed on
your Mac, so Gatekeeper doesn't get in the way; if you copy it to another Mac, open it with
right-click → Open the first time.

The default build is native Apple silicon (arm64). On Apple silicon a universal build also runs
the arm64 slice. Don't force its Intel slice (`arch -x86_64 …` or Get Info → "Open using
Rosetta"). Rosetta would run it, and macOS 27 then warns that the app "includes a component that
will not open in macOS 28".

## Command line

The app binary doubles as a small debugging tool:

```sh
APP=/Applications/GeminiUsageBar.app/Contents/MacOS/GeminiUsageBar

$APP --help
$APP --version
$APP --render-preview /tmp/popover.png [--dark] [--state data|setup|error|incident]
$APP --render-icons /tmp/icons.png [--dark]
$APP --diagnose [gemini|antigravity|status|all]
$APP --list-browsers
```

- `--render-preview` renders the popover with built-in sample data (no network, no credentials)
  to a PNG at 2×.
- `--render-icons` renders every menu bar icon variant (usage level × status dot × colour mode).
- `--diagnose` runs the real fetchers with your saved settings and prints a **redacted** summary:
  plan, percentages, reset times (ISO 8601), credits, which request path worked, and errors.
  Cookie values are never printed — only cookie names. The in-app Google sign-in lives in the
  app's WebKit store, so for that source use the running app instead.
- `--list-browsers` lists browser profiles with a cookie store; it never touches the Keychain.

Exit status: 0 on success, 1 when a check failed, 2 for invalid arguments.

## Privacy & security

What is stored, and where:

| Data | Where |
|---|---|
| Settings (no secrets) | `~/Library/Preferences/com.kevin77688.GeminiUsageBar.plist` |
| Pasted cookie | your login Keychain — generic password, service `com.kevin77688.GeminiUsageBar` |
| In-app Google sign-in | the app's own WebKit data store (`~/Library/WebKit`, `~/Library/HTTPStorages`, keyed by the bundle id) |
| Browser cookies | not stored — read into memory on each refresh; the cookie database is copied to a private (0700) temporary folder for reading and deleted immediately |
| Last good usage numbers (no secrets) | `~/Library/Application Support/GeminiUsageBar/snapshot.json` |
| Notification bookkeeping | settings (which thresholds already fired) |

What is sent, and where:

- **gemini.google.com** — the usage requests, with your Google cookies (the same requests the
  Usage page makes).
- **www.google.com/appsstatus** and **status.cloud.google.com** — public status feeds, no cookies.
- **accounts.google.com** — only inside the sign-in window.
- **`agy`** talks to Google with its own login; the app only reads its output.

Nothing else: no analytics, no crash reporting, no update checks. Cookie values, Keychain secrets
and decrypted browser data are never logged, printed or written anywhere else, and never appear in
error messages. "Sign out" in Settings removes the pasted cookie and the app's Google website data.

## How it works

The Gemini Usage page loads its numbers with a GraphQL *persisted query*. GeminiUsageBar makes the
same cookie-authenticated GET:

```
GET https://gemini.google.com/u/<n>/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery
    ?query_signature=<signature>&variables=<JSON>
```

and reads `viewer.rpcs.getUsageInfo`: the subscription tier and two pools, `GXU_FIVE_HOURLY` and
`GXU_WEEKLY`, each with `percentageUsed`, `windowRefreshesAt` and remaining credits.

Fallback chain, so one change on Google's side doesn't take the app down:

1. the query signature the current web client uses,
2. the older signature (as used by CodexBar) when the current one is retired (404) or the response
   shape drifts,
3. the server-rendered `/u/<n>/usage` HTML page, whose embedded preload block carries the same
   GraphQL result.

Auth failures (permission errors, a redirect to accounts.google.com, 401/403) stop the chain and
show "Sign in again"; with the in-app sign-in the app first refreshes the session once in a hidden
web view. Antigravity comes from `agy -p /usage --output-format json`; status from Google's
`incidents.json` feeds. The full spec — verified against live responses — is in
[docs/DESIGN.md](docs/DESIGN.md).

## Disclaimer

GeminiUsageBar is an independent, unofficial project. It is not affiliated with, endorsed by or
sponsored by Google. It relies on private, undocumented endpoints that may change or disappear at
any time, and it shows what Google reports — check the official Usage page if something looks off.
Gemini, Google and Antigravity are trademarks of Google LLC.

## Acknowledgements

- **ClaudeUsageBar** — the UX this app follows: menu bar percentage, popover layout, pace markers,
  notifications and hotkey.
- **[steipete/CodexBar](https://github.com/steipete/CodexBar)** — for researching the Gemini usage
  endpoint.

## License

MIT — see [LICENSE](LICENSE).
