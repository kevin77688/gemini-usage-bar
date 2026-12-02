import Foundation
import GeminiUsageCore

// Checks for logic the menu bar app relies on, kept in GeminiUsageCore so it can be checked here:
// notification rules (usage thresholds/resets, per-account memory, status incidents, partial
// status checks), the saved threshold selection, the session fingerprint and the private-file
// writer. Deterministic: fixed clocks, fake cookie values, a throwaway temp folder.
enum AppLogicChecks {
    static func run(_ t: CheckRunner) {
        usageNotifications(t)
        notificationMemoryOwner(t)
        statusNotifications(t)
        partialStatus(t)
        notificationTexts(t)
        sessionFingerprint(t)
        privateFile(t)
    }

    typealias Memory = [String: NotificationRules.WindowMemory]
    typealias Event = NotificationRules.UsageEvent

    static let now = iso("2026-12-02T12:00:00Z")
    static let defaultThresholds = [25, 50, 75, 90]

    static func window(_ percent: Int?, id: String = "gemini.weekly", resetsAt: Date? = iso("2026-12-05T08:00:00Z")) -> UsageWindow {
        UsageWindow(id: id, title: "Weekly limit", kind: .weekly, usedFraction: percent.map { Double($0) / 100 }, resetsAt: resetsAt)
    }

    /// Evaluates `percents` one refresh after another (same window, same reset time).
    static func events(
        for percents: [Int],
        thresholds: [Int] = defaultThresholds,
        memory: inout Memory,
        id: String = "gemini.weekly"
    ) -> [[Event]] {
        percents.map { percent in
            let outcome = NotificationRules.evaluateUsage(windows: [window(percent, id: id)], memory: memory, thresholds: thresholds, now: now)
            memory = outcome.memory
            return outcome.events
        }
    }

    // MARK: - Usage thresholds and resets

