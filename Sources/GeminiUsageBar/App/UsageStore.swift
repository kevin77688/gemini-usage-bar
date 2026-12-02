import Combine
import Foundation
import GeminiUsageCore

// CONTRACT (owned by the "app-data" agent): keep the published properties and every
// internal method signature below unchanged (views and AppDelegate depend on them);
// implement the bodies. See docs/DESIGN.md §4.2.

@MainActor
final class UsageStore: ObservableObject {
    // MARK: Published state (read by views and the status item)

    @Published private(set) var gemini: GeminiAppUsage?
    @Published private(set) var geminiError: UsageError?
    @Published private(set) var antigravity: AntigravityUsage?
    @Published private(set) var antigravityError: UsageError?
    @Published private(set) var status: StatusSnapshot?
    @Published private(set) var statusError: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var browserProfiles: [BrowserProfile] = []
    @Published private(set) var hasManualCookie = false
    /// True once `agy` was located (controls whether the Antigravity section is offered).
    @Published private(set) var antigravityAvailable = false

    let settings: AppSettings
    let webSession: WebSessionManager
    let notifications: NotificationManager

    init(settings: AppSettings, webSession: WebSessionManager, notifications: NotificationManager) {
        self.settings = settings
        self.webSession = webSession
        self.notifications = notifications
    }

    // MARK: Lifecycle

    /// Restores the cached snapshot, starts timers and wake observers, kicks off a refresh.
    func start() {}

    func stop() {}

    // MARK: Refreshing

    /// Fire-and-forget refresh of every enabled source. `force` bypasses the min-interval guard.
    func refreshAll(force: Bool = false) {}

    func refreshGemini() async {}

    func refreshAntigravity() async {}

    func refreshStatus() async {}

    // MARK: Credentials

    /// Validates + stores a pasted cookie in the Keychain, switches the source to `.manual`, refreshes.
    /// Throws `UsageError` when the text holds no Google session cookie.
    func saveManualCookie(_ raw: String) throws {}

    func clearManualCookie() {}

    /// Switches to browser-cookie mode for `profile` and refreshes.
    func useBrowserProfile(_ profile: BrowserProfile) {}

    /// Re-scans installed browsers (no Keychain prompts).
    func reloadBrowserProfiles() {}

    /// Called after the sign-in window reports success: switches to `.webLogin` and refreshes.
    func didFinishWebLogin(success: Bool) {}

    /// Forgets every credential (manual cookie, WebKit session) and sets the source to `.none`.
    func signOut() async {}

    // MARK: Derived values

    /// Fraction shown in the menu bar according to `settings.menuBarMetric` (nil = unknown).
    var menuBarFraction: Double? { nil }

    var menuBarLevel: UsageLevel { UsageLevel.level(for: menuBarFraction) }

    var statusSeverity: StatusSeverity { status?.overall ?? .operational }

    /// True when the Gemini app source is enabled but no credentials are configured.
    var needsSetup: Bool { settings.geminiAppEnabled && settings.credentialSource == .none }

    // MARK: Preview support (used by --render-preview and the UI agent)

    func applyPreview(
        gemini: GeminiAppUsage?,
        geminiError: UsageError? = nil,
        antigravity: AntigravityUsage?,
        antigravityError: UsageError? = nil,
        status: StatusSnapshot?,
        lastRefresh: Date?
    ) {
        self.gemini = gemini
        self.geminiError = geminiError
        self.antigravity = antigravity
        self.antigravityError = antigravityError
        self.status = status
        self.lastRefresh = lastRefresh
        self.antigravityAvailable = antigravity != nil || antigravityError != nil
    }
}
