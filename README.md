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

While Gemini refreshes are failing, the number is shown uncoloured and its tooltip names the error.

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
  What was already announced is remembered per Google account and credential (the last 8), so
  switching accounts doesn't trigger false "limit reset" alerts, and coming back to an account
  doesn't repeat its alerts. A new sign-in, a pasted or removed cookie, or Sign Out starts that
  memory over.
- **Menu bar options** — show the 5-hour, weekly or highest number, from the Gemini app or from
  Antigravity (Settings → Menu bar → *Shows* and *From*; Antigravity uses the busier of its model
  groups, so *5-hour* + *Antigravity* tracks agy's 5-hour limit); icon + %, % only or icon only;
  colour-coded or monochrome.
- **Global shortcut** ⌥⌘G toggles the popover (Carbon hot key — no Accessibility permission).
- **Open at Login**, light / dark / system appearance, configurable refresh interval (1–30 min).
- **Multiple Google accounts** — pick the signed-in account index (`/u/0/`, `/u/1/`, …); the
  sign-in window can add the extra accounts.
- Keeps showing the last good numbers (with the error underneath) when a refresh fails. From a
  window's reset time on, its pre-reset number no longer counts: the menu bar drops it, the
  popover greys its bar and says "Resetting…", and the app refreshes 30 seconds later.

## Connecting your Google account

Gemini has no public usage API, so the app uses your Google session cookies — exactly what your
browser sends when you open the Usage page. Pick one of three ways in the popover's setup card or
in Settings → Account:

1. **Sign in with Google (recommended).** Opens a small sign-in window (WebKit) at
   gemini.google.com. The session lives in the app's own WebKit data store, separate from your
   browsers. The window closes by itself once Gemini is open, signed in, as the account index
   chosen in Settings (see below); a page that shows its signed-out state doesn't count.
   **Sign In Again…** (Settings → Account) on an existing session closes only after you have gone
   through Google's sign-in page; while the account is still signed in, the window says so and
   offers **Use This Account** to keep it. Closing the window cancels; with this source in use, the
   app then checks the session again right away. When Google rejects the session's short-lived
   cookies, the app loads the usage page once in a hidden web view so Google can rotate them.
2. **Use browser cookies.** Re-imports the Google cookies from a browser profile on every refresh
   (they are never stored). Supported: Chrome, Arc, Brave, Edge, Chromium, Vivaldi, Opera, Firefox
   and Safari.
   - *Chromium browsers* encrypt cookies with a key in your login Keychain. macOS asks once whether
     GeminiUsageBar may use "‹Browser› Safe Storage" — choose **Always Allow**. A rebuilt (re-signed)
     app may be asked again. The app only asks for it once it can read the browser's cookie file
     (see Full Disk Access below). *Firefox* and *Safari* need no Keychain access.
   - **Full Disk Access.** *Safari* keeps cookies in a protected container on every macOS, and
     **macOS 27** protects every browser's data folder the same way: Chrome and the other
     Chromium browsers, and Firefox, too. Such a browser can only be read after you switch
     GeminiUsageBar on in **System Settings → Privacy & Security → Full Disk Access**; macOS
     never asks for it. The profile menu and `--list-browsers` mark these profiles
     "(needs Full Disk Access)": Safari always, the others while macOS hides them from the app.
     While Firefox's profiles are hidden, it is listed as **Firefox — default profile**, which
     reads the profile Firefox opens by default once access is granted; while Chrome's are
     hidden, only its *Default* profile is listed. A profile you picked earlier stays selected
     and is read again once access is granted.
     When a read fails for lack of access, the popover's error line (and Settings → Account)
     offer **Open Privacy Settings…**, which opens that pane. If macOS then asks to quit and
     reopen GeminiUsageBar, let it.
   - **After every update or rebuild** (`make install`), macOS no longer matches the newly signed
     app to the Full Disk Access grant: the switch still shows on, but the app reports that it
     can't read the browser's cookies. Select GeminiUsageBar in the list, remove it with **–**,
     and add it again.
3. **Paste a cookie.** Open [gemini.google.com/usage](https://gemini.google.com/usage) in your
   browser, open the developer tools' **Network** tab, reload, right-click the `usage` (or
   `executeQuery`) request → **Copy → Copy as cURL**, and paste the whole thing into
   *Paste cookie…*. The app keeps only the Cookie header, in your macOS Keychain. Google rotates
   session cookies, so a pasted cookie eventually needs pasting again — options 1 and 2 don't.
   After an update or rebuild, macOS asks once whether GeminiUsageBar may use its own Keychain
   item — choose **Always Allow**. (With **Deny**, the app shows "No cookie pasted yet" and asks
   again at the next refresh.)

If you are signed in to several Google accounts, set the account index in Settings → Account (the
number in `gemini.google.com/u/<n>/`). With *Sign in with Google*, pick the index first, then sign
in. If Google opens a different account because that one isn't signed in to the app yet, the
sign-in window switches once to Google's "add account" page, so accounts 1–4 can be added right
there. Google numbers the accounts in the order they were signed in.

## Antigravity

Install Google Antigravity and its `agy` CLI, and sign in to it once. GeminiUsageBar then runs

```sh
AGY_CLI_DISABLE_AUTO_UPDATE=true agy -p /usage --output-format json --print-timeout 40s
```

at most every two minutes (a quota check — no prompt is sent, nothing is consumed). It looks for
`agy` in a custom path from Settings, `$ANTIGRAVITY_CLI_PATH`, `~/.gemini/bin/agy`,
`~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, the helpers bundled with the
Gemini / Antigravity apps, and finally your `$PATH`. The Antigravity section only appears when
`agy` is found (or a custom path is set); turn it off in Settings → Sources.

On an Apple silicon Mac, `agy` must be the Apple silicon (or universal) build: an Intel-only `agy`
is skipped and the search moves on to the next location, so the app never runs it under Rosetta.
If the only `agy` found is Intel-only, the Antigravity section (and the Antigravity line in
Settings → Sources) says so instead of disappearing.
`agy` runs as its own responsible process (in macOS privacy terms), so it doesn't inherit
GeminiUsageBar's privacy permissions, such as Full Disk Access.

## Service status

| Dashboard | Products you can track |
|---|---|
| [Google Workspace Status](https://www.google.com/appsstatus/dashboard/) | Gemini app ✓, Gemini Notebook |
| [Google Cloud Service Health](https://status.cloud.google.com/) | Vertex Gemini API ✓, Gemini Code Assist, Gemini Enterprise, Vertex Veo API, Vertex Imagen API |
| [AI Studio status](https://aistudio.google.com/status) | link only (no machine-readable feed) |

✓ = tracked by default. Only the feeds you need are fetched: every 10 minutes, every 3 minutes
while an incident is active. If one feed can't be loaded, the status section names the tracked
services it couldn't check and keeps that feed's known incidents (from a check in the last 6 hours)
until it loads again, rather than reporting all clear. It never repeats the banner of an incident
it already announced when the feed loads again.

## Install

### Download (recommended)

Requirements: macOS 14 Sonoma or later on a Mac with Apple silicon.

1. Download **GeminiUsageBar-<version>.dmg** from the
   [latest release](https://github.com/kevin77688/gemini-usage-bar/releases/latest) and open it.
2. Drag **GeminiUsageBar** onto the **Applications** shortcut.
3. Open GeminiUsageBar from Applications. Release builds are signed ad hoc but not notarized, so the
   first time macOS says it can't verify the app: click **Done**, open **System Settings → Privacy &
   Security**, scroll down and click **Open Anyway**, then confirm. Later launches open normally.
4. Look for the sparkle in the menu bar and choose **Sign in with Google**.

To check the download, put the `.dmg.sha256` file from the release next to the disk image and run
`shasum -a 256 -c GeminiUsageBar-<version>.dmg.sha256`.

Every release is built by GitHub Actions ([`.github/workflows/build.yml`](.github/workflows/build.yml))
from the tagged source: it runs the checks, builds the app, packages the disk image and attaches it
to the release. Each push to `main` also produces a disk image under the run's **Artifacts**.

### Build from source

Requirements: macOS 14 Sonoma or later and a Swift 5.9+ toolchain — Xcode 15+ or just the
Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/kevin77688/gemini-usage-bar.git
cd gemini-usage-bar
make install
```

`make install` builds a release, assembles `GeminiUsageBar.app`, signs it ad hoc with the hardened
runtime, copies it to `/Applications` (or `~/Applications` if `/Applications` isn't writable;
override with `INSTALL_DIR=…`), quits a running copy and launches the new one. Look for the
sparkle in the menu bar.

**After an update** (`git pull && make install`): an ad-hoc signature belongs to one exact build,
so macOS no longer matches the new app to the permissions you gave the old one. If you read
cookies from a browser that needs Full Disk Access (Safari on every macOS, any browser on
macOS 27), remove GeminiUsageBar from Full Disk Access and add it again; if macOS asks about a
browser's Safe Storage or the pasted cookie, choose **Always Allow** (details in
[Connecting your Google account](#connecting-your-google-account)).

| Command | What it does |
|---|---|
| `make` / `make build` | debug build |
| `make app` | release bundle at `dist/GeminiUsageBar.app` |
| `UNIVERSAL=1 make app` | universal (arm64 + x86_64) bundle — only needed for Intel Macs |
| `make run` | build the bundle and (re)launch it |
| `make install` | build, install and launch |
| `make dmg` | release bundle packaged as `dist/GeminiUsageBar-<version>.dmg` (drag-to-Applications disk image) plus its `.sha256` |
| `make check` | build every target (the app too), then run the fixture-based checks (`swift run GeminiUsageChecks`) |
| `make preview` | render the popover (light + dark, every state) into `dist/previews/` |
| `make icon` | regenerate `Resources/AppIcon.icns` |
| `make clean` | remove `.build` and `dist` |

The checks' agy tests run small fake `agy` scripts. On a busy machine one may print "(fake agy
ended before it was set up; starting it again)", and that test may then take up to about two
minutes; the line alone is not a failure.

`scripts/build-app.sh` signs every bundle, ad hoc or not, with the **hardened runtime** (no
entitlements needed) and fails if the signature lacks it. Without it, any program running as you
could inject code into GeminiUsageBar and use its Keychain and Full Disk Access permissions. The
script also honours `VERSION`, `BUILD_NUMBER` and `CODESIGN_IDENTITY="Developer ID Application: …"`,
which signs with your certificate (plus a secure timestamp) instead of ad hoc. With a Developer ID
identity, `NOTARY_PROFILE` also notarizes the app and staples the ticket:

```sh
xcrun notarytool store-credentials my-notary-profile    # once; asks for your Apple ID and team
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=my-notary-profile make app
```

The app is built and signed on your Mac, so Gatekeeper doesn't get in the way. If you copy it to
another Mac (AirDrop, a download), macOS 15 and later block the first launch of an app that isn't
notarized: try to open it once, then click **Open Anyway** in System Settings → Privacy & Security
(on macOS 14, right-click → Open also works). A notarized Developer ID build opens normally.

`make dmg` (and `scripts/make-dmg.sh`) never launches the app: it mounts the new image read-only
(with `diskutil image attach` where macOS has it, since macOS 27 deprecates `hdiutil attach`;
otherwise, or if that fails, with `hdiutil attach`), checks that the app's signature (with the
hardened runtime) survived packaging and that the Applications shortcut is there, then writes the
checksum. With `CODESIGN_IDENTITY` it also signs the
disk image, and with `NOTARY_PROFILE` it notarizes and staples the image too.

