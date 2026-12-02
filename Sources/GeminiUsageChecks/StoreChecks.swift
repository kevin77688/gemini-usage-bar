import Foundation
import GeminiUsageCore

// Checks for the decisions behind UsageStore, its views and the CLI, kept in GeminiUsageCore
// (StoreRules, NotificationOwnerMemory, CommandLineRules) so they can be checked here: the reset
// rule every surface shares, the menu bar number, reruns after settings changes, the cached
// snapshot's identity gate, the account e-mail lookup, the agy lookup message, the per-account
// notification memory and the CLI's argument rules. Deterministic: fixed clocks, no network,
// no UserDefaults, no credentials.
enum StoreChecks {
    static func run(_ t: CheckRunner) {
        resetRule(t)
        menuBarFraction(t)
        settingsReruns(t)
        geminiIdentity(t)
        accountEmail(t)
        agyLookup(t)
        perAccountMemory(t)
        commandLine(t)
    }

    static let now = iso("2026-12-02T12:00:00Z")

    static func window(
        _ percent: Int?,
        id: String = "gemini.weekly",
        kind: UsageWindow.Kind = .weekly,
        resetsAt: Date? = iso("2026-12-05T08:00:00Z")
    ) -> UsageWindow {
        UsageWindow(id: id, title: kind == .weekly ? "Weekly limit" : "5-hour limit", kind: kind,
                    usedFraction: percent.map { Double($0) / 100 }, resetsAt: resetsAt)
    }

    static func gemini(fiveHour: UsageWindow?, weekly: UsageWindow?, email: String? = nil) -> GeminiAppUsage {
        GeminiAppUsage(fiveHour: fiveHour, weekly: weekly, accountEmail: email, fetchedAt: now, path: .graphQL)
    }

    // MARK: - Reset rule (menu bar, tooltip and rows agree)

    static func resetRule(_ t: CheckRunner) {
        t.suite("Store: reset rule") {
            let reset = now
            let phase = { (offset: TimeInterval) in
                StoreRules.resetPhase(of: window(96, resetsAt: reset), now: reset.addingTimeInterval(offset))
            }
            t.expectEqual(phase(-1), .current, "before the reset")
            t.expectEqual(phase(0), .resetting, "at the reset time the old usage stops counting")
            t.expectEqual(phase(StoreRules.resetGracePeriod), .resetting, "still resetting at the end of the grace period")
            t.expectEqual(phase(StoreRules.resetGracePeriod + 1), .awaitingData, "then waiting for new data")
            t.expectEqual(StoreRules.resetPhase(of: window(96, resetsAt: nil), now: now), .current, "unknown reset time")

            for offset: TimeInterval in [-60, -1, 0, 1, 60, 120, 121, 3600] {
                let shown = window(96, resetsAt: reset)
                let at = reset.addingTimeInterval(offset)
                let inMenuBar = StoreRules.menuBarFraction(metric: .weekly, gemini: gemini(fiveHour: nil, weekly: shown),
                                                           antigravityWindows: [], now: at) != nil
                // The tooltip says "weekly reset" and the rows grey the bar exactly when this is true.
                t.expectEqual(inMenuBar, !shown.hasReset(now: at), "menu bar and hasReset agree at \(offset) s")
                t.expectEqual(shown.isAwaitingDataAfterReset(now: at), offset > StoreRules.resetGracePeriod,
                              "waiting wording at \(offset) s")
            }

            let soon = now.addingTimeInterval(600)
            let later = now.addingTimeInterval(7200)
            t.expectEqual(StoreRules.nextReset(of: [window(10, resetsAt: later), window(20, resetsAt: soon),
                                                    window(30, resetsAt: now.addingTimeInterval(-5)), window(40, resetsAt: nil)],
                                               now: now), soon, "earliest reset ahead; past and unknown ones ignored")
            t.expectEqual(StoreRules.nextReset(of: [window(30, resetsAt: now)], now: now), nil, "a reset at `now` has happened")
            t.expectEqual(StoreRules.nextReset(of: [], now: now), nil)
        }
    }

    // MARK: - Menu bar number

