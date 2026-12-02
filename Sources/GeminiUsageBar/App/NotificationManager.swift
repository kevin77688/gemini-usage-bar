import AppKit
import Foundation
import GeminiUsageCore
import UserNotifications

// CONTRACT (owned by the "app-data" agent): keep every internal signature unchanged;
// implement the bodies. See docs/DESIGN.md §4.4.

/// `userInfo` key holding an https link opened when the notification is clicked.
private let notificationURLKey = "url"

@MainActor
final class NotificationManager: NSObject {
    let settings: AppSettings

    private static let windowMemoryKey = "notification_window_memory_v1"
    private static let incidentMemoryKey = "notification_incident_ids_v1"

    private let defaults: UserDefaults = .standard
    private var authorizationRequested = false
    /// nil when notifications are unavailable (not running from an .app bundle).
    private lazy var center: UNUserNotificationCenter? = makeCenter()

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
    }

    /// UNUserNotificationCenter aborts the process when there is no app bundle (e.g. `swift run`,
    /// the bare executable, or a CLI build with an embedded Info.plist).
    static var isSupported: Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        return Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    /// Requests alert/sound authorization once (no-op when not running from an .app bundle).
    func requestAuthorizationIfNeeded() {
        guard !authorizationRequested, let center else { return }
        authorizationRequested = true
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Threshold crossings (settings.notificationThresholds) per window id, plus "limit reset"
    /// notifications. `sourceName` prefixes the title, e.g. "Gemini app", "Antigravity".
    func evaluate(windows: [UsageWindow], sourceName: String) {
        guard !windows.isEmpty else { return }
        let now = Date()
        let stored = loadWindowMemory()
        let outcome = NotificationRules.evaluateUsage(
            windows: windows,
            memory: stored,
            thresholds: settings.notificationThresholds,
            now: now
        )
        // Memory is kept even while notifications are off, so turning them on never replays old crossings.
        if outcome.memory != stored {
            saveWindowMemory(outcome.memory)
        }
        for event in outcome.events {
            switch event {
            case let .thresholdCrossed(window, threshold, percent):
                guard settings.usageNotificationsEnabled else { continue }
                let limit = NotificationRules.limitTitle(window)
                var details: [String] = []
                if percent != threshold {
                    details.append("\(percent)% used")
                }
                if let reset = UsageFormatting.resetDescription(window.resetsAt, style: .countdown, now: now) {
                    details.append(reset)
                }
                post(
                    id: "usage.\(window.id)",
                    title: threshold >= 100
                        ? "\(sourceName) · \(limit) reached"
                        : "\(sourceName) · \(limit) at \(threshold)%",
                    body: details.joined(separator: " · "),
                    url: link(for: window),
                    thread: "usage"
                )
            case let .limitReset(window, percent):
                guard settings.resetNotificationsEnabled else { continue }
                post(
                    id: "usage.\(window.id)",
                    title: "\(sourceName) · \(NotificationRules.limitTitle(window)) reset",
                    body: "Usage is back to \(percent)%.",
                    url: link(for: window),
                    thread: "usage"
                )
            }
        }
    }

    /// New / resolved incidents for tracked services.
    func evaluateStatus(previous: StatusSnapshot?, current: StatusSnapshot) {
        let stored = Set(defaults.stringArray(forKey: Self.incidentMemoryKey) ?? [])
        let changes = NotificationRules.evaluateStatus(previous: previous, current: current, announced: stored)
        if changes.announced != stored {
            defaults.set(changes.announced.sorted(), forKey: Self.incidentMemoryKey)
        }
        guard settings.statusNotificationsEnabled else { return }

        for incident in changes.opened {
            let summary = incident.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            post(
                id: "status.\(incident.id)",
                title: "Gemini status: \(NotificationRules.serviceList(incident))",
                body: summary.isEmpty ? incident.severity.label : "\(incident.severity.label): \(summary)",
                url: incident.url ?? incident.feed.dashboardURL,
                thread: "status"
            )
        }
        for incident in changes.resolved {
            // Same identifier as the "new incident" banner, which this one replaces.
            post(
                id: "status.\(incident.id)",
                title: "Resolved: \(NotificationRules.serviceList(incident))",
                body: incident.summary.isEmpty
                    ? "Google marked the incident as resolved."
                    : "Google marked the incident as resolved. \(incident.summary)",
                url: incident.url ?? incident.feed.dashboardURL,
                thread: "status"
            )
        }
    }

    func sendTest() {
        guard let center else { return }
        authorizationRequested = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await Self.ensureAuthorization(center) else {
                Self.openNotificationSettings()
                return
            }
            let thresholds = self.settings.notificationThresholds.sorted().map { "\($0)%" }
            let body = thresholds.isEmpty
                ? "Notifications are working."
                : "Notifications are working. You'll be alerted at \(ListFormatter.localizedString(byJoining: thresholds))."
            self.post(id: "test", title: "Gemini Usage", body: body, url: nil, thread: "test")
        }
    }

    // MARK: - Memory

    private func loadWindowMemory() -> [String: NotificationRules.WindowMemory] {
        guard let data = defaults.data(forKey: Self.windowMemoryKey),
              let memory = try? JSONDecoder().decode([String: NotificationRules.WindowMemory].self, from: data) else {
            return [:]
        }
        return memory
    }

    private func saveWindowMemory(_ memory: [String: NotificationRules.WindowMemory]) {
        guard let data = try? JSONEncoder().encode(memory) else { return }
        defaults.set(data, forKey: Self.windowMemoryKey)
    }

    // MARK: - Delivery

    /// Gemini app windows link to the usage page of the configured account.
    private func link(for window: UsageWindow) -> URL? {
        window.id.hasPrefix("gemini.") ? GeminiWebClient.usageURL(accountIndex: settings.accountIndex) : nil
    }

    private func makeCenter() -> UNUserNotificationCenter? {
        guard Self.isSupported else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }

    private func post(id: String, title: String, body: String, url: URL?, thread: String) {
        guard let center else { return }
        requestAuthorizationIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = thread
        if let url {
            content.userInfo = [notificationURLKey: url.absoluteString]
        }
        // Stable identifiers: a newer notification for the same window/incident replaces the older one.
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request) { _ in }
    }

    private static func ensureAuthorization(_ center: UNUserNotificationCenter) async -> Bool {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<UNAuthorizationStatus, Never>) in
            center.getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
        switch status {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    private static func openNotificationSettings() {
        var link = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let identifier = Bundle.main.bundleIdentifier {
            link += "?id=\(identifier)"
        }
        if let url = URL(string: link) {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager: UNUserNotificationCenterDelegate {
    /// Show banners even while the app is active (a menu bar app is "active" whenever its popover is open).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    /// Clicking a notification opens its page (usage page / incident), https links only.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let link = response.notification.request.content.userInfo[notificationURLKey] as? String,
           let url = URL(string: link),
           url.scheme?.lowercased() == "https" {
            Task { @MainActor in
                NSWorkspace.shared.open(url)
            }
        }
        completionHandler()
    }
}

// MARK: - Rules

/// The notification decisions, free of UserDefaults and UNUserNotificationCenter so they can be
/// exercised on their own. `NotificationManager` persists the memory and delivers the events.
enum NotificationRules {
    /// Per usage window: what was already announced in its current cycle.
    struct WindowMemory: Codable, Equatable {
        /// Highest threshold notified since the window last reset (0 = none).
        var notifiedThreshold: Int
        /// Highest whole percent seen since the window last reset.
        var peakPercent: Int
        /// The window's reset time when last seen (detects resets never observed at low usage).
        var resetsAt: Date?
    }

    enum UsageEvent: Equatable {
        /// Usage reached `threshold`, the highest enabled threshold <= `percent`.
        case thresholdCrossed(window: UsageWindow, threshold: Int, percent: Int)
        /// A window that had reached `resetAnnouncementPeak` reset; `percent` is the new usage.
        case limitReset(window: UsageWindow, percent: Int)
    }

    struct StatusChanges: Equatable {
        /// Active incidents not announced before.
        var opened: [StatusIncident]
        /// Incidents of tracked services that are no longer active.
        var resolved: [StatusIncident]
        /// Updated memory: ids of active incidents already announced.
        var announced: Set<String>
    }

    /// A reset is announced only if the window had reached this percentage.
    static let resetAnnouncementPeak = 90
    /// Reset level when no threshold is enabled (the lowest of `AppSettings.thresholdOptions`).
    static let fallbackResetLevel = 25
    /// "Resolved" is only trusted against a reasonably fresh previous snapshot.
    static let maxStatusBaselineAge: TimeInterval = 6 * 60 * 60

    /// - Parameters:
    ///   - memory: all windows' memory (other sources' entries are passed through untouched).
    ///   - thresholds: enabled percent thresholds (any order). Usage below the lowest one counts
    ///     as a reset; with none enabled, below `fallbackResetLevel`.
    static func evaluateUsage(
        windows: [UsageWindow],
        memory: [String: WindowMemory],
        thresholds: [Int],
        now: Date
    ) -> (memory: [String: WindowMemory], events: [UsageEvent]) {
        let enabled = Array(Set(thresholds.filter { (1...100).contains($0) })).sorted()
        let resetLevel = enabled.first ?? fallbackResetLevel
        var memory = memory
        var events: [UsageEvent] = []

        for window in windows {
            guard let percent = window.usedPercent else { continue }
            let previous = memory[window.id]

            if percent < resetLevel {
                // Dropped below the lowest threshold: the window reset.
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
                // The window reset while usage was never seen below the lowest threshold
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
    static func windowRolledOver(from previous: Date?, to current: Date?, now: Date) -> Bool {
        guard let previous, now >= previous else { return false }
        guard let current else { return true }
        return current.timeIntervalSince(previous) > 60
    }

    /// - Parameter announced: ids announced earlier (persisted), so restarts never repeat a banner.
    static func evaluateStatus(previous: StatusSnapshot?, current: StatusSnapshot, announced: Set<String>) -> StatusChanges {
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
        let baselineIsFresh = previous.map {
            current.fetchedAt.timeIntervalSince($0.fetchedAt) < maxStatusBaselineAge
        } ?? false
        let checkedServices = Set(current.checkedServiceIDs)
        for incident in previousIncidents where !currentIDs.contains(incident.id) {
            // Gone because the user stopped tracking its services: not a resolution.
            guard baselineIsFresh, !checkedServices.isDisjoint(with: incident.serviceIDs) else { continue }
            resolved.append(incident)
        }

        announced.formIntersection(currentIDs)
        return StatusChanges(opened: opened, resolved: resolved, announced: announced)
    }

    /// "5-hour limit" stays as is; Antigravity's "5-hour" / "Weekly" become "5-hour limit" / "Weekly limit".
    static func limitTitle(_ window: UsageWindow) -> String {
        let title = window.title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty { return "Usage limit" }
        return title.lowercased().contains("limit") ? title : "\(title) limit"
    }

    static func serviceList(_ incident: StatusIncident) -> String {
        incident.serviceNames.isEmpty ? "Google services" : incident.serviceNames.joined(separator: ", ")
    }
}