    static func usageNotifications(_ t: CheckRunner) {
        t.suite("AppLogic: usage notifications") {
            let rules = NotificationRules.self

            // First crossing, no repeat, then a higher threshold (only the highest one crossed).
            var memory: Memory = [:]
            let first = rules.evaluateUsage(windows: [window(30)], memory: memory, thresholds: defaultThresholds, now: now)
            t.expectEqual(first.events, [.thresholdCrossed(window: window(30), threshold: 25, percent: 30)], "first crossing")
            t.expectEqual(first.memory["gemini.weekly"], .init(notifiedThreshold: 25, peakPercent: 30, resetsAt: iso("2026-12-05T08:00:00Z")))
            memory = first.memory
            t.expectEqual(events(for: [40, 30], memory: &memory), [[], []], "no repeat at the same threshold")
            t.expectEqual(memory["gemini.weekly"]?.peakPercent, 40, "peak remembered")
            t.expectEqual(events(for: [80], memory: &memory), [[.thresholdCrossed(window: window(80), threshold: 75, percent: 80)]],
                          "50 and 75 crossed at once: one banner, for 75")
            t.expectEqual(events(for: [95, 100], memory: &memory), [[.thresholdCrossed(window: window(95), threshold: 90, percent: 95)], []])
            var full: Memory = [:]
            t.expectEqual(events(for: [100], thresholds: [25, 50, 75, 90, 100], memory: &full),
                          [[.thresholdCrossed(window: window(100), threshold: 100, percent: 100)]], "100% threshold")
            t.expectEqual(events(for: [20], thresholds: [25, 50, 75, 90, 100], memory: &full),
                          [[.limitReset(window: window(20), percent: 20)]], "reached 100%, then reset")
            t.expectEqual(full, [:], "memory cleared by the reset")

            // A reset is announced only after a peak of at least 90%.
            var below: Memory = ["gemini.weekly": .init(notifiedThreshold: 75, peakPercent: 89, resetsAt: nil)]
            t.expectEqual(events(for: [5], memory: &below), [[]], "peak 89%: silent reset")
            t.expectEqual(below, [:], "memory still cleared")
            var peaked: Memory = ["gemini.weekly": .init(notifiedThreshold: 90, peakPercent: 95, resetsAt: nil)]
            t.expectEqual(events(for: [5, 4], memory: &peaked), [[.limitReset(window: window(5), percent: 5)], []],
                          "peak 95%: one reset banner")

            // Rollover via resetsAt (e.g. slept through the reset): reset + new crossing, in that order.
            let oldReset = iso("2026-12-02T10:00:00Z")
            let newReset = iso("2026-12-09T10:00:00Z")
            let rolled = rules.evaluateUsage(
                windows: [window(30, resetsAt: newReset)],
                memory: ["gemini.weekly": .init(notifiedThreshold: 90, peakPercent: 95, resetsAt: oldReset)],
                thresholds: defaultThresholds,
                now: now
            )
            t.expectEqual(rolled.events, [
                .limitReset(window: window(30, resetsAt: newReset), percent: 30),
                .thresholdCrossed(window: window(30, resetsAt: newReset), threshold: 25, percent: 30),
            ])
            t.expectEqual(rolled.memory["gemini.weekly"], .init(notifiedThreshold: 25, peakPercent: 30, resetsAt: newReset))
            let jitter = rules.evaluateUsage(
                windows: [window(95, resetsAt: oldReset.addingTimeInterval(30))],
                memory: ["gemini.weekly": .init(notifiedThreshold: 90, peakPercent: 95, resetsAt: oldReset)],
                thresholds: defaultThresholds,
                now: now
            )
            t.expectEqual(jitter.events, [], "reset time moved by 30 s: same window")
            let early = rules.evaluateUsage(
                windows: [window(95, resetsAt: newReset)],
                memory: ["gemini.weekly": .init(notifiedThreshold: 90, peakPercent: 95, resetsAt: newReset.addingTimeInterval(-3600))],
                thresholds: defaultThresholds,
                now: now
            )
            t.expectEqual(early.events, [], "the old reset time hasn't passed yet: no rollover")
            t.expect(rules.windowRolledOver(from: oldReset, to: nil, now: now), "window no longer started counts as rolled over")
            t.expect(!rules.windowRolledOver(from: nil, to: newReset, now: now), "nothing known before")

            // Dipping below 25% counts as a reset (DESIGN §4.4), also in a rolling window.
            var dip: Memory = [:]
            t.expectEqual(events(for: [26, 24, 26], memory: &dip), [
                [.thresholdCrossed(window: window(26), threshold: 25, percent: 26)],
                [],
                [.thresholdCrossed(window: window(26), threshold: 25, percent: 26)],
            ], "26 → 24 → 26: the dip resets the window")

            // The reset level never follows higher thresholds (CORR-4).
            var high: Memory = [:]
            t.expectEqual(events(for: [55, 40, 55], thresholds: [50, 75], memory: &high), [
                [.thresholdCrossed(window: window(55), threshold: 50, percent: 55)], [], [],
            ], "a dip to 40% with thresholds 50/75 is not a reset: no repeated banner")
            var hundredOnly: Memory = [:]
            t.expectEqual(events(for: [96, 0], thresholds: [100], memory: &hundredOnly), [
                [], [.limitReset(window: window(0), percent: 0)],
            ], "thresholds [100]: the 96% peak is remembered, so its reset is announced")
            var changed: Memory = ["gemini.weekly": .init(notifiedThreshold: 90, peakPercent: 92, resetsAt: iso("2026-12-05T08:00:00Z"))]
            t.expectEqual(events(for: [92], thresholds: [100], memory: &changed), [[]],
                          "switching the thresholds to [100] at 92% is not a reset")
            t.expectEqual(changed["gemini.weekly"]?.notifiedThreshold, 90, "memory kept")
            var none: Memory = [:]
            t.expectEqual(events(for: [30, 95, 5], thresholds: [], memory: &none), [
                [], [], [.limitReset(window: window(5), percent: 5)],
            ], "no thresholds selected: no threshold banners, resets still announced")

            // Other windows' memory is passed through; windows without a number are skipped.
            let other: Memory = ["antigravity.gemini-weekly": .init(notifiedThreshold: 50, peakPercent: 60, resetsAt: nil)]
            let mixed = rules.evaluateUsage(windows: [window(nil), window(30)], memory: other, thresholds: defaultThresholds, now: now)
            t.expectEqual(mixed.memory["antigravity.gemini-weekly"], other["antigravity.gemini-weekly"])
            t.expectEqual(mixed.events.count, 1, "the window without a number is skipped")

            // The saved threshold selection (CORR-6): a saved empty list stays empty.
            let options = [25, 50, 75, 90, 100]
            t.expectEqual(rules.thresholds(fromStored: nil, options: options, fallback: defaultThresholds), defaultThresholds, "nothing saved")
            t.expectEqual(rules.thresholds(fromStored: [], options: options, fallback: defaultThresholds), [], "everything deselected")
            t.expectEqual(rules.thresholds(fromStored: [90, 25, 25, 33], options: options, fallback: defaultThresholds), [25, 90])
            t.expectEqual(rules.thresholds(fromStored: [33], options: options, fallback: defaultThresholds), defaultThresholds,
                          "only unknown values saved")
        }
    }

