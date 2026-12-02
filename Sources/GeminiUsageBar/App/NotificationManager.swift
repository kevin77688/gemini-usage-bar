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
    /// Credential identity (see `UsageStore`) whose usage the "gemini.*" window memory describes.
    private static let geminiOwnerKey = "notification_gemini_owner_v1"
    /// Other accounts' "gemini.*" window memory, most recently used first (`NotificationOwnerMemory`).
    /// Owners are credential identities: setting values, never secrets.
    private static let parkedGeminiMemoryKey = "notification_gemini_parked_v1"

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
    /// notifications. `sourceName` prefixes the title, e.g. "Antigravity (Gemini)". The Gemini app
    /// windows go through `evaluateGemini` (their memory has an owner).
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
        deliver(outcome.events, sourceName: sourceName, now: now)
    }

    /// The Gemini app windows of `owner`, the credential identity (source, account index, browser
    /// profile) that produced them. The memory of `scope` is forgotten first (its session changed),
    /// then `owner` becomes the memory's owner: the previous owner's memory is set aside (the last
    /// `NotificationOwnerMemory.defaultLimit` accounts are kept) and `owner`'s own comes back,
    /// silently, before the windows are compared with it. So one account's usage is never compared
    /// with another's, and returning to an account doesn't repeat its alerts.
    func evaluateGemini(windows: [UsageWindow], owner: String, forgetting scope: NotificationOwnerMemory.Scope?) {
        let now = Date()
        let state = loadOwnerState()
        let outcome = NotificationOwnerMemory.evaluate(
            state,
            windows: windows,
            owner: owner,
            forgetting: scope,
            thresholds: settings.notificationThresholds,
            now: now,
            windowPrefix: NotificationRules.geminiWindowPrefix
        )
        saveOwnerState(outcome.state, replacing: state)
        deliver(outcome.events, sourceName: "Gemini app", now: now)
    }

    private func deliver(_ events: [NotificationRules.UsageEvent], sourceName: String, now: Date) {
        for event in events {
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
                // The window's "at 90%" banner is out of date now, whether or not this one is posted.
                withdraw(id: "usage.\(window.id)")
                guard settings.resetNotificationsEnabled else { continue }
                // Own identifier: a threshold banner of the same pass must not replace it.
                post(
                    id: "usage.reset.\(window.id)",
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
            let body = NotificationRules.testNotificationBody(
                usageAlertsEnabled: self.settings.usageNotificationsEnabled,
                thresholds: self.settings.notificationThresholds
            )
            self.post(id: "test", title: "Gemini Usage", body: body, url: nil, thread: "test")
        }
    }

    // MARK: - Memory

    /// Forgets the Gemini app windows' memory of the accounts in `scope`, silently: their
    /// credentials were replaced or removed, or their session changed, so the next usage under
    /// the same settings may be another person's.
    func forgetGeminiWindows(_ scope: NotificationOwnerMemory.Scope = .all) {
        let state = loadOwnerState()
        let kept = NotificationOwnerMemory.forget(state, scope: scope, windowPrefix: NotificationRules.geminiWindowPrefix)
        saveOwnerState(kept, replacing: state)
    }

    /// The single-owner storage of earlier versions (window memory + owner) is the current owner's
    /// part as is, so an upgrade keeps it without repeating alerts; nothing is parked yet.
    private func loadOwnerState() -> NotificationOwnerMemory.State {
        var parked: [NotificationOwnerMemory.Parked] = []
        if let data = defaults.data(forKey: Self.parkedGeminiMemoryKey),
           let decoded = try? JSONDecoder().decode([NotificationOwnerMemory.Parked].self, from: data) {
            parked = decoded
        }
        return NotificationOwnerMemory.State(
            memory: loadWindowMemory(),
            owner: defaults.string(forKey: Self.geminiOwnerKey),
            parked: parked
        )
    }

    private func saveOwnerState(_ state: NotificationOwnerMemory.State, replacing previous: NotificationOwnerMemory.State) {
        if state.memory != previous.memory {
            saveWindowMemory(state.memory)
        }
        if state.owner != previous.owner {
            if let owner = state.owner {
                defaults.set(owner, forKey: Self.geminiOwnerKey)
            } else {
                defaults.removeObject(forKey: Self.geminiOwnerKey)
            }
        }
        if state.parked != previous.parked {
            if state.parked.isEmpty {
                defaults.removeObject(forKey: Self.parkedGeminiMemoryKey)
            } else if let data = try? JSONEncoder().encode(state.parked) {
                defaults.set(data, forKey: Self.parkedGeminiMemoryKey)
            }
        }
    }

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

    /// Removes a delivered (or still pending) notification from Notification Center.
    private func withdraw(id: String) {
        guard let center else { return }
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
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
