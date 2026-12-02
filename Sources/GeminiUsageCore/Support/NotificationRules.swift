import Foundation

/// The notification decisions, free of UserDefaults and UNUserNotificationCenter so they can be
/// checked on their own (see GeminiUsageChecks). The app's `NotificationManager` persists the
/// memory and delivers the events. See docs/DESIGN.md §4.4.
public enum NotificationRules {
    /// Per usage window: what was already announced in its current cycle.
    public struct WindowMemory: Codable, Equatable, Sendable {
        /// Highest threshold notified since the window last reset (0 = none).
        public var notifiedThreshold: Int
        /// Highest whole percent seen since the window last reset.
        public var peakPercent: Int
        /// The window's reset time when last seen (detects resets never observed at low usage).
        public var resetsAt: Date?

        public init(notifiedThreshold: Int, peakPercent: Int, resetsAt: Date?) {
            self.notifiedThreshold = notifiedThreshold
            self.peakPercent = peakPercent
            self.resetsAt = resetsAt
        }
    }

    public enum UsageEvent: Equatable, Sendable {
        /// Usage reached `threshold`, the highest enabled threshold <= `percent`.
        case thresholdCrossed(window: UsageWindow, threshold: Int, percent: Int)
        /// A window that had reached `resetAnnouncementPeak` reset; `percent` is the new usage.
        case limitReset(window: UsageWindow, percent: Int)
    }

    public struct StatusChanges: Equatable, Sendable {
        /// Active incidents not announced before.
        public var opened: [StatusIncident]
        /// Incidents of tracked services that are no longer active.
        public var resolved: [StatusIncident]
        /// Updated memory: ids of announced incidents that are active, or that this check couldn't
        /// see because their feed didn't load.
        public var announced: Set<String>

        public init(opened: [StatusIncident], resolved: [StatusIncident], announced: Set<String>) {
            self.opened = opened
            self.resolved = resolved
            self.announced = announced
        }
    }

    /// A reset is announced only if the window had reached this percentage.
    public static let resetAnnouncementPeak = 90
    /// Usage below this counts as a reset (the lowest of the app's threshold options). A lower
    /// enabled threshold lowers it; higher ones never raise it, so peaks from 25% up are always
    /// remembered and changing the thresholds never makes current usage look like a reset.
    public static let fallbackResetLevel = 25
    /// "Resolved" is only trusted against a reasonably fresh previous snapshot, and only such a
    /// snapshot's incidents are carried through a partial check.
    public static let maxStatusBaselineAge: TimeInterval = 6 * 60 * 60
    /// Prefix of the Gemini app window ids ("gemini.fiveHour", "gemini.weekly"). Their memory
    /// belongs to one Google account (see `bindMemory`).
    public static let geminiWindowPrefix = "gemini."

    // MARK: - Usage

    /// - Parameters:
    ///   - memory: all windows' memory (other sources' entries are passed through untouched).
    ///   - thresholds: enabled percent thresholds (any order, may be empty). Usage below
    ///     `min(lowest threshold, fallbackResetLevel)` counts as a reset, also in a rolling window
    ///     whose usage merely dipped that low.
    public static func evaluateUsage(
        windows: [UsageWindow],
        memory: [String: WindowMemory],
        thresholds: [Int],
        now: Date
    ) -> (memory: [String: WindowMemory], events: [UsageEvent]) {
        let enabled = Array(Set(thresholds.filter { (1...100).contains($0) })).sorted()
        let resetLevel = min(enabled.first ?? fallbackResetLevel, fallbackResetLevel)
        var memory = memory
        var events: [UsageEvent] = []

        for window in windows {
            guard let percent = window.usedPercent else { continue }
            let previous = memory[window.id]

            if percent < resetLevel {
                // Dropped below the reset level: the window reset.
                if let previous {
                    if previous.peakPercent >= resetAnnouncementPeak {
                        events.append(.limitReset(window: window, percent: percent))
                    }
                    memory[window.id] = nil
                }
                continue
            }

            var entry = previous ?? WindowMemory(notifiedThreshold: 0, peakPercent: 0, resetsAt: nil)
            if previous != nil, windowRolledOver(from: entry.resetsAt, to: window.resetsAt, now: now) {
                // The window reset while usage was never seen below the reset level
                // (e.g. the Mac slept through the reset).
                if entry.peakPercent >= resetAnnouncementPeak {
                    events.append(.limitReset(window: window, percent: percent))
                }
                entry = WindowMemory(notifiedThreshold: 0, peakPercent: 0, resetsAt: nil)
            }
            entry.peakPercent = max(entry.peakPercent, percent)
            entry.resetsAt = window.resetsAt

            if let crossed = enabled.last(where: { $0 <= percent }), crossed > entry.notifiedThreshold {
                entry.notifiedThreshold = crossed
                events.append(.thresholdCrossed(window: window, threshold: crossed, percent: percent))
            }
            memory[window.id] = entry
        }
        return (memory, events)
    }