    // MARK: - Per-account memory

    static func notificationMemoryOwner(_ t: CheckRunner) {
        t.suite("AppLogic: notification memory owner") {
            let rules = NotificationRules.self
            let prefix = rules.geminiWindowPrefix
            let antigravity: NotificationRules.WindowMemory = .init(notifiedThreshold: 50, peakPercent: 60, resetsAt: nil)
            let accountZero: Memory = [
                "gemini.fiveHour": .init(notifiedThreshold: 90, peakPercent: 95, resetsAt: nil),
                "gemini.weekly": .init(notifiedThreshold: 90, peakPercent: 93, resetsAt: nil),
                "antigravity.gemini-weekly": antigravity,
            ]
            let ownerZero = "browser|0|chrome:Default"
            let ownerOne = "browser|1|chrome:Default"

            t.expectEqual(rules.bindMemory(accountZero, windowPrefix: prefix, storedOwner: nil, owner: ownerZero), accountZero,
                          "no owner saved yet (upgrade): the memory is adopted")
            t.expectEqual(rules.bindMemory(accountZero, windowPrefix: prefix, storedOwner: ownerZero, owner: ownerZero), accountZero,
                          "same owner")
            let rebound = rules.bindMemory(accountZero, windowPrefix: prefix, storedOwner: ownerZero, owner: ownerOne)
            t.expectEqual(rebound, ["antigravity.gemini-weekly": antigravity], "another account: Gemini memory dropped, Antigravity kept")
            t.expectEqual(rules.forgetMemory(accountZero, windowPrefix: prefix), ["antigravity.gemini-weekly": antigravity])

            // Without the binding, account 1 at 10% would look like account 0's window resetting.
            let lowWeekly = window(10)
            t.expectEqual(rules.evaluateUsage(windows: [lowWeekly], memory: accountZero, thresholds: defaultThresholds, now: now).events,
                          [.limitReset(window: lowWeekly, percent: 10)], "the false reset the binding prevents")
            t.expectEqual(rules.evaluateUsage(windows: [lowWeekly], memory: rebound, thresholds: defaultThresholds, now: now).events, [],
                          "re-bound: silent")
            var accountOne = rebound
            t.expectEqual(events(for: [60, 80], memory: &accountOne), [
                [.thresholdCrossed(window: window(60), threshold: 50, percent: 60)],
                [.thresholdCrossed(window: window(80), threshold: 75, percent: 80)],
            ], "account 1 gets its own alerts")
        }
    }

    // MARK: - Status incidents

    static let geminiApp = StatusService.catalog.first { $0.name == "Gemini app" }!
    static let vertex = StatusService.catalog.first { $0.name == "Vertex Gemini API" }!
    static let codeAssist = StatusService.catalog.first { $0.name == "Gemini Code Assist" }!