    static func menuBarFraction(_ t: CheckRunner) {
        t.suite("Store: menu bar fraction") {
            let fraction = StoreRules.menuBarFraction
            let fiveHour = window(40, id: "gemini.fiveHour", kind: .fiveHour, resetsAt: now.addingTimeInterval(3600))
            let weekly = window(70)
            let usage = gemini(fiveHour: fiveHour, weekly: weekly)
            let agyFive = window(55, id: "antigravity.gemini-5h", kind: .fiveHour, resetsAt: now.addingTimeInterval(1800))
            let agyWeekly = window(85, id: "antigravity.gemini-weekly", kind: .weekly)
            let agyOther = window(95, id: "antigravity.claude-weekly", kind: .weekly, resetsAt: now.addingTimeInterval(-30))
            let agy = [agyFive, agyWeekly, agyOther]

            t.expectClose(fraction(.fiveHour, usage, agy, now), 0.4)
            t.expectClose(fraction(.weekly, usage, agy, now), 0.7)
            t.expectClose(fraction(.highest, usage, agy, now), 0.7)
            t.expectClose(fraction(.antigravity, usage, agy, now), 0.85, "Antigravity's highest window that hasn't reset")
            t.expectClose(fraction(.highest, nil, agy, now), 0.85, "Gemini app off: Antigravity's numbers")
            t.expectClose(fraction(.fiveHour, nil, agy, now), 0.55, "Antigravity's 5-hour windows only")
            t.expectClose(fraction(.weekly, nil, agy, now), 0.85, "a weekly window that has reset doesn't count")
            t.expectEqual(fraction(.highest, nil, [], now), nil, "no data: unknown")

            // The 5-hour window resets: within the grace period too, its number is gone (as in the tooltip).
            let afterReset = now.addingTimeInterval(3600 + 60)
            t.expectEqual(fraction(.fiveHour, usage, agy, afterReset), nil, "no fallback to another window")
            t.expectClose(fraction(.highest, usage, agy, afterReset), 0.7, "highest of the windows that still count")
            t.expectEqual(fraction(.highest, gemini(fiveHour: nil, weekly: nil), agy, now), nil,
                          "Gemini app on with data but no windows: not Antigravity's number")
            let unknownUsage = gemini(fiveHour: window(nil, id: "gemini.fiveHour", kind: .fiveHour), weekly: nil)
            t.expectEqual(fraction(.fiveHour, unknownUsage, agy, now), nil, "a window without a number")
        }
    }

    // MARK: - Reruns after settings changes

    static func settingsReruns(_ t: CheckRunner) {
        t.suite("Store: settings change reruns") {
            var passes = StoreRules.RefreshInputs()
            t.expect(passes.needsPass(for: "A"), "nothing fetched yet")
            t.expect(!passes.passStarted(with: "A"), "first pass: no earlier inputs")
            t.expect(!passes.needsPass(for: "A"), "same inputs: no-op change")
            t.expect(passes.needsPass(for: "B"), "other inputs")

            // A → B → A within the debounce; the pass for A finished while the settings said B.
            passes.passDropped()
            t.expect(passes.needsPass(for: "A"), "back at A: the dropped result needs a new pass (R2-5)")
            t.expect(!passes.passStarted(with: "A"), "same inputs as the dropped pass")
            t.expect(!passes.needsPass(for: "A"), "the new pass covers A")

            // A → B → A while the pass for A kept running and finished at A: its result counted.
            var running = StoreRules.RefreshInputs()
            running.passStarted(with: "A")
            t.expect(!running.needsPass(for: "A"), "no extra pass")
            t.expect(running.passStarted(with: "B"), "inputs changed: the previous error was about other settings")
            t.expect(running.needsPass(for: "A"))
        }
    }

    // MARK: - Identity and the cached snapshot