    /// True when the previously seen reset time has passed and the window now reports a later
    /// one (or none: "not started"). Tolerates small jitter in the reported time.
    public static func windowRolledOver(from previous: Date?, to current: Date?, now: Date) -> Bool {
        guard let previous, now >= previous else { return false }
        guard let current else { return true }
        return current.timeIntervalSince(previous) > 60
    }

    /// Ties the memory of the windows whose id starts with `windowPrefix` to the account (`owner`)
    /// whose usage produced it. When `owner` differs from `storedOwner`, that memory is dropped
    /// silently (no events), so one account's usage is never compared with another account's: no
    /// false "limit reset", no suppressed or repeated threshold alerts. A missing `storedOwner`
    /// (first run after an upgrade, or after `forgetMemory`) adopts the existing memory. Other
    /// entries are kept.
    public static func bindMemory(
        _ memory: [String: WindowMemory],
        windowPrefix: String,
        storedOwner: String?,
        owner: String
    ) -> [String: WindowMemory] {
        guard let storedOwner, storedOwner != owner else { return memory }
        return forgetMemory(memory, windowPrefix: windowPrefix)
    }

    /// `memory` without the windows whose id starts with `windowPrefix`.
    public static func forgetMemory(_ memory: [String: WindowMemory], windowPrefix: String) -> [String: WindowMemory] {
        memory.filter { !$0.key.hasPrefix(windowPrefix) }
    }

    /// The saved threshold selection: a saved empty list stays empty (the user deselected every
    /// threshold); `fallback` is used only when nothing was saved, or only unknown values were.
    /// Unknown values are dropped; the result is ascending without duplicates.
    public static func thresholds(fromStored stored: [Int]?, options: [Int], fallback: [Int]) -> [Int] {
        guard let stored else { return fallback }
        let valid = Array(Set(stored.filter { options.contains($0) })).sorted()
        return valid.isEmpty && !stored.isEmpty ? fallback : valid
    }

    // MARK: - Status

    /// - Parameter announced: ids announced earlier (persisted), so restarts never repeat a banner.
    public static func evaluateStatus(previous: StatusSnapshot?, current: StatusSnapshot, announced: Set<String>) -> StatusChanges {
        var announced = announced
        let currentIDs = Set(current.incidents.map(\.id))
        let previousIncidents = previous?.incidents ?? []
        let previousIDs = Set(previousIncidents.map(\.id))

        var opened: [StatusIncident] = []
        for incident in current.incidents where !previousIDs.contains(incident.id) && !announced.contains(incident.id) {
            opened.append(incident)
            announced.insert(incident.id)
        }
        // Incidents already in the previous snapshot (e.g. restored from the cache) count as announced.
        announced.formUnion(previousIDs.intersection(currentIDs))

        var resolved: [StatusIncident] = []
        let baselineIsFresh = previous.map { isFreshBaseline($0, for: current) } ?? false
        let checkedServices = Set(current.checkedServiceIDs)
        for incident in previousIncidents where !currentIDs.contains(incident.id) {
            // Gone because the user stopped tracking its services: not a resolution.
            guard baselineIsFresh, !checkedServices.isDisjoint(with: incident.serviceIDs) else { continue }
            resolved.append(incident)
        }

        // An announced incident this check doesn't list is forgotten only when the check shows it
        // is over or no longer tracked. A previous incident whose feed didn't load can't be judged
        // when the previous snapshot is stale: `mergePartialStatus` doesn't carry such a snapshot,
        // so a failed feed and an untracked service look alike here. Forgetting it would repeat
        // its banner when the feed loads again with the incident still active (the cache restored
        // after a long quit or sleep, then a partial first check). Keeping its id can only ever
        // hold back a second banner for that same incident. A fresh previous snapshot's incidents
        // of a failed feed are in `current` (carried), so missing ones are no longer tracked.
        // Ids in neither snapshot (such as one kept that way, a check later) have no known feed,
        // so they go once every feed loaded.
        let loadedFeeds = Set(StatusService.catalog.filter { checkedServices.contains($0.id) }.map(\.feed))
        let previousFeeds = Dictionary(previousIncidents.map { ($0.id, $0.feed) }, uniquingKeysWith: { first, _ in first })
        announced = announced.filter { id in
            if currentIDs.contains(id) { return true }
            if let feed = previousFeeds[id] { return !baselineIsFresh && !loadedFeeds.contains(feed) }
            return !loadedFeeds.isSuperset(of: StatusService.Feed.allCases)
        }
        return StatusChanges(opened: opened, resolved: resolved, announced: announced)
    }