    static func incident(_ id: String, _ service: StatusService, severity: StatusSeverity = .major) -> StatusIncident {
        StatusIncident(id: id, feed: service.feed, serviceIDs: [service.id], serviceNames: [service.name], severity: severity, summary: "Fake \(id)")
    }

    static func snapshot(_ incidents: [StatusIncident], checked: [StatusService] = [geminiApp, vertex], at date: Date = now) -> StatusSnapshot {
        StatusSnapshot(incidents: incidents, checkedServiceIDs: checked.map(\.id), fetchedAt: date)
    }

    static func statusNotifications(_ t: CheckRunner) {
        t.suite("AppLogic: status notifications") {
            let evaluate = NotificationRules.evaluateStatus
            let cloud = incident("cloud-1", vertex)
            let app = incident("app-1", geminiApp, severity: .minor)
            let earlier = now.addingTimeInterval(-180)

            let opened = evaluate(nil, snapshot([cloud]), [])
            t.expectEqual(opened.opened, [cloud], "new incident opened")
            t.expectEqual(opened.announced, ["cloud-1"])
            t.expectEqual(evaluate(nil, snapshot([cloud]), ["cloud-1"]).opened, [], "announced before a restart: no repeat")
            let restored = evaluate(snapshot([cloud], at: earlier), snapshot([cloud, app]), [])
            t.expectEqual(restored.opened, [app], "an incident already in the previous snapshot counts as announced")
            t.expectEqual(restored.announced, ["cloud-1", "app-1"])

            let resolved = evaluate(snapshot([cloud, app], at: earlier), snapshot([app]), ["cloud-1", "app-1"])
            t.expectEqual(resolved.resolved, [cloud], "gone from a fresh check: resolved")
            t.expectEqual(resolved.announced, ["app-1"])
            let stale = snapshot([cloud], at: now.addingTimeInterval(-7 * 3600))
            let staleGone = evaluate(stale, snapshot([]), ["cloud-1"])
            t.expectEqual(staleGone.resolved, [], "stale baseline (7 h): no 'Resolved'")
            t.expectEqual(staleGone.announced, [], "but its feed loaded without it: forgotten")
            let untracked = evaluate(snapshot([cloud], at: earlier), snapshot([], checked: [geminiApp]), ["cloud-1"])
            t.expectEqual(untracked.resolved, [], "its service is no longer tracked: not a resolution")
            t.expectEqual(untracked.announced, [], "and no longer announced")

            // Against a stale snapshot (never carried through a partial check) an incident whose
            // feed didn't load may still be active: it stays announced. One whose feed loaded is
            // forgotten, also when only its service is no longer tracked.
            t.expectEqual(evaluate(stale, snapshot([], checked: [geminiApp]), ["cloud-1"]).announced, ["cloud-1"],
                          "stale snapshot, Cloud feed not loaded: kept")
            let assist = incident("assist-1", codeAssist)
            let staleAssist = snapshot([assist], checked: [geminiApp, vertex, codeAssist], at: now.addingTimeInterval(-7 * 3600))
            t.expectEqual(evaluate(staleAssist, snapshot([]), ["assist-1"]).announced, [], "stale snapshot, its feed loaded without it: forgotten")

            // An id in neither snapshot (no known feed) goes once every feed loaded.
            t.expectEqual(evaluate(nil, snapshot([], checked: [geminiApp]), ["old-1"]).announced, ["old-1"], "unknown incident, a feed not loaded: kept")
            t.expectEqual(evaluate(snapshot([]), snapshot([], checked: [vertex]), ["old-1"]).announced, ["old-1"], "the other feed not loaded: kept")
            t.expectEqual(evaluate(nil, snapshot([]), ["old-1"]).announced, [], "unknown incident, every feed loaded: forgotten")
        }
    }