**Publishing a release:** bump nothing by hand. Push a tag and the workflow uses it as the version
(`v1.2.3` → `CFBundleShortVersionString` 1.2.3, with the run number as `CFBundleVersion`):

```sh
git tag v1.2.3
git push origin v1.2.3
```

The default build is native Apple silicon (arm64). A universal build also runs its arm64 slice on
Apple silicon: the bundle sets `LSRequiresNativeExecution`, so macOS never opens it under Rosetta,
whether from the Finder, `open` or Open at Login. Don't force the Intel slice with
`arch -x86_64 …`, which bypasses that setting: Rosetta would run it, and macOS 27 then warns that
the app "includes a component that will not open in macOS 28".

## Command line

The app binary doubles as a small debugging tool:

```sh
APP=/Applications/GeminiUsageBar.app/Contents/MacOS/GeminiUsageBar

$APP --help
$APP --version
$APP --render-preview /tmp/popover.png [--dark] [--state data|setup|error|incident|permission]
$APP --render-icons /tmp/icons.png [--dark]
$APP --diagnose [gemini|antigravity|status|all]
$APP --list-browsers
```

- `--render-preview` renders the popover with built-in sample data (no network, no credentials)
  to a PNG at 2×.
- `--render-icons` renders every menu bar icon variant (usage level × status dot × colour mode).
- `--diagnose` runs the real fetchers with your saved settings and prints a **redacted** summary:
  plan, percentages, reset times (ISO 8601), credits, which request path worked, and errors.
  Cookie values are never printed — only cookie names — and the account e-mail is masked
  (`k•••@example.com`). The in-app Google sign-in lives in the app's WebKit store, so for that
  source use the running app instead.