    /// A status check where one feed failed covers only some of the tracked `services`
    /// (`current.checkedServiceIDs`). The previous incidents of the services that weren't checked
    /// are carried into the result, so they stay visible and announced: no "all operational" while
    /// a feed is down, no repeated banner when it loads again, and "Resolved" still fires then.
    /// Also returns the tracked services that weren't checked (empty for a complete check, which
    /// is returned unchanged).
    ///
    /// Only a fresh previous snapshot (see `maxStatusBaselineAge`) is carried from. A stale one,
    /// such as the cache restored after days with the app quit, says nothing about now: carrying
    /// it would show old incidents as current under this check's date, and that new date would
    /// make them a fresh baseline for a false "Resolved" once the feed loads. The failed feeds'
    /// services are then just reported as unchecked (`evaluateStatus` still keeps their incidents
    /// announced, so no banner repeats).
    public static func mergePartialStatus(
        _ current: StatusSnapshot,
        previous: StatusSnapshot?,
        tracked services: [StatusService]
    ) -> (snapshot: StatusSnapshot, unchecked: [StatusService]) {
        let checked = Set(current.checkedServiceIDs)
        var unchecked: [StatusService] = []
        for service in services where !checked.contains(service.id) && !unchecked.contains(where: { $0.id == service.id }) {
            unchecked.append(service)
        }
        guard !unchecked.isEmpty, let previous, isFreshBaseline(previous, for: current) else { return (current, unchecked) }

        let uncheckedIDs = Set(unchecked.map(\.id))
        let currentIDs = Set(current.incidents.map(\.id))
        let carried = previous.incidents.filter { incident in
            !currentIDs.contains(incident.id)
                && !uncheckedIDs.isDisjoint(with: incident.serviceIDs)
                && checked.isDisjoint(with: incident.serviceIDs)
        }
        guard !carried.isEmpty else { return (current, unchecked) }
        let merged = StatusSnapshot(
            incidents: current.incidents + carried,
            checkedServiceIDs: current.checkedServiceIDs,
            fetchedAt: current.fetchedAt
        )
        return (merged, unchecked)
    }

    /// The one freshness rule for comparing two status checks, so a snapshot `mergePartialStatus`
    /// won't carry from is also one `evaluateStatus` won't resolve against.
    static func isFreshBaseline(_ previous: StatusSnapshot, for current: StatusSnapshot) -> Bool {
        current.fetchedAt.timeIntervalSince(previous.fetchedAt) < maxStatusBaselineAge
    }

    // MARK: - Text

    /// Body of the test notification. Only promises threshold alerts that can actually arrive.
    public static func testNotificationBody(usageAlertsEnabled: Bool, thresholds: [Int]) -> String {
        guard usageAlertsEnabled else {
            return "Notifications are working. Usage alerts are off."
        }
        let enabled = Array(Set(thresholds.filter { (1...100).contains($0) })).sorted()
        guard !enabled.isEmpty else {
            return "Notifications are working. Usage alerts are on, but no thresholds are selected."
        }
        let list = ListFormatter.localizedString(byJoining: enabled.map { "\($0)%" })
        return "Notifications are working. You'll be alerted at \(list)."
    }

    /// "5-hour limit" stays as is; Antigravity's "5-hour" / "Weekly" become "5-hour limit" / "Weekly limit".
    public static func limitTitle(_ window: UsageWindow) -> String {
        let title = window.title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { return "Usage limit" }
        return title.lowercased().contains("limit") ? title : "\(title) limit"
    }

    public static func serviceList(_ incident: StatusIncident) -> String {
        incident.serviceNames.isEmpty ? "Google services" : incident.serviceNames.joined(separator: ", ")
    }
}