    static func partialStatus(_ t: CheckRunner) {
        t.suite("AppLogic: partial status check") {
            let merge = NotificationRules.mergePartialStatus
            let evaluate = NotificationRules.evaluateStatus
            let tracked = [geminiApp, vertex]
            let cloud = incident("cloud-1", vertex)
            let app = incident("app-1", geminiApp, severity: .minor)
            let earlier = now.addingTimeInterval(-180)
            let previous = snapshot([cloud, app], at: earlier)

            // The Cloud feed failed: its incident is carried; the Workspace one is gone (resolved).
            let partial = snapshot([], checked: [geminiApp])
            let merged = merge(partial, previous, tracked)
            t.expectEqual(merged.unchecked.map(\.id), [vertex.id])
            t.expectEqual(merged.snapshot.incidents, [cloud], "Cloud incident kept, resolved Workspace incident not carried")
            t.expectEqual(merged.snapshot.checkedServiceIDs, [geminiApp.id])
            t.expectEqual(merged.snapshot.fetchedAt, now)
            t.expectEqual(merged.snapshot.overall, .major, "no false 'operational'")
            let during = evaluate(previous, merged.snapshot, ["cloud-1", "app-1"])
            t.expectEqual(during.opened, [])
            t.expectEqual(during.resolved, [app], "the checked feed's incident resolves normally")
            t.expectEqual(during.announced, ["cloud-1"], "the carried incident stays announced")

            // The feed loads again: no duplicate banner, or a 'Resolved' one.
            t.expectEqual(evaluate(merged.snapshot, snapshot([cloud]), during.announced).opened, [], "still active: no repeat")
            t.expectEqual(evaluate(merged.snapshot, snapshot([]), during.announced).resolved, [cloud], "ended meanwhile: resolved")

            // Complete check, no previous snapshot, untracked services.
            let complete = merge(snapshot([app]), previous, tracked)
            t.expectEqual(complete.snapshot, snapshot([app]), "complete check unchanged")
            t.expectEqual(complete.unchecked, [])
            let first = merge(partial, nil, tracked)
            t.expectEqual(first.snapshot, partial, "nothing to carry")
            t.expectEqual(first.unchecked.map(\.id), [vertex.id])
            let other = incident("assist-1", codeAssist)
            let notTracked = merge(partial, snapshot([other], checked: [geminiApp, vertex, codeAssist], at: earlier), tracked)
            t.expectEqual(notTracked.snapshot.incidents, [], "incidents of services no longer tracked aren't carried")

            // Carried only from a fresh previous check: just inside the baseline age it still is...
            let maxAge = NotificationRules.maxStatusBaselineAge
            let lastFresh = snapshot([cloud, app], at: now.addingTimeInterval(-(maxAge - 60)))
            t.expectEqual(merge(partial, lastFresh, tracked).snapshot.incidents, [cloud], "previous check 5 h 59 min old: carried")

            // ...but a stale one (the cache restored after the app was quit for 3 days) isn't: its
            // incidents would show as current under this check's date, and that date would make
            // them a fresh baseline for a false "Resolved" once the Cloud feed loads.
            let restored = snapshot([cloud, app], at: now.addingTimeInterval(-3 * 24 * 3600))
            let afterRestart = merge(partial, restored, tracked)
            t.expectEqual(afterRestart.snapshot, partial, "stale previous check: nothing carried, the snapshot keeps its date")
            t.expectEqual(afterRestart.unchecked.map(\.id), [vertex.id], "the failed feed's service is still reported unchecked")
            t.expectEqual(afterRestart.snapshot.overall, .operational, "only what this check saw")
            let firstPoll = evaluate(restored, afterRestart.snapshot, ["cloud-1", "app-1"])
            t.expectEqual(firstPoll.resolved, [], "stale baseline: no 'Resolved'")
            t.expectEqual(firstPoll.opened, [])
            t.expectEqual(firstPoll.announced, ["cloud-1"], "the unloaded feed's incident stays announced, the loaded feed's ended one doesn't")
            let cloudBack = snapshot([], at: now.addingTimeInterval(180))
            let ended = evaluate(afterRestart.snapshot, cloudBack, firstPoll.announced)
            t.expectEqual(ended.resolved, [], "the Cloud feed loads 3 min later: no 'Resolved' for the 3-day-old incident")
            t.expectEqual(ended.announced, [], "and every feed loaded without it: forgotten")

            // The incident is still active when the Cloud feed loads: no second banner, also after
            // more partial checks (the kept id is in neither snapshot then).
            let stillActive = evaluate(afterRestart.snapshot, snapshot([cloud], at: now.addingTimeInterval(180)), firstPoll.announced)
            t.expectEqual(stillActive.opened, [], "the Cloud feed loads, incident still active: no repeated banner")
            t.expectEqual(stillActive.announced, ["cloud-1"])
            let secondPartial = snapshot([], checked: [geminiApp], at: now.addingTimeInterval(600))
            let stillUnchecked = evaluate(afterRestart.snapshot, secondPartial, firstPoll.announced)
            t.expectEqual(stillUnchecked.announced, ["cloud-1"], "a second partial check keeps it announced")
            let loadsLater = evaluate(secondPartial, snapshot([cloud], at: now.addingTimeInterval(1200)), stillUnchecked.announced)
            t.expectEqual(loadsLater.opened, [], "the Cloud feed loads after two partial checks: no repeated banner")
            let atLimit = snapshot([cloud, app], at: now.addingTimeInterval(-maxAge))
            t.expectEqual(merge(partial, atLimit, tracked).snapshot, partial, "exactly the baseline age: stale, as for 'Resolved'")
            t.expectEqual(evaluate(atLimit, partial, ["cloud-1", "app-1"]).resolved, [], "the same boundary in evaluateStatus")
        }
    }

