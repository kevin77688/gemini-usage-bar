import Foundation
import GeminiUsageCore

// Checks for the decisions and the async wiring behind UsageStore, its views and the CLI, kept in
// GeminiUsageCore (StoreRules, StoreWiring, NotificationOwnerMemory, CommandLineRules) so they can
// be checked here: the reset rule every surface shares, the menu bar number, reruns after settings
// changes, the refresh gate (credentials epoch, inputs, cancellation), a Gemini pass with a change
// injected at each of its awaits, the cached snapshot's identity gate, the account e-mail lookup,
// the agy lookup message, the per-account notification memory and the order of the Gemini
// notification step, the reset timer on a fake clock, and the CLI's argument rules.
// Deterministic: fake clocks and fake steps, no network, no UserDefaults, no credentials.
enum StoreChecks {
    static func run(_ t: CheckRunner) {
        resetRule(t)
        resetTimer(t)
        menuBarFraction(t)
        settingsReruns(t)
        refreshGate(t)
        geminiPass(t)
        geminiIdentity(t)
        accountEmail(t)
        agyLookup(t)
        perAccountMemory(t)
        geminiNotificationStep(t)
        browserProfileScans(t)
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
                let inMenuBar = StoreRules.menuBarFraction(source: .geminiApp, window: .weekly,
                                                           gemini: gemini(fiveHour: nil, weekly: shown),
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

    // MARK: - Reset timer (fake clock)

    static func resetTimer(_ t: CheckRunner) {
        t.suite("Store: reset timer") {
            MainActor.assumeIsolated {
                let delay = StoreRules.resetRefreshDelay
                let fiveHourReset = now.addingTimeInterval(600)
                let weeklyReset = now.addingTimeInterval(7200)
                let clock = FakeTimers(now: now)
                let log = ResetLog()
                let timer = log.timer(clock)
                log.windows = [
                    window(40, id: "gemini.fiveHour", kind: .fiveHour, resetsAt: fiveHourReset),
                    window(70, resetsAt: weeklyReset),
                    window(95, id: "antigravity.claude-weekly", resetsAt: now.addingTimeInterval(-5)),
                    window(10, id: "antigravity.gemini-weekly", resetsAt: nil),
                ]
                timer.arm()
                t.expectEqual(timer.armedReset, fiveHourReset, "armed for the earliest reset ahead")
                t.expectEqual(clock.pending, [fiveHourReset], "one timer; past and unknown resets ignored")
                timer.arm()
                t.expectEqual(clock.pending, [fiveHourReset], "re-arming replaces the timer")

                clock.advance(to: fiveHourReset.addingTimeInterval(-1))
                t.expectEqual(log.renders, [], "nothing before the reset")
                clock.advance(to: fiveHourReset)
                t.expectEqual(log.renders, [fiveHourReset], "at the reset time the surfaces re-render (the window stops counting)")
                t.expectEqual(log.refreshes, [], "no refresh at the reset itself")
                t.expectEqual(timer.pendingRefresh, fiveHourReset.addingTimeInterval(delay))
                t.expectEqual(timer.armedReset, weeklyReset, "the next reset is armed, not the one that passed")
                t.expectEqual(clock.pending, [fiveHourReset.addingTimeInterval(delay), weeklyReset])
                clock.advance(to: fiveHourReset.addingTimeInterval(delay - 1))
                t.expectEqual(log.refreshes, [])
                clock.advance(to: fiveHourReset.addingTimeInterval(delay))
                t.expectEqual(log.refreshes, [fiveHourReset.addingTimeInterval(delay)], "new numbers fetched 30 s after the reset")
                t.expectEqual(timer.pendingRefresh, nil)
                t.expectEqual(log.renders.count, 1, "the refresh doesn't re-render by itself")

                // The refresh brought the window's next reset: armed again, still one timer.
                log.windows[0] = window(3, id: "gemini.fiveHour", kind: .fiveHour, resetsAt: fiveHourReset.addingTimeInterval(5 * 3600))
                timer.arm()
                t.expectEqual(clock.pending, [weeklyReset])
                timer.stop()
                t.expectEqual(clock.pending, [], "stopped: no timers")
                clock.advance(to: weeklyReset.addingTimeInterval(3600))
                t.expectEqual(log.renders.count, 1)
                t.expectEqual(log.refreshes.count, 1)
            }
            MainActor.assumeIsolated {
                // Resets 10 s apart: a re-render at each, one refresh 30 s after the later one.
                let first = now.addingTimeInterval(60)
                let clock = FakeTimers(now: now)
                let log = ResetLog()
                let timer = log.timer(clock)
                log.windows = [window(80, id: "gemini.fiveHour", kind: .fiveHour, resetsAt: first),
                               window(90, id: "antigravity.gemini-5h", kind: .fiveHour, resetsAt: first.addingTimeInterval(10))]
                timer.arm()
                clock.advance(to: first.addingTimeInterval(3600))
                t.expectEqual(log.renders, [first, first.addingTimeInterval(10)])
                t.expectEqual(log.refreshes, [first.addingTimeInterval(10 + StoreRules.resetRefreshDelay)])
                t.expectEqual(clock.pending, [])
            }
            MainActor.assumeIsolated {
                // The timer fires a hair early by the clock: the reset that fired isn't armed again.
                let reset = now.addingTimeInterval(60)
                let clock = FakeTimers(now: now)
                clock.firingOffset = -0.5
                let log = ResetLog()
                let timer = log.timer(clock)
                log.windows = [window(80, resetsAt: reset)]
                timer.arm()
                clock.advance(to: reset)
                t.expectEqual(log.renders.count, 1, "one re-render")
                t.expectEqual(timer.armedReset, nil, "nothing left to arm")
                t.expectEqual(timer.pendingRefresh, reset.addingTimeInterval(StoreRules.resetRefreshDelay),
                              "the refresh counts from the reset time")
            }
            MainActor.assumeIsolated {
                // The Mac slept through the reset: the timer fires on wake, the refresh follows 30 s later.
                let reset = now.addingTimeInterval(60)
                let wake = reset.addingTimeInterval(3600)
                let clock = FakeTimers(now: now)
                clock.firingOffset = 3600
                let log = ResetLog()
                let timer = log.timer(clock)
                log.windows = [window(80, resetsAt: reset)]
                timer.arm()
                clock.advance(to: reset)
                t.expectEqual(log.renders, [wake])
                t.expectEqual(timer.pendingRefresh, wake.addingTimeInterval(StoreRules.resetRefreshDelay))
            }
        }
    }

    // MARK: - Menu bar number

    static func menuBarFraction(_ t: CheckRunner) {
        t.suite("Store: menu bar fraction") {
            func fraction(
                _ window: StoreRules.MenuBarWindow, _ gemini: GeminiAppUsage?, _ agy: [UsageWindow], _ at: Date,
                from source: StoreRules.MenuBarSource = .geminiApp
            ) -> Double? {
                StoreRules.menuBarFraction(source: source, window: window, gemini: gemini, antigravityWindows: agy, now: at)
            }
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

            // From Antigravity: its numbers even while the Gemini app has data, the chosen kind only.
            t.expectClose(fraction(.highest, usage, agy, now, from: .antigravity), 0.85,
                          "Antigravity's highest window that hasn't reset (v1.0.0's \"Antigravity\")")
            t.expectClose(fraction(.fiveHour, usage, agy, now, from: .antigravity), 0.55,
                          "Antigravity 5-hour, not the Gemini app's 40% nor Antigravity's weekly 85%")
            t.expectClose(fraction(.weekly, usage, agy, now, from: .antigravity), 0.85)
            let agyClaudeFive = window(62, id: "antigravity.3p-5h", kind: .fiveHour, resetsAt: now.addingTimeInterval(900))
            t.expectClose(fraction(.fiveHour, usage, agy + [agyClaudeFive], now, from: .antigravity), 0.62,
                          "the busier of the model groups' 5-hour windows")
            t.expectEqual(fraction(.fiveHour, usage, [], now, from: .antigravity), nil,
                          "agy unavailable: unknown, never the Gemini app's number")
            t.expectEqual(fraction(.fiveHour, usage, [agyWeekly], now, from: .antigravity), nil,
                          "no 5-hour window from agy: not its weekly number")
            let agyFiveReset = now.addingTimeInterval(1800 + 1)
            t.expectEqual(fraction(.fiveHour, usage, agy, agyFiveReset, from: .antigravity), nil,
                          "Antigravity's 5-hour window has reset: unknown until agy reports again")
        }

        t.suite("Store: stored menu bar choice") {
            func choice(_ window: String?, _ source: String?) -> StoreRules.MenuBarChoice {
                StoreRules.menuBarChoice(storedWindow: window, storedSource: source)
            }
            t.expectEqual(choice(nil, nil), StoreRules.MenuBarChoice(source: .geminiApp, window: .highest),
                          "fresh install: Gemini app, highest")
            t.expectEqual(choice("fiveHour", nil), StoreRules.MenuBarChoice(source: .geminiApp, window: .fiveHour),
                          "v1.0.0 5-hour stays the Gemini app's 5-hour")
            t.expectEqual(choice("weekly", nil), StoreRules.MenuBarChoice(source: .geminiApp, window: .weekly))
            t.expectEqual(choice("highest", nil), StoreRules.MenuBarChoice(source: .geminiApp, window: .highest))
            t.expectEqual(choice("antigravity", nil),
                          StoreRules.MenuBarChoice(source: .antigravity, window: .highest, migrated: true),
                          "v1.0.0 \"Antigravity\": its highest window, written back")
            t.expectEqual(choice("antigravity", "geminiApp"),
                          StoreRules.MenuBarChoice(source: .geminiApp, window: .highest, migrated: true),
                          "a stored source wins; the window is still rewritten")
            t.expectEqual(choice("fiveHour", "antigravity"), StoreRules.MenuBarChoice(source: .antigravity, window: .fiveHour),
                          "Antigravity 5-hour")
            t.expectEqual(choice("bogus", "bogus"), StoreRules.MenuBarChoice(source: .geminiApp, window: .highest),
                          "unknown values: defaults, nothing to write back")
            t.expectEqual(choice("", ""), StoreRules.MenuBarChoice(source: .geminiApp, window: .highest))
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

    // MARK: - Refresh gate

    static func refreshGate(_ t: CheckRunner) {
        t.suite("Store: refresh gate (credentials, inputs, cancellation)") {
            MainActor.assumeIsolated {
                let settings = FakeInputs("on|webLogin|0")
                let gate = RefreshGate { settings.value }
                t.expect(gate.needsPass, "nothing fetched yet")
                let (first, changed) = gate.begin()
                t.expect(!changed, "first pass: no earlier inputs")
                t.expectEqual(first.inputs, "on|webLogin|0")
                t.expect(gate.isCurrent(first))
                t.expect(gate.keeps(first))
                t.expect(!gate.needsPass, "same inputs: a no-op change")

                // New credentials under unchanged settings (a pasted cookie, a new sign-in).
                gate.credentialsReplaced()
                t.expect(!gate.isCurrent(first), "a pass started before new credentials is stale")
                t.expect(!gate.keeps(first))
                t.expect(gate.needsPass, "its dropped result is recorded")
                let (second, sameInputs) = gate.begin()
                t.expect(!sameInputs)
                t.expect(gate.keeps(second), "a pass started after them counts")
                t.expect(!gate.needsPass)

                // Other settings.
                settings.value = "on|webLogin|1"
                t.expect(!gate.isCurrent(second), "other account: stale")
                t.expect(gate.needsPass)
                settings.value = "on|webLogin|0"
                t.expect(gate.isCurrent(second), "changed and back before the await returned: the result is still A's")
                settings.value = "off|webLogin|0"
                t.expect(!gate.keeps(second), "source turned off: stale")
                settings.value = "on|webLogin|0"
                t.expect(gate.needsPass, "back at A after A's result was dropped: a new pass (R2-5)")
                let (third, changedBack) = gate.begin()
                t.expect(!changedBack, "same inputs as the dropped pass")
                t.expect(gate.keeps(third))
            }

            let stepped = onMainActor { () -> [String] in
                var log: [String] = []
                let settings = FakeInputs("A")
                let gate = RefreshGate { settings.value }
                let (ticket, _) = gate.begin()
                func outcome(_ operation: () async -> String) async -> String {
                    (try? await gate.step(ticket, operation)) ?? "dropped"
                }
                log.append(await outcome { await Task.yield(); return "kept" })
                log.append(await outcome { settings.value = "B"; await Task.yield(); return "B's" })
                log.append(gate.needsPass ? "rerun B" : "no rerun")
                settings.value = "A"
                log.append(gate.needsPass ? "rerun A" : "no rerun")
                let (fresh, _) = gate.begin()
                log.append((try? await gate.step(fresh) { () async -> String in
                    gate.credentialsReplaced()
                    return "old credentials"
                }) ?? "dropped")
                let (latest, _) = gate.begin()
                log.append((try? await gate.step(latest) { () async -> String in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return "cancelled"
                }) ?? "dropped")
                return log
            }
            t.expectEqual(stepped, ["kept", "dropped", "rerun B", "rerun A", "dropped", "dropped"],
                          "step: the gate after the await (inputs, credentials, cancellation)")
        }
    }

    // MARK: - Gemini app pass (a change at every await)

    static func geminiPass(_ t: CheckRunner) {
        t.suite("Store: Gemini pass drops what follows a change at any await") {
            typealias App = FakeGeminiApp
            let usage = gemini(fiveHour: nil, weekly: window(40))
            let signedOut = UsageError.signedOut("Sign in again.")
            let email = App.pageEmailFixture
            let scenarios: [PassScenario] = [
                PassScenario("usage, then the e-mail", setup: { $0.answers = [.success(usage)] },
                             awaits: ["resolve", "fetch(first)", "lookUp(first)"],
                             effects: ["started", "usage(first)", "email(\(email))"]),
                PassScenario("usage, no e-mail lookup due", setup: { $0.answers = [.success(usage)]; $0.looksUpEmail = false },
                             awaits: ["resolve", "fetch(first)"],
                             effects: ["started", "usage(first)"]),
                PassScenario("no credentials", setup: { $0.resolved = .failure(.notConfigured) },
                             awaits: ["resolve"],
                             effects: ["started", "error(\(UsageError.notConfigured))"]),
                PassScenario("fetch fails", setup: { $0.answers = [.failure(.rateLimited)] },
                             awaits: ["resolve", "fetch(first)"],
                             effects: ["started", "error(\(UsageError.rateLimited))"]),
                PassScenario("signed out, no web session to renew", setup: { $0.answers = [.failure(signedOut)] },
                             awaits: ["resolve", "fetch(first)"],
                             effects: ["started", "error(\(signedOut))"]),
                PassScenario("signed out, web session renewed", setup: {
                    $0.recoversWebSession = true
                    $0.answers = [.failure(signedOut), .success(usage)]
                }, awaits: ["resolve", "fetch(first)", "renew", "renewed", "fetch(renewed)", "lookUp(renewed)"],
                   effects: ["started", "recovery(true)", "usage(renewed)", "email(\(email))"]),
                PassScenario("signed out, renewal fails", setup: {
                    $0.recoversWebSession = true
                    $0.renews = false
                    $0.answers = [.failure(signedOut)]
                }, awaits: ["resolve", "fetch(first)", "renew"],
                   effects: ["started", "recovery(false)", "error(\(signedOut))"]),
                PassScenario("signed out, renewed without cookies", setup: {
                    $0.recoversWebSession = true
                    $0.renewed = nil
                    $0.answers = [.failure(signedOut)]
                }, awaits: ["resolve", "fetch(first)", "renew", "renewed"],
                   effects: ["started", "recovery(false)", "error(\(signedOut))"]),
                PassScenario("signed out, still signed out after renewal", setup: {
                    $0.recoversWebSession = true
                    $0.answers = [.failure(signedOut), .failure(signedOut)]
                }, awaits: ["resolve", "fetch(first)", "renew", "renewed", "fetch(renewed)"],
                   effects: ["started", "recovery(false)", "error(\(signedOut))"]),
                PassScenario("source off", setup: { $0.sourceOn = false }, awaits: [], effects: ["started"]),
            ]

            let results = onMainActor { () -> [PassScenario.Outcome] in
                var results: [PassScenario.Outcome] = []
                for scenario in scenarios {
                    results.append(await scenario.run(interruption: nil))
                    for index in scenario.awaits.indices {
                        for change in App.Change.allCases {
                            results.append(await scenario.run(interruption: (index, change)))
                        }
                    }
                }
                return results
            }
            guard let results else {
                t.expect(false, "the passes didn't finish")
                return
            }
            let expectedRuns = scenarios.reduce(0) { $0 + 1 + $1.awaits.count * App.Change.allCases.count }
            t.expectEqual(results.count, expectedRuns)
            for result in results {
                let scenario = result.scenario
                guard let interruption = result.interruption else {
                    t.expectEqual(result.awaits, scenario.awaits, "\(scenario.name): steps")
                    t.expectEqual(result.effects, scenario.effects, "\(scenario.name): effects")
                    t.expect(!result.needsPass, "\(scenario.name): a pass that finished needs no rerun")
                    continue
                }
                let place = "\(scenario.name), \(interruption.change) at \(scenario.awaits[interruption.at])"
                // The gate follows every await: nothing reaches the screen after the change, and
                // nothing else is awaited.
                t.expectEqual(result.lateEffects, [], "\(place): nothing shown after the change")
                t.expectEqual(result.awaits, Array(scenario.awaits.prefix(interruption.at + 1)), "\(place): the pass stops")
                t.expect(scenario.effects.starts(with: result.effects), "\(place): only what was shown before the change")
                t.expect(result.needsPass, "\(place): the dropped result is recorded, so A → B → A reruns")
            }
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
            typealias Shown = StoreRules.ShownEmail
            let plan = StoreRules.planEmail
            let finished = StoreRules.emailLookupFinished
            let minute: TimeInterval = 60
            let retry = StoreRules.emailRetryInterval
            let recheckAfter = StoreRules.emailRecheckInterval
            let alice = "alice.fake@example.com"
            let bob = "bob.fake@example.com"

            t.expectEqual(StoreRules.sessionChange(previous: nil, current: "a1"), .unknown)
            t.expectEqual(StoreRules.sessionChange(previous: "a1", current: "a1"), .same)
            t.expectEqual(StoreRules.sessionChange(previous: "a1", current: "b2"), .switched)

            // Launch: Alice's e-mail comes back with the numbers it was saved with, and is saved
            // with them as is (a launch while offline keeps it).
            let restored = Lookup(foundAt: now.addingTimeInterval(-3600))
            t.expectEqual(restored.standing, .unverified)
            t.expect(restored.savesEmail, "the restored pair is kept in the snapshot")

            // The first fresh numbers: their session can't be compared with Alice's (R2-6).
            let launch = plan(nil, alice, .unknown, restored, now)
            t.expectEqual(launch.email, alice, "kept while its lookup runs")
            t.expect(launch.looksUp, "verified at once")
            t.expectEqual(launch.lookup.standing, .provisional)
            t.expect(!launch.lookup.savesEmail, "never saved with the new numbers")

            // The lookup confirms it, or finds whoever is signed in now.
            t.expectEqual(finished("  \(alice)\n", alice, launch.lookup, now),
                          Shown(email: alice, lookup: Lookup(foundAt: now, standing: .confirmed)))
            t.expectEqual(finished(bob, alice, launch.lookup, now).email, bob, "Bob signed in meanwhile: his e-mail")

            // Alice signed out and Bob in while the app wasn't running, and the lookup finds no
            // e-mail (offline, rate limited, page changed): Alice's e-mail must not label Bob's
            // numbers, on screen or in the snapshot (R2 regression).
            let unverified = finished(nil, alice, launch.lookup, now)
            t.expectEqual(unverified, Shown(email: nil, lookup: Lookup(failedAt: now)), "an unconfirmed e-mail goes")
            t.expectEqual(finished(" ", alice, launch.lookup, now).email, nil, "a blank e-mail is none")
            let nextMinute = plan(nil, unverified.email, .same, unverified.lookup, now.addingTimeInterval(minute))
            t.expectEqual(nextMinute.email, nil, "it doesn't come back")
            t.expect(!nextMinute.looksUp, "no retry a minute later")
            let retried = plan(nil, nil, .same, unverified.lookup, now.addingTimeInterval(retry))
            t.expect(retried.looksUp, "retried after the back-off, not after 6 h")
            t.expectEqual(finished(bob, nil, retried.lookup, now.addingTimeInterval(retry)).lookup.standing, .confirmed)
            t.expectEqual(finished(nil, nil, retried.lookup, now.addingTimeInterval(retry)).lookup,
                          Lookup(failedAt: now.addingTimeInterval(retry)), "a failed retry backs off again")

            // A provisional e-mail whose lookup was dropped (settings changed and back meanwhile):
            // the next numbers keep it only while a lookup runs.
            let again = plan(nil, alice, .same, launch.lookup, now.addingTimeInterval(minute))
            t.expectEqual(again.email, alice)
            t.expect(again.looksUp)
            t.expectEqual(again.lookup.standing, .provisional)
            let backedOff = plan(nil, alice, .unknown, Lookup(failedAt: now), now.addingTimeInterval(minute))
            t.expectEqual(backedOff, StoreRules.EmailPlan(email: nil, looksUp: false, lookup: Lookup(failedAt: now)),
                          "an e-mail that can't be checked now isn't shown")

            // Confirmed: kept and saved, re-checked every 6 h.
            let found = Lookup(foundAt: now, standing: .confirmed)
            t.expect(found.savesEmail)
            let fiveHours = plan(nil, alice, .same, found, now.addingTimeInterval(5 * 3600))
            t.expectEqual(fiveHours.email, alice)
            t.expect(!fiveHours.looksUp, "confirmed: no lookup before 6 h")
            let recheck = plan(nil, alice, .same, found, now.addingTimeInterval(recheckAfter))
            t.expect(recheck.looksUp, "re-checked after 6 h")
            t.expectEqual(recheck.email, alice, "shown meanwhile")
            let recheckFailed = finished(nil, alice, recheck.lookup, now.addingTimeInterval(recheckAfter))
            t.expectEqual(recheckFailed.email, alice, "a failed re-check under the same session keeps the confirmed e-mail")
            t.expect(recheckFailed.lookup.isConfirmed)
            t.expect(!plan(nil, alice, .same, recheckFailed.lookup, now.addingTimeInterval(recheckAfter + minute)).looksUp,
                     "and backs off too")
            let confirmedUnknown = plan(nil, alice, .unknown, found, now)
            t.expectEqual(confirmedUnknown.lookup.standing, .provisional, "with no session to compare, even a confirmed e-mail is checked again")

            // Another session under the same settings: maybe another account.
            let switched = plan(nil, alice, .switched, found, now)
            t.expectEqual(switched, StoreRules.EmailPlan(email: nil, looksUp: true, lookup: Lookup()),
                          "the previous session's e-mail is dropped and looked up again")
            t.expect(plan(nil, nil, .switched, Lookup(failedAt: now), now).looksUp, "a new session ignores the old session's back-off")

            // The usage carries its own e-mail (HTML path): nothing to look up.
            t.expectEqual(plan(" \(bob)", alice, .unknown, restored, now),
                          StoreRules.EmailPlan(email: bob, looksUp: false, lookup: Lookup(foundAt: now, standing: .confirmed)))

            // Data cleared (other account): no e-mail known, looked up at once.
            let cleared = plan(nil, nil, .unknown, Lookup(), now)
            t.expect(cleared.looksUp)
            t.expectEqual(cleared.email, nil)
            t.expectEqual(cleared.lookup.standing, .unverified)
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

    /// `NotificationManager.evaluateGemini` is this one function: the store can't evaluate one
    /// account's usage before binding it, or before forgetting what a session change invalidated.
    static func geminiNotificationStep(_ t: CheckRunner) {
        t.suite("Store: Gemini notification step (forget, bind, evaluate)") {
            typealias State = NotificationOwnerMemory.State
            let zero = "browser|0|chrome:Default"
            let one = "browser|1|chrome:Default"
            let antigravity = NotificationRules.WindowMemory(notifiedThreshold: 50, peakPercent: 60, resetsAt: nil)
            func step(_ state: State, _ percent: Int?, owner: String, forgetting scope: NotificationOwnerMemory.Scope? = nil)
                -> (state: State, events: [NotificationRules.UsageEvent]) {
                NotificationOwnerMemory.evaluate(
                    state,
                    windows: percent.map { [window($0)] } ?? [],
                    owner: owner,
                    forgetting: scope,
                    thresholds: [25, 50, 75, 90],
                    now: now,
                    windowPrefix: NotificationRules.geminiWindowPrefix
                )
            }
            let crossed90 = NotificationRules.UsageEvent.thresholdCrossed(window: window(93), threshold: 90, percent: 93)

            var outcome = step(State(memory: ["antigravity.gemini-weekly": antigravity], owner: nil, parked: []), 93, owner: zero)
            t.expectEqual(outcome.events, [crossed90])
            outcome = step(outcome.state, 10, owner: one)
            t.expectEqual(outcome.events, [], "account 1 at 10% right after account 0 at 93%: bound first, no false 'limit reset'")
            t.expectEqual(outcome.state.owner, one)
            outcome = step(outcome.state, 93, owner: zero)
            t.expectEqual(outcome.events, [], "back on account 0 at 93%: its alert isn't repeated")
            t.expectEqual(outcome.state.memory["antigravity.gemini-weekly"], antigravity, "other sources' memory untouched")

            // The browser's session changed: forgotten before the evaluation, so the account starts over.
            outcome = step(outcome.state, 93, owner: zero, forgetting: .credential(ofIdentity: zero))
            t.expectEqual(outcome.events, [crossed90], "a new session's usage is announced afresh")
            t.expect(!outcome.state.parked.contains { $0.owner == one }, "account 1 of the same profile is forgotten too")

            // No windows (a plan without limits): still bound, nothing announced.
            let empty = step(outcome.state, nil, owner: one)
            t.expectEqual(empty.events, [])
            t.expectEqual(empty.state.owner, one)
            t.expectEqual(empty.state.parked.first?.owner, zero, "account 0's memory set aside")
        }
    }

    // MARK: - Browser profiles and Full Disk Access

    static func browserProfileScans(_ t: CheckRunner) {
        let chromeFlagged = BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Default", needsFullDiskAccess: true)
        let placeholder = BrowserProfile(browser: .firefox, profileID: BrowserProfile.firefoxDefaultProfileID, displayName: "Firefox — default profile", needsFullDiskAccess: true)
        let safari = BrowserProfile(browser: .safari, profileID: "default", displayName: "Safari", needsFullDiskAccess: true)
        let chrome = BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Work (Default)")
        let chromeOther = BrowserProfile(browser: .chrome, profileID: "Profile 1", displayName: "Google Chrome — Personal (Profile 1)")
        let firefox = BrowserProfile(browser: .firefox, profileID: "abcd1234.default-release", displayName: "Firefox — default-release")
        // What macOS 27 lists for an app without Full Disk Access, and after the grant.
        let protected = [chromeFlagged, placeholder, safari]
        let granted = [chrome, chromeOther, firefox, safari]
        let denied = UsageError.permissionDenied("GeminiUsageBar can't read Firefox's profiles. …")

        t.suite("Store: browser profile scan outcome") {
            typealias Outcome = StoreRules.ProfileScanOutcome
            func scan(latest: Bool = true, _ previous: [BrowserProfile], _ scanned: [BrowserProfile], browser: Bool = true, error: UsageError?) -> Outcome {
                StoreRules.profileScanFinished(isLatestScan: latest, previous: previous, scanned: scanned, usesBrowserCookies: browser, geminiError: error)
            }
            t.expectEqual(scan(protected, granted, error: denied), Outcome(publishes: true, rerunsRefresh: true),
                          "granted while the last read failed for lack of access: read again")
            t.expectEqual(scan([], protected, error: nil), Outcome(publishes: true, rerunsRefresh: false), "the first scan after launch")
            t.expectEqual(scan([], protected, error: denied), Outcome(publishes: true, rerunsRefresh: false), "nothing was granted")
            t.expectEqual(scan(granted, protected, error: nil), Outcome(publishes: true, rerunsRefresh: false),
                          "revoked: the next refresh says so; no extra read")
            t.expectEqual(scan(granted, protected, error: denied), Outcome(publishes: true, rerunsRefresh: false),
                          "revoked after a failure: still no extra read")
            let hiddenChrome = [chromeFlagged, safari]
            t.expectEqual(scan(hiddenChrome, [chrome, chromeOther, safari], error: denied), Outcome(publishes: true, rerunsRefresh: true),
                          "granted with a hidden saved profile (Profile 1): Default's flag lifted")
            t.expectEqual(scan([placeholder, safari], [firefox, safari], error: denied), Outcome(publishes: true, rerunsRefresh: true),
                          "granted: the Firefox placeholder gives way to the real profiles")
            t.expectEqual(scan(protected, protected, error: denied), Outcome(publishes: false, rerunsRefresh: false),
                          "unchanged: nothing published, nothing read")
            t.expectEqual(scan(latest: false, protected, granted, error: denied), Outcome(publishes: false, rerunsRefresh: false),
                          "an older scan finishing late is dropped")
            t.expectEqual(scan(protected, granted, browser: false, error: denied), Outcome(publishes: true, rerunsRefresh: false),
                          "another credential source: browser cookies aren't read")
            t.expectEqual(scan(protected, granted, error: .signedOut("Sign in again.")), Outcome(publishes: true, rerunsRefresh: false),
                          "an error access doesn't fix: no re-read (for Chromium, a Keychain read)")
            t.expectEqual(scan(protected, granted, error: nil), Outcome(publishes: true, rerunsRefresh: false), "no error, no re-read")
            t.expectEqual(scan([chrome, safari], [chrome, firefox, safari], error: denied), Outcome(publishes: true, rerunsRefresh: false),
                          "a browser installed since, same flags: no re-read")
            let renamed = BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Home (Default)")
            t.expectEqual(scan([chrome, safari], [renamed, safari], error: nil), Outcome(publishes: true, rerunsRefresh: false), "a renamed profile is published")
        }

        t.suite("Store: when the popover re-scans browsers") {
            t.expect(StoreRules.rescansBrowsersOnPopoverOpen(usesBrowserCookies: true, showsSetupCard: false))
            t.expect(StoreRules.rescansBrowsersOnPopoverOpen(usesBrowserCookies: false, showsSetupCard: true))
            t.expect(!StoreRules.rescansBrowsersOnPopoverOpen(usesBrowserCookies: false, showsSetupCard: false),
                     "signed in with Google (or a pasted cookie): no scan, no logged privacy denials")
        }

        t.suite("Store: where Full Disk Access is offered") {
            func offers(_ selected: BrowserProfile?, choosing: Bool = false, _ listed: [BrowserProfile], browser: Bool = true, error: UsageError? = nil) -> Bool {
                StoreRules.offersFullDiskAccessSettings(selected: selected, choosingProfile: choosing, listed: listed, usesBrowserCookies: browser, geminiError: error)
            }
            t.expect(offers(placeholder, protected), "the selected profile needs it")
            t.expect(offers(chrome, granted, error: denied), "the last read failed for lack of it")
            t.expect(!offers(chrome, granted), "granted, Chrome working: Safari's permanent flag alone doesn't count")
            t.expect(!offers(chrome, granted, browser: false, error: denied), "an old error of another source doesn't count")
            t.expect(offers(chrome, choosing: true, protected), "choosing while a listed profile needs it")
            t.expect(offers(nil, protected), "nothing selected yet, a listed profile needs it")
            t.expect(!offers(nil, [chrome, firefox]), "nothing needs it")
            t.expect(offers(safari, granted), "Safari selected: it always needs Full Disk Access")

            t.expect(StoreRules.setupCardMentionsFullDiskAccess(listed: protected))
            t.expect(!StoreRules.setupCardMentionsFullDiskAccess(listed: granted), "only Safari flagged: the short note")
            t.expect(!StoreRules.setupCardMentionsFullDiskAccess(listed: []))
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

        t.suite("CLI: --list-browsers and the Full Disk Access hint") {
            let lines = CommandLineRules.browserListLines
            // What macOS 27 shows an app without Full Disk Access.
            let protected = [
                BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Default", needsFullDiskAccess: true),
                BrowserProfile(browser: .firefox, profileID: BrowserProfile.firefoxDefaultProfileID, displayName: "Firefox — default profile", needsFullDiskAccess: true),
                BrowserProfile(browser: .safari, profileID: "default", displayName: "Safari", needsFullDiskAccess: true),
            ]
            t.expectEqual(lines(protected, "firefox:./default"), [
                "  chrome:Default     Google Chrome — Default  (needs Full Disk Access)",
                "  firefox:./default  Firefox — default profile  (needs Full Disk Access)  ← selected",
                "  safari:default     Safari  (needs Full Disk Access)",
            ], "the note comes from the flag, for every browser")

            // After the grant: real Firefox profiles; a saved placeholder marks the one it reads.
            let granted = [
                BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Work (Default)"),
                BrowserProfile(browser: .firefox, profileID: "abcd1234.default-release", displayName: "Firefox — default-release"),
                BrowserProfile(browser: .firefox, profileID: "efgh5678.dev-edition-default", displayName: "Firefox — dev-edition-default"),
            ]
            t.expectEqual(lines(granted, "firefox:./default"), [
                "  chrome:Default                        Google Chrome — Work (Default)",
                "  firefox:abcd1234.default-release      Firefox — default-release  ← selected",
                "  firefox:efgh5678.dev-edition-default  Firefox — dev-edition-default",
            ])
            t.expectEqual(lines(granted, "chrome:Default").filter { $0.hasSuffix("← selected") }.count, 1)
            t.expect(lines(granted, "chrome:Profile 9").allSatisfy { !$0.contains("selected") }, "an unknown selection marks nothing")
            t.expect(lines(granted, nil).allSatisfy { !$0.contains("selected") })
            t.expectEqual(lines([], "chrome:Default"), [])

            // A saved profile that protection hides still shows as selected, after its browser's rows.
            t.expectEqual(lines(protected, "firefox:zzzz9999.default-release"), [
                "  chrome:Default                    Google Chrome — Default  (needs Full Disk Access)",
                "  firefox:./default                 Firefox — default profile  (needs Full Disk Access)",
                "  firefox:zzzz9999.default-release  Firefox — default-release  (needs Full Disk Access)  ← selected",
                "  safari:default                    Safari  (needs Full Disk Access)",
            ], "hidden saved Firefox profile")
            t.expectEqual(lines(protected, "chrome:Profile 1"), [
                "  chrome:Default     Google Chrome — Default  (needs Full Disk Access)",
                "  chrome:Profile 1   Google Chrome — Profile 1  (needs Full Disk Access)  ← selected",
                "  firefox:./default  Firefox — default profile  (needs Full Disk Access)",
                "  safari:default     Safari  (needs Full Disk Access)",
            ], "hidden saved Chrome profile")
            t.expectEqual(lines(protected, "brave:Default"), lines(protected, nil), "a browser that isn't listed adds no row")
            t.expectEqual(lines(protected, "chrome:../Default"), lines(protected, nil), "nor does a malformed profile ID")
            t.expectEqual(lines(granted, "chrome:Profile 1"), lines(granted, nil), "nor a profile missing while nothing hides it")
            let noFirefox = [granted[0]]
            t.expectEqual(lines(noFirefox, "firefox:./default"), lines(noFirefox, nil), "a placeholder with no Firefox listed marks nothing")

            // Run from a terminal: how to get the app's own permissions.
            let app = "/Applications/GeminiUsageBar.app"
            let open = #"open -W -n --stdout "$TMPDIR/gub-diagnose.txt" -a /Applications/GeminiUsageBar.app --args --diagnose gemini && cat "$TMPDIR/gub-diagnose.txt""#
            t.expectEqual(CommandLineRules.launchServicesCommand(appPath: app, arguments: "--diagnose gemini", outputName: "gub-diagnose.txt"), open)
            let hint = CommandLineRules.fullDiskAccessDiagnoseHint(appPath: app, launchedByLaunchServices: false)
            t.expect(hint.contains("  " + open), "the open command comes first, as its own line: \(hint)")
            t.expect(hint.joined().contains("terminal app's permissions, not GeminiUsageBar's"), "\(hint)")
            t.expect(!hint.joined().contains("/tmp/"), "no shared, world-readable output path")
            t.expect(!hint.joined().contains("give that app Full Disk Access"), "no advice to grant the terminal app")
            // Opened through LaunchServices: the error's advice is already about the app itself.
            let own = CommandLineRules.fullDiskAccessDiagnoseHint(appPath: app, launchedByLaunchServices: true)
            t.expectEqual(own, ["(This run had GeminiUsageBar's own permissions: the advice above is about the app itself.)"])
            t.expect(!own.joined().contains("open "), "no command to run what just ran")
            let spaced = CommandLineRules.fullDiskAccessDiagnoseHint(appPath: "/Users/someone/My Apps/Gemini's Bar.app", launchedByLaunchServices: false)
            t.expect(spaced.joined().contains(#"-a '/Users/someone/My Apps/Gemini'\''s Bar.app' --args"#), "path quoted as one shell word: \(spaced)")

            let footnote = CommandLineRules.browserListFootnote(appPath: app, launchedByLaunchServices: false)
            t.expect(footnote.contains(where: { $0.contains("what that terminal app may read, not GeminiUsageBar") }), "\(footnote)")
            t.expect(footnote.contains(#"  open -W -n --stdout "$TMPDIR/gub-browsers.txt" -a /Applications/GeminiUsageBar.app --args --list-browsers && cat "$TMPDIR/gub-browsers.txt""#), "\(footnote)")
            t.expectEqual(CommandLineRules.browserListFootnote(appPath: app, launchedByLaunchServices: true), [], "the app's own view needs no footnote")
        }
    }
}

// MARK: - Main actor

extension StoreChecks {
    /// Runs `body` as a main-actor task and turns the main run loop until it finishes. The checks
    /// run on the main thread, so waiting on a semaphore here would starve the main actor. nil when
    /// it didn't finish within `timeout` (a hang fails the check instead of blocking the run).
    static func onMainActor<T>(timeout: TimeInterval = 20, _ body: @escaping @MainActor () async -> T) -> T? {
        let box = MainActorBox<T>()
        Task { @MainActor in
            box.value = await body()
            box.isDone = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !box.isDone, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return box.value
    }
}

/// Only touched on the main thread (the main-actor task and the run loop turning it).
private final class MainActorBox<T>: @unchecked Sendable {
    var value: T?
    var isDone = false
}

// MARK: - Fakes

/// Settings a `RefreshGate` reads.
@MainActor
final class FakeInputs {
    var value: String

    init(_ value: String) {
        self.value = value
    }
}

/// The app side of a Gemini pass: scripted answers, recorded steps and effects, and one change
/// (new credentials, other settings, cancellation) injected while a chosen await is suspended.
@MainActor
final class FakeGeminiApp: GeminiPassEnvironment {
    enum Change: CaseIterable {
        case newCredentials, otherSettings, cancelled
    }

    nonisolated static let defaultInputs = "on|webLogin|0"
    nonisolated static let pageEmailFixture = "someone.fake@example.com"

    var inputs = FakeGeminiApp.defaultInputs
    lazy var gate = RefreshGate { [unowned self] in self.inputs }
    var recoversWebSession = false
    var sourceOn = true
    var resolved: Result<GeminiCredentials, UsageError> = .success(FakeGeminiApp.credentials("first"))
    /// Answers of the usage fetches, in order.
    var answers: [Result<GeminiAppUsage, UsageError>] = []
    var renews = true
    var renewed: GeminiCredentials? = FakeGeminiApp.credentials("renewed")
    var looksUpEmail = true
    /// The change and the index of the await (0-based) it happens during.
    var interruption: (at: Int, change: Change)?

    private(set) var awaits: [String] = []
    private(set) var effects: [String] = []
    /// Effects after the injected change: the pass must not show anything any more.
    private(set) var lateEffects: [String] = []
    private var changed = false

    /// Not a real cookie: the name says which credentials a step used.
    static func credentials(_ name: String) -> GeminiCredentials {
        GeminiCredentials(cookieHeader: name, userAgent: "fake")
    }

    private func suspend(_ step: String) async {
        await Task.yield()
        if let interruption, interruption.at == awaits.count {
            changed = true
            switch interruption.change {
            case .newCredentials:
                gate.credentialsReplaced()
            case .otherSettings:
                inputs = "on|webLogin|1"
            case .cancelled:
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        awaits.append(step)
    }

    private func record(_ effect: String) {
        effects.append(effect)
        if changed {
            lateEffects.append(effect)
        }
    }

    func passStarted(inputsChanged: Bool) -> Bool {
        record("started")
        return sourceOn
    }

    func resolveCredentials() async -> Result<GeminiCredentials, UsageError> {
        await suspend("resolve")
        return resolved
    }

    func fetchUsage(with credentials: GeminiCredentials) async -> Result<GeminiAppUsage, UsageError> {
        await suspend("fetch(\(credentials.cookieHeader))")
        return answers.isEmpty ? .failure(.other("no answer scripted")) : answers.removeFirst()
    }

    func renewWebSession() async -> Bool {
        await suspend("renew")
        return renews
    }

    func renewedWebCredentials() async -> GeminiCredentials? {
        await suspend("renewed")
        return renewed
    }

    func webSessionRecoveryFinished(succeeded: Bool) {
        record("recovery(\(succeeded))")
    }

    func show(_ error: UsageError) {
        record("error(\(error))")
    }

    func show(_ usage: GeminiAppUsage, credentials: GeminiCredentials) -> Bool {
        record("usage(\(credentials.cookieHeader))")
        return looksUpEmail
    }

    func lookUpAccountEmail(with credentials: GeminiCredentials) async -> String? {
        await suspend("lookUp(\(credentials.cookieHeader))")
        return FakeGeminiApp.pageEmailFixture
    }

    func showLookedUpEmail(_ email: String?) {
        record("email(\(email ?? "none"))")
    }
}

/// One scripted Gemini pass and what it should await and show when nothing changes under it.
struct PassScenario {
    struct Outcome {
        var scenario: PassScenario
        var interruption: (at: Int, change: FakeGeminiApp.Change)?
        var awaits: [String]
        var effects: [String]
        var lateEffects: [String]
        /// After the pass, with the settings back at the pass's own.
        var needsPass: Bool
    }

    var name: String
    var setup: @MainActor (FakeGeminiApp) -> Void
    var awaits: [String]
    var effects: [String]

    init(_ name: String, setup: @escaping @MainActor (FakeGeminiApp) -> Void, awaits: [String], effects: [String]) {
        self.name = name
        self.setup = setup
        self.awaits = awaits
        self.effects = effects
    }

    @MainActor
    func run(interruption: (at: Int, change: FakeGeminiApp.Change)?) async -> Outcome {
        let app = FakeGeminiApp()
        setup(app)
        app.interruption = interruption
        // Its own task, so an injected cancellation stays with this pass.
        await Task { @MainActor in await GeminiRefreshPass.run(app) }.value
        // A → B → A: back at the pass's settings, a dropped result must still need a pass.
        app.inputs = FakeGeminiApp.defaultInputs
        return Outcome(scenario: self, interruption: interruption, awaits: app.awaits, effects: app.effects,
                       lateEffects: app.lateEffects, needsPass: app.gate.needsPass)
    }
}

/// A clock and one-shot timers for `ResetRefreshTimer`.
@MainActor
final class FakeTimers {
    private struct Pending {
        var date: Date
        var action: @MainActor () -> Void
        var live = true
    }

    var now: Date
    /// How far from its date a timer fires by the clock (negative: the clock reads a hair early;
    /// positive: the Mac slept through it).
    var firingOffset: TimeInterval = 0
    private var timers: [Pending] = []

    init(now: Date) {
        self.now = now
    }

    func start(at date: Date, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let index = timers.count
        timers.append(Pending(date: date, action: action))
        return { [weak self] in self?.timers[index].live = false }
    }

    /// When the timers still to fire are due, earliest first.
    var pending: [Date] {
        timers.filter(\.live).map(\.date).sorted()
    }

    /// Moves the clock to `date`, firing the due timers in order of their dates.
    func advance(to date: Date) {
        while let index = timers.indices
            .filter({ timers[$0].live && timers[$0].date <= date })
            .min(by: { timers[$0].date < timers[$1].date }) {
            timers[index].live = false
            now = max(now, timers[index].date.addingTimeInterval(firingOffset))
            timers[index].action()
        }
        now = max(now, date)
    }
}

/// The windows a `ResetRefreshTimer` sees, and when it re-rendered and refreshed.
@MainActor
final class ResetLog {
    var windows: [UsageWindow] = []
    private(set) var renders: [Date] = []
    private(set) var refreshes: [Date] = []

    func timer(_ clock: FakeTimers) -> ResetRefreshTimer {
        ResetRefreshTimer(
            now: { clock.now },
            startTimer: { clock.start(at: $0, $1) },
            windows: { self.windows },
            onReset: { self.renders.append(clock.now) },
            onRefresh: { self.refreshes.append(clock.now) }
        )
    }
}