- `--list-browsers` lists browser profiles with a cookie store and marks those that need Full
  Disk Access, plus the saved choice ("← selected"); it never touches the Keychain.

macOS applies privacy permissions such as Full Disk Access to the app *responsible* for a process.
Run from a terminal, `--diagnose` and `--list-browsers` have that terminal app's permissions
(Terminal, iTerm, …), not GeminiUsageBar's, and say so. To run them with GeminiUsageBar's own,
open the app through LaunchServices and read the output file:

```sh
open -W -n --stdout "$TMPDIR/gub.txt" -a /Applications/GeminiUsageBar.app --args --diagnose gemini
cat "$TMPDIR/gub.txt"
```

(`-n` starts a separate copy for the command even while the menu bar app runs; `-W` waits for it.)

Exit status: 0 on success, 1 when a check failed, 2 for invalid arguments. These exit with 2
instead of launching the app: an unknown or mistyped `--option`, two actions in one call, an
option given twice, a value on a flag that takes none (`--dark=yes`, `--version=1`), and a
modifier without its action or with another one (`--state data` alone,
`--render-icons x.png --state data`, `--diagnose --dark`). `--help` wins over everything else.

## Privacy & security

What is stored, and where:

| Data | Where |
|---|---|
| Settings (no secrets) | `~/Library/Preferences/com.kevin77688.GeminiUsageBar.plist` |
| Pasted cookie | your login Keychain — generic password, service `com.kevin77688.GeminiUsageBar` |
| In-app Google sign-in | the app's own WebKit data store (`~/Library/WebKit`, `~/Library/HTTPStorages`, keyed by the bundle id) |
| Browser cookies | not stored — read into memory on each refresh; the cookie database is copied to a private (0700) temporary folder for reading and deleted immediately |
| Last good data (no secrets): usage numbers, plan, **your Google account e-mail**, Antigravity quotas, service status, and which source, account index and browser profile the Gemini numbers came from | `~/Library/Application Support/GeminiUsageBar/snapshot.json` (readable only by you) |
| Notification bookkeeping (no secrets) | settings (which alerts already fired, per Google account and credential, for the last 8) |