    // MARK: - Texts

    static func notificationTexts(_ t: CheckRunner) {
        t.suite("AppLogic: notification texts") {
            let body = NotificationRules.testNotificationBody
            let on = body(true, [90, 25, 50, 75])
            t.expect(on.hasPrefix("Notifications are working. You'll be alerted at 25%"), on)
            t.expect(on.contains("90%") && !on.contains("100%"), on)
            t.expectEqual(body(false, [25, 50]), "Notifications are working. Usage alerts are off.", "never promises alerts that are off")
            t.expectEqual(body(true, []), "Notifications are working. Usage alerts are on, but no thresholds are selected.")

            t.expectEqual(NotificationRules.limitTitle(window(1)), "Weekly limit")
            t.expectEqual(NotificationRules.limitTitle(UsageWindow(id: "a", title: "5-hour", kind: .fiveHour, usedFraction: 0, resetsAt: nil)), "5-hour limit")
            t.expectEqual(NotificationRules.limitTitle(UsageWindow(id: "a", title: " ", kind: .other, usedFraction: 0, resetsAt: nil)), "Usage limit")
            t.expectEqual(NotificationRules.serviceList(incident("x", vertex)), "Vertex Gemini API")
        }
    }

    // MARK: - Session fingerprint

    static func sessionFingerprint(_ t: CheckRunner) {
        t.suite("AppLogic: session fingerprint") {
            let fingerprint = CookieHeaderBuilder.sessionFingerprint
            // Known answers: SHA-256("abc") = ba7816bf8f01cfea…, SHA-256("hello") = 2cf24dba5fb0a30e….
            let abc = "ba7816bf8f01cfea"
            t.expectEqual(fingerprint("SID=abc"), abc)
            t.expectEqual(fingerprint("__Secure-1PSID=other-fake; NID=1; SID=abc; __Secure-3PSID=more-fake"), abc, "SID wins")
            t.expectEqual(fingerprint("NID=1; __Secure-3PSID=other-fake; __Secure-1PSID=abc"), abc, "then __Secure-1PSID")
            t.expectEqual(fingerprint("NID=1; __Secure-3PSID=hello"), "2cf24dba5fb0a30e", "then __Secure-3PSID")
            t.expectEqual(fingerprint("SID=; __Secure-1PSID=abc"), abc, "an empty SID falls back")
            t.expectEqual(fingerprint("Cookie: SID=\"abc\""), abc, "pasted forms and quotes as for the session check")
            t.expectEqual(fingerprint("NID=1; SIDCC=2; __Secure-1PSIDTS=3; __Secure-1PSIDCC=4"), nil, "no session cookie")
            t.expectEqual(fingerprint("sid=abc"), nil, "names are case-sensitive")
            t.expectEqual(fingerprint(""), nil)
            t.expectEqual(fingerprint("SID=\"\""), nil)

            let value = "fake-sid-value-not-real"
            let expected = CookieCryptoFixture.hex(CookieCryptoFixture.sha256(Data(value.utf8)).prefix(8))
            t.expectEqual(fingerprint("HSID=1; SID=\(value)"), expected, "first 8 bytes of SHA-256 (independent CommonCrypto)")
            t.expect(fingerprint("SID=fake-account-a") != fingerprint("SID=fake-account-b"), "different sessions differ")
            t.expectEqual(fingerprint("SID=fake-account-a; NID=1"), fingerprint("NID=2; SID=fake-account-a"), "other cookies don't matter")
            t.expect(!(fingerprint("SID=\(value)") ?? "").contains("fake"), "never contains the value")
        }
    }