    static func geminiIdentity(_ t: CheckRunner) {
        t.suite("Store: Gemini identity and snapshot gate") {
            let identity = StoreRules.geminiCredentialIdentity
            t.expectEqual(identity("browser", 0, "chrome:Default"), "browser|0|chrome:Default",
                          "the format notification_gemini_owner_v1 has always stored")
            t.expectEqual(identity("webLogin", 2, nil), "webLogin|2")
            t.expectEqual(identity("browser", 1, ""), "browser|1|", "no profile chosen yet")
            t.expectEqual(StoreRules.geminiInputs(enabled: true, identity: "manual|0"), "on|manual|0")
            t.expectEqual(StoreRules.geminiInputs(enabled: false, identity: "manual|0"), "off|manual|0")

            t.expectEqual(StoreRules.credentialSource(ofIdentity: "browser|0|chrome:Default"), "browser")
            t.expectEqual(StoreRules.credentialSource(ofIdentity: "webLogin|1"), "webLogin")
            t.expectEqual(StoreRules.credential(ofIdentity: "browser|3|chrome:Default"), "browser|chrome:Default")
            t.expectEqual(StoreRules.credential(ofIdentity: "browser|0|chrome:Default"),
                          StoreRules.credential(ofIdentity: "browser|3|chrome:Default"), "account indexes share the credential")
            t.expect(StoreRules.credential(ofIdentity: "browser|0|chrome:Default") != StoreRules.credential(ofIdentity: "browser|0|arc:Default"))
            t.expectEqual(StoreRules.credential(ofIdentity: "webLogin|1"), "webLogin")
            t.expectEqual(StoreRules.credential(ofIdentity: "browser|0|odd|profile"), "browser|odd|profile", "a profile id with a bar")

            let restores = StoreRules.restoresGeminiSnapshot
            t.expect(restores(true, "on|webLogin|0", "on|webLogin|0"), "same credentials: shown")
            t.expect(!restores(true, "on|webLogin|0", "on|webLogin|1"), "another account: never shown")
            t.expect(!restores(true, nil, "on|webLogin|0"), "unknown identity (older snapshot)")
            t.expect(!restores(false, "on|webLogin|0", "on|webLogin|0"), "source off")
        }
    }

    // MARK: - Account e-mail

    static func accountEmail(_ t: CheckRunner) {
        t.suite("Store: account e-mail lookup") {
            typealias Lookup = StoreRules.EmailLookup
            let plan = StoreRules.planEmail
            let finished = StoreRules.emailLookupFinished
            let minute: TimeInterval = 60

            t.expectEqual(StoreRules.sessionChange(previous: nil, current: "a1"), .unknown)
            t.expectEqual(StoreRules.sessionChange(previous: "a1", current: "a1"), .same)
            t.expectEqual(StoreRules.sessionChange(previous: "a1", current: "b2"), .switched)

            // Launch: the snapshot's e-mail stays on screen while its session is verified (R2-6).
            let restored = Lookup(foundAt: now.addingTimeInterval(-3600))
            let launch = plan(false, .unknown, restored, now)
            t.expect(launch.keepsShownEmail, "restored e-mail kept until a lookup answers")
            t.expect(launch.looksUp, "unknown session: verified once")
            t.expect(!launch.lookup.isConfirmed)

            // The lookup fails: the e-mail stays, and the page isn't fetched on every refresh.
            let failed = finished(false, launch.lookup, now)
            t.expectEqual(failed.foundAt, restored.foundAt, "no stamp without an e-mail")
            t.expectEqual(failed.failedAt, now)
            let nextMinute = plan(false, .same, failed, now.addingTimeInterval(minute))
            t.expect(nextMinute.keepsShownEmail, "still shown")
            t.expect(!nextMinute.looksUp, "no retry a minute later")
            t.expect(plan(false, .same, failed, now.addingTimeInterval(StoreRules.emailRetryInterval)).looksUp,
                     "retried after the back-off, not after 6 h")

            // Found: confirmed, re-checked every 6 h.
            let found = finished(true, failed, now)
            t.expectEqual(found, Lookup(foundAt: now, failedAt: nil, isConfirmed: true))
            t.expect(!plan(false, .same, found, now.addingTimeInterval(5 * 3600)).looksUp, "confirmed: no lookup before 6 h")
            let recheck = plan(false, .same, found, now.addingTimeInterval(StoreRules.emailRecheckInterval))
            t.expect(recheck.looksUp && recheck.keepsShownEmail, "re-checked after 6 h, shown meanwhile")
            let recheckFailed = finished(false, recheck.lookup, now.addingTimeInterval(StoreRules.emailRecheckInterval))
            t.expect(recheckFailed.isConfirmed, "a failed re-check keeps the confirmed e-mail")
            t.expect(!plan(false, .same, recheckFailed, now.addingTimeInterval(StoreRules.emailRecheckInterval + minute)).looksUp,
                     "and backs off too")

            // Another session under the same settings: maybe another account.
            let switched = plan(false, .switched, found, now)
            t.expect(!switched.keepsShownEmail, "the previous session's e-mail is dropped")
            t.expect(switched.looksUp)
            t.expectEqual(switched.lookup, Lookup())
            let switchedBackoff = plan(false, .switched, Lookup(failedAt: now), now)
            t.expect(switchedBackoff.looksUp, "a new session ignores the old session's back-off")

            // The usage carries its own e-mail (HTML path): nothing to look up.
            let own = plan(true, .switched, Lookup(), now)
            t.expect(!own.keepsShownEmail && !own.looksUp)
            t.expectEqual(own.lookup, Lookup(foundAt: now, failedAt: nil, isConfirmed: true))

            // Data cleared (other account): no e-mail known, looked up at once.
            let cleared = plan(false, .unknown, Lookup(), now)
            t.expect(cleared.looksUp)
        }
    }