What is sent, and where:

- **gemini.google.com** — the usage requests, with your Google cookies (the same requests the
  Usage page makes).
- **www.google.com/appsstatus** and **status.cloud.google.com** — public status feeds, no cookies.
- **accounts.google.com**, and the other Google hosts that Google's own pages load — in the
  sign-in window and, with *Sign in with Google*, in the hidden web view that reloads the usage
  page to refresh the session. No window is shown for that; when the session has expired, the
  hidden page ends up on accounts.google.com.
- **`agy`** talks to Google with its own login; the app only reads its output.

Nothing else: no analytics, no crash reporting, no update checks. Cookie values, Keychain secrets
and decrypted browser data are never logged, printed or written anywhere else, and never appear in
error messages.

**Sign Out** (Settings → Account) deletes the pasted cookie and removes *all* website data from the
app's private WebKit store, not just Google's: an identity provider's session from a work sign-in
goes too. It also forgets the chosen browser profile, the browser Safe Storage keys held in
memory and which Gemini usage alerts were already sent. The session stops being used at once;
a sign-in window you open meanwhile appears once the store is wiped. Your browsers' own cookies
and sessions are left alone.

The app is signed with the hardened runtime, so other programs can't inject code into it to borrow
its Keychain or Full Disk Access permissions. `agy` runs as its own responsible process, so it
doesn't inherit them either.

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
show an error whose button depends on the credential source: "Sign in again" (Sign in with
Google), "Paste New Cookie…" (pasted cookie) or "Retry" (browser cookies: sign in there first).
A browser that macOS keeps from the app shows "Open Privacy Settings…" (Full Disk Access) instead.
With the in-app sign-in the app first refreshes the session once in a hidden web view (after a
failed attempt, not again for 15 minutes). Antigravity comes from
`agy -p /usage --output-format json`; status from Google's `incidents.json` feeds. The full spec —
verified against live responses — is in [docs/DESIGN.md](docs/DESIGN.md).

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