    // MARK: - Private file writer

    static func privateFile(_ t: CheckRunner) {
        t.suite("AppLogic: private file writer") {
            let fileManager = FileManager.default
            let root = fileManager.temporaryDirectory
                .appendingPathComponent("GeminiUsageChecks-private-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: root) }
            func mode(_ url: URL) -> String {
                let value = ((try? fileManager.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
                return String(value, radix: 8)
            }
            func inode(_ url: URL) -> Int {
                ((try? fileManager.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber)?.intValue ?? -1
            }
            func entries(_ directory: URL) -> [String] {
                ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? ["<unreadable>"]).sorted()
            }

            let folder = root.appendingPathComponent("Application Support/GeminiUsageBar", isDirectory: true)
            let target = folder.appendingPathComponent("snapshot.json")
            try PrivateFile.write(Data("first".utf8), to: target)
            t.expectEqual(try String(contentsOf: target, encoding: .utf8), "first")
            t.expectEqual(mode(target), "600", "owner-only file")
            t.expectEqual(mode(folder), "700", "owner-only folder")
            t.expectEqual(mode(folder.deletingLastPathComponent()), "700", "missing parents created owner-only")

            // Atomic replace: a reader holding the old file keeps it whole; the new file is another inode.
            let oldInode = inode(target)
            let reader = try FileHandle(forReadingFrom: target)
            try PrivateFile.write(Data("second, longer".utf8), to: target)
            let held = try reader.readToEnd() ?? Data()
            try reader.close()
            t.expectEqual(String(decoding: held, as: UTF8.self), "first", "old file replaced, not rewritten in place")
            t.expect(inode(target) != oldInode, "renamed over the old file")
            t.expectEqual(try String(contentsOf: target, encoding: .utf8), "second, longer")
            t.expectEqual(mode(target), "600")
            t.expectEqual(entries(folder), ["snapshot.json"], "no temporary file left")

            // A world-readable file left by something else becomes owner-only; empty data is fine.
            try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
            try PrivateFile.write(Data(), to: target)
            t.expectEqual(mode(target), "600")
            t.expectEqual(try Data(contentsOf: target), Data())

            // Failures leave the destination alone and no temporary file behind.
            let blocked = folder.appendingPathComponent("taken", isDirectory: true)
            try fileManager.createDirectory(at: blocked, withIntermediateDirectories: false)
            t.expectThrows("destination is a folder") { try PrivateFile.write(Data("x".utf8), to: blocked) }
            t.expectEqual(entries(folder), ["snapshot.json", "taken"], "nothing left over after a failed rename")
            t.expectThrows("parent is a file") { try PrivateFile.write(Data("x".utf8), to: target.appendingPathComponent("child.json")) }
            t.expectEqual(try Data(contentsOf: target), Data(), "untouched")
        }
    }
}