    // MARK: - agy lookup

    static func agyLookup(_ t: CheckRunner) {
        t.suite("Store: agy lookup message") {
            let intel = "agy at /usr/local/bin/agy is an Intel-only build, which would need Rosetta. Install the Apple silicon version of Antigravity."
            let specific = StoreRules.agyLookupFailure(UsageError.toolMissing(intel), customPath: nil)
            t.expectEqual(specific.error, .toolMissing(intel), "resolveBinary's own text is kept")
            t.expect(specific.isSpecific, "and explained even with auto-detect (R2-1)")

            let missing = UsageError.toolMissing(AntigravityClient.missingBinaryMessage)
            let auto = StoreRules.agyLookupFailure(missing, customPath: nil)
            t.expectEqual(auto.error, .toolMissing("Antigravity CLI (agy) not found."))
            t.expect(!auto.isSpecific, "plain 'not found' with auto-detect stays quiet")
            let custom = StoreRules.agyLookupFailure(missing, customPath: "/opt/agy")
            t.expectEqual(custom.error, .toolMissing("Antigravity CLI not found at /opt/agy."))
            t.expect(!custom.isSpecific)
            t.expectEqual(StoreRules.agyLookupFailure(CocoaError(.fileNoSuchFile), customPath: nil), auto, "other errors read as not found")

            let shows = StoreRules.showsAntigravitySection
            t.expect(shows(true, true, false, nil), "agy found")
            t.expect(shows(true, false, true, nil), "custom path: its error is shown")
            t.expect(shows(true, false, false, intel), "auto-detected Intel-only agy: shown with its reason")
            t.expect(!shows(true, false, false, nil), "auto-detect, nothing found: hidden")
            t.expect(!shows(false, true, true, intel), "source off")
        }
    }

    // MARK: - Per-account notification memory

