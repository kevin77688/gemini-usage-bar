import Foundation
import GeminiUsageCore
import UserNotifications

// CONTRACT (owned by the "app-data" agent): keep every internal signature unchanged;
// implement the bodies. See docs/DESIGN.md §4.4.

@MainActor
final class NotificationManager: NSObject {
    let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
    }

    /// Requests alert/sound authorization once (no-op when not running from an .app bundle).
    func requestAuthorizationIfNeeded() {}

    /// Threshold crossings (settings.notificationThresholds) per window id, plus "limit reset"
    /// notifications. `sourceName` prefixes the title, e.g. "Gemini app", "Antigravity".
    func evaluate(windows: [UsageWindow], sourceName: String) {}

    /// New / resolved incidents for tracked services.
    func evaluateStatus(previous: StatusSnapshot?, current: StatusSnapshot) {}

    func sendTest() {}
}