    static func perAccountMemory(_ t: CheckRunner) {
        t.suite("Store: per-account notification memory") {
            typealias Memory = NotificationOwnerMemory.Memory
            typealias State = NotificationOwnerMemory.State
            let prefix = NotificationRules.geminiWindowPrefix
            let thresholds = [25, 50, 75, 90]
            let bind = { (state: State, owner: String) in NotificationOwnerMemory.bind(state, to: owner, windowPrefix: prefix) }
            func evaluate(_ state: inout State, _ percent: Int) -> [NotificationRules.UsageEvent] {
                let outcome = NotificationRules.evaluateUsage(windows: [window(percent)], memory: state.memory, thresholds: thresholds, now: now)
                state.memory = outcome.memory
                return outcome.events
            }
            let antigravity = NotificationRules.WindowMemory(notifiedThreshold: 50, peakPercent: 60, resetsAt: nil)
            let zeroWeekly = NotificationRules.WindowMemory(notifiedThreshold: 90, peakPercent: 93, resetsAt: iso("2026-12-05T08:00:00Z"))
            let zero = "browser|0|chrome:Default"
            let one = "browser|1|chrome:Default"
            let other = "browser|0|arc:Default"
            let web = "webLogin|0"

            // Upgrade from the single-owner storage: kept as the current owner's, no repeated alert.
            let upgraded = State(memory: ["gemini.weekly": zeroWeekly, "antigravity.gemini-weekly": antigravity], owner: zero, parked: [])
            var state = bind(upgraded, zero)
            t.expectEqual(state, upgraded, "same owner: untouched")
            t.expectEqual(evaluate(&state, 93), [], "account 0 at 93% after the upgrade: no repeat")
            let ownerless = State(memory: upgraded.memory, owner: nil, parked: [])
            t.expectEqual(bind(ownerless, zero).memory, upgraded.memory, "no owner stored yet: the memory is adopted")

            // 0 → 1 → 0 (CONC-2 / CORR-2).
            state = bind(state, one)
            t.expectEqual(state.owner, one)
            t.expectEqual(state.memory, ["antigravity.gemini-weekly": antigravity], "account 0's windows set aside, Antigravity's kept")
            t.expectEqual(state.parked, [NotificationOwnerMemory.Parked(owner: zero, windows: ["gemini.weekly": zeroWeekly])])
            t.expectEqual(evaluate(&state, 10), [], "account 1 at 10%: no false reset")
            t.expectEqual(evaluate(&state, 60), [.thresholdCrossed(window: window(60), threshold: 50, percent: 60)], "account 1's own alerts")
            state = bind(state, zero)
            t.expectEqual(state.memory["gemini.weekly"], zeroWeekly, "account 0's memory is back")
            t.expectEqual(state.parked.map(\.owner), [one])
            t.expectEqual(evaluate(&state, 93), [], "back on account 0 at 93%: its 90% alert isn't repeated")
            t.expectEqual(evaluate(&state, 10), [.limitReset(window: window(10), percent: 10)], "account 0's real reset is still announced")
            state = bind(state, one)
            t.expectEqual(evaluate(&state, 60), [], "account 1 at 60% again: no repeat")
            t.expectEqual(state.parked.map(\.owner), [], "account 0 had nothing left to remember after its reset")

            // At most `defaultLimit` owners, least recently used dropped first.
            var many = State(memory: [:], owner: nil, parked: [])
            for index in 0..<12 {
                many = bind(many, "manual|\(index)")
                _ = evaluate(&many, 30)
            }
            t.expectEqual(many.owner, "manual|11")
            t.expectEqual(many.parked.count, NotificationOwnerMemory.defaultLimit - 1)
            t.expectEqual(many.parked.first?.owner, "manual|10", "most recently used first")
            t.expectEqual(many.parked.last?.owner, "manual|4", "the oldest owners are gone")
            many = bind(many, "manual|6")
            t.expectEqual(many.parked.first?.owner, "manual|11")
            t.expectEqual(many.parked.count, NotificationOwnerMemory.defaultLimit - 1, "no duplicate entry for the returning owner")
            t.expect(!many.parked.contains { $0.owner == "manual|6" })
            t.expectEqual(evaluate(&many, 30), [], "manual|6 kept its memory")

            // Forgetting: a session change forgets every account of that credential, nothing else.
            var spread = State(memory: [:], owner: nil, parked: [])
            for owner in [zero, other, web, one] {
                spread = bind(spread, owner)
                _ = evaluate(&spread, 30)
            }
            spread.memory["antigravity.gemini-weekly"] = antigravity
            let changed = NotificationOwnerMemory.forget(spread, scope: .credential(ofIdentity: zero), windowPrefix: prefix)
            t.expectEqual(changed.owner, nil, "the current owner (account 1 of that profile) is forgotten")
            t.expectEqual(changed.memory, ["antigravity.gemini-weekly": antigravity])
            t.expectEqual(Set(changed.parked.map(\.owner)), [other, web], "another profile and another source are kept")
            var restarted = bind(changed, zero)
            t.expectEqual(evaluate(&restarted, 30), [.thresholdCrossed(window: window(30), threshold: 25, percent: 30)],
                          "a forgotten account starts over")
            let resignedIn = NotificationOwnerMemory.forget(spread, scope: .sources(["webLogin"]), windowPrefix: prefix)
            t.expectEqual(resignedIn.owner, one, "a new Google sign-in keeps the browser accounts")
            t.expectEqual(Set(resignedIn.parked.map(\.owner)), [zero, other])
            let signedOut = NotificationOwnerMemory.forget(spread, scope: .all, windowPrefix: prefix)
            t.expectEqual(signedOut, State(memory: ["antigravity.gemini-weekly": antigravity], owner: nil, parked: []))
            let unknownOwner = NotificationOwnerMemory.forget(ownerless, scope: .sources(["manual"]), windowPrefix: prefix)
            t.expectEqual(unknownOwner.memory, ["antigravity.gemini-weekly": antigravity], "memory of an unknown owner is always forgotten")

            // What is persisted: setting values and window memory, round-tripped as JSON.
            let data = try JSONEncoder().encode(spread.parked)
            t.expectEqual(try JSONDecoder().decode([NotificationOwnerMemory.Parked].self, from: data), spread.parked)
        }
    }

    // MARK: - Command line

    static func commandLine(_ t: CheckRunner) {
        t.suite("CLI: arguments") {
            typealias Action = CommandLineRules.Action
            let request = CommandLineRules.request
            func isInvalid(_ args: [String], containing text: String = "") -> Bool {
                if case .invalid(let message) = request(args) { return text.isEmpty || message.contains(text) }
                return false
            }

            t.expectEqual(request([]), .launch)
            t.expectEqual(request(["-psn_0_12345"]), .launch, "Finder's process serial number")
            t.expectEqual(request(["-NSDocumentRevisionsDebugMode", "YES", "-AppleLanguages", "(en)"]), .launch)
            t.expectEqual(request(["--help"]), .help)
            t.expectEqual(request(["-h", "--bogus"]), .help, "help wins")
            t.expectEqual(request(["--version"]), .run(.version))
            t.expectEqual(request(["--list-browsers", "-psn_0_1"]), .run(.listBrowsers))
            t.expectEqual(request(["--render-preview", "/tmp/p.png", "--dark", "--state", "error"]), .run(.renderPreview))
            t.expectEqual(request(["--render-preview=/tmp/p.png", "--state=incident"]), .run(.renderPreview))
            t.expectEqual(request(["--render-icons", "/tmp/i.png", "--dark"]), .run(.renderIcons))
            t.expectEqual(request(["--diagnose"]), .run(.diagnose))
            t.expectEqual(request(["--diagnose", "gemini"]), .run(.diagnose))

            t.expect(isInvalid(["--bogus"], containing: "Unknown option --bogus"))
            t.expect(isInvalid(["--render-icons", "/tmp/i.png", "--state", "data"], containing: "--state doesn't work with --render-icons"),
                     "R2-15: a modifier of another action exits 2")
            t.expect(isInvalid(["--state", "incident"], containing: "--state only works with --render-preview"), "modifier without its action")
            t.expect(isInvalid(["--dark"], containing: "only works with --render-preview or --render-icons"))
            t.expect(isInvalid(["--version", "--state", "data"]))
            t.expect(isInvalid(["--render-preview", "/tmp/p.png", "--diagnose"], containing: "can't be used together"), "two actions")
            t.expect(isInvalid(["--diagnose", "gemini", "--diagnose", "status"], containing: "more than once"))
            t.expect(isInvalid(["--render-preview", "/tmp/p.png", "--dark", "--dark"], containing: "more than once"))
            t.expect(isInvalid(["--version=1"], containing: "Unexpected argument --version=1"), "a flag that takes no value")
            t.expect(isInvalid(["--render-icons", "/tmp/i.png", "--dark=yes"]))
            t.expect(isInvalid(["--help=1"]))

            // Every action/modifier pair: allowed exactly where the help text lists it.
            for action in Action.allCases {
                let actionArgs = action.takesValue ? [action.rawValue, "x"] : [action.rawValue]
                for modifier in CommandLineRules.Modifier.allCases {
                    let modifierArgs = modifier.takesValue ? [modifier.rawValue, "data"] : [modifier.rawValue]
                    let allowed = modifier.actions.contains(action)
                    t.expectEqual(request(actionArgs + modifierArgs) == .run(action), allowed, "\(action.rawValue) \(modifier.rawValue)")
                    t.expectEqual(request(modifierArgs + actionArgs) == .run(action), allowed, "\(modifier.rawValue) first")
                }
            }

            let value = CommandLineRules.value
            t.expectEqual(value("--state", ["--render-preview", "p.png", "--state", "error"]), "error")
            t.expectEqual(value("--state", ["--state=error"]), "error")
            t.expectEqual(value("--state", ["--state="]), nil)
            t.expectEqual(value("--state", ["--state", "--dark"]), nil, "the next option is not a value")
            t.expectEqual(value("--state", ["--render-preview"]), nil)
            t.expectEqual(CommandLineRules.optionName("--state=error"), "--state")
        }

        t.suite("CLI: diagnose redaction") {
            let masked = CommandLineRules.maskedEmail
            t.expectEqual(masked("someone.fake@example.com"), "s•••@example.com")
            t.expect(!masked("someone.fake@example.com").contains("omeone"), "the local part is hidden")
            t.expectEqual(masked("not-an-address"), "(hidden)")
            t.expectEqual(masked("@example.com"), "(hidden)")
            t.expectEqual(masked(""), "(hidden)")
        }
    }
}
