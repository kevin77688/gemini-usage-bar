import Combine
import Foundation
import GeminiUsageCore

/// All user preferences, persisted in UserDefaults. Secrets (cookies) never live here —
/// the manual cookie is in the Keychain, browser cookies are re-read on every refresh,
/// and the in-app sign-in lives in WebKit's own cookie store.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum CredentialSource: String, CaseIterable, Identifiable {
        /// In-app Google sign-in (WKWebView with a persistent WebKit store).
        case webLogin
        /// Re-import cookies from a browser profile on every refresh.
        case browser
        /// A Cookie header pasted by the user (stored in the Keychain).
        case manual
        /// Not configured yet.
        case none

        var id: String { rawValue }

        var title: String {
            switch self {
            case .webLogin: return "Sign in with Google"
            case .browser: return "Browser cookies"
            case .manual: return "Pasted cookie"
            case .none: return "Not connected"
            }
        }
    }

    /// Which number the menu bar shows.
    /// Which limit the menu bar number shows.
    enum MenuBarWindow: String, CaseIterable, Identifiable {
        case fiveHour
        case weekly
        /// The higher of the source's 5-hour and weekly windows.
        case highest

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fiveHour: return "5-hour"
            case .weekly: return "Weekly"
            case .highest: return "Highest"
            }
        }

        /// The same choice for `StoreRules.menuBarFraction`.
        var storeRule: StoreRules.MenuBarWindow {
            switch self {
            case .fiveHour: return .fiveHour
            case .weekly: return .weekly
            case .highest: return .highest
            }
        }

        init(_ rule: StoreRules.MenuBarWindow) {
            switch rule {
            case .fiveHour: self = .fiveHour
            case .weekly: self = .weekly
            case .highest: self = .highest
            }
        }
    }

    /// Where the menu bar number comes from.
    enum MenuBarSource: String, CaseIterable, Identifiable {
        /// The Gemini app's limits (Antigravity's while the Gemini app has no data).
        case geminiApp
        /// Antigravity's limits only: the highest of its model groups.
        case antigravity

        var id: String { rawValue }

        var title: String {
            switch self {
            case .geminiApp: return "Gemini app"
            case .antigravity: return "Antigravity"
            }
        }

        /// The same choice for `StoreRules.menuBarFraction`.
        var storeRule: StoreRules.MenuBarSource {
            switch self {
            case .geminiApp: return .geminiApp
            case .antigravity: return .antigravity
            }
        }

        init(_ rule: StoreRules.MenuBarSource) {
            switch rule {
            case .geminiApp: self = .geminiApp
            case .antigravity: self = .antigravity
            }
        }
    }

    enum MenuBarStyle: String, CaseIterable, Identifiable {
        case iconAndPercent
        case percentOnly
        case iconOnly

        var id: String { rawValue }

        var title: String {
            switch self {
            case .iconAndPercent: return "Icon + %"
            case .percentOnly: return "% only"
            case .iconOnly: return "Icon only"
            }
        }
    }

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    static let refreshIntervalOptions = [1, 2, 5, 10, 15, 30]
    static let thresholdOptions = [25, 50, 75, 90, 100]
    static let defaultNotificationThresholds = [25, 50, 75, 90]

    private enum Keys {
        static let credentialSource = "credential_source"
        static let browserProfileID = "browser_profile_id"
        static let accountIndex = "account_index"
        static let geminiAppEnabled = "gemini_app_enabled"
        static let antigravityEnabled = "antigravity_enabled"
        static let antigravityPath = "antigravity_path"
        static let refreshIntervalMinutes = "refresh_interval_minutes"
        /// The window (5-hour, weekly, highest); up to v1.0.0 also "antigravity" (see `menuBarChoice`).
        static let menuBarMetric = "menu_bar_metric"
        static let menuBarSource = "menu_bar_source"
        static let menuBarStyle = "menu_bar_style"
        static let colorizeMenuBar = "colorize_menu_bar"
        static let usageNotificationsEnabled = "usage_notifications_enabled"
        static let notificationThresholds = "notification_thresholds"
        static let resetNotificationsEnabled = "reset_notifications_enabled"
        static let statusNotificationsEnabled = "status_notifications_enabled"
        static let trackedStatusServiceIDs = "tracked_status_service_ids"
        static let resetTimeStyle = "reset_time_style"
        static let paceMarkerEnabled = "pace_marker_enabled"
        static let hotKeyEnabled = "hotkey_enabled"
        static let appearance = "appearance_mode"
        static let showCredits = "show_remaining_credits"
    }

    private let defaults: UserDefaults

    @Published var credentialSource: CredentialSource {
        didSet { defaults.set(credentialSource.rawValue, forKey: Keys.credentialSource) }
    }
    /// `BrowserProfile.id` used when `credentialSource == .browser`.
    @Published var browserProfileID: String? {
        didSet { defaults.set(browserProfileID, forKey: Keys.browserProfileID) }
    }
    /// Google multi-login index (`/u/<n>/`).
    @Published var accountIndex: Int {
        didSet { defaults.set(accountIndex, forKey: Keys.accountIndex) }
    }
    @Published var geminiAppEnabled: Bool {
        didSet { defaults.set(geminiAppEnabled, forKey: Keys.geminiAppEnabled) }
    }
    @Published var antigravityEnabled: Bool {
        didSet { defaults.set(antigravityEnabled, forKey: Keys.antigravityEnabled) }
    }
    /// Custom `agy` path; empty = auto-detect.
    @Published var antigravityPath: String {
        didSet { defaults.set(antigravityPath, forKey: Keys.antigravityPath) }
    }
    @Published var refreshIntervalMinutes: Int {
        didSet { defaults.set(refreshIntervalMinutes, forKey: Keys.refreshIntervalMinutes) }
    }
    @Published var menuBarWindow: MenuBarWindow {
        didSet { defaults.set(menuBarWindow.rawValue, forKey: Keys.menuBarMetric) }
    }
    @Published var menuBarSource: MenuBarSource {
        didSet { defaults.set(menuBarSource.rawValue, forKey: Keys.menuBarSource) }
    }
    @Published var menuBarStyle: MenuBarStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: Keys.menuBarStyle) }
    }
    /// Green/yellow/red icon (like ClaudeUsageBar) vs. a monochrome template icon.
    @Published var colorizeMenuBar: Bool {
        didSet { defaults.set(colorizeMenuBar, forKey: Keys.colorizeMenuBar) }
    }
    @Published var usageNotificationsEnabled: Bool {
        didSet { defaults.set(usageNotificationsEnabled, forKey: Keys.usageNotificationsEnabled) }
    }
    /// Percent thresholds that trigger a notification, ascending.
    @Published var notificationThresholds: [Int] {
        didSet { defaults.set(notificationThresholds, forKey: Keys.notificationThresholds) }
    }
    /// Notify when a window that was >= 90% used resets.
    @Published var resetNotificationsEnabled: Bool {
        didSet { defaults.set(resetNotificationsEnabled, forKey: Keys.resetNotificationsEnabled) }
    }
    @Published var statusNotificationsEnabled: Bool {
        didSet { defaults.set(statusNotificationsEnabled, forKey: Keys.statusNotificationsEnabled) }
    }
    @Published var trackedStatusServiceIDs: Set<String> {
        didSet { defaults.set(Array(trackedStatusServiceIDs).sorted(), forKey: Keys.trackedStatusServiceIDs) }
    }
    @Published var resetTimeStyle: ResetTimeStyle {
        didSet { defaults.set(resetTimeStyle.rawValue, forKey: Keys.resetTimeStyle) }
    }
    @Published var paceMarkerEnabled: Bool {
        didSet { defaults.set(paceMarkerEnabled, forKey: Keys.paceMarkerEnabled) }
    }
    /// Global ⌥⌘G shortcut to toggle the popover.
    @Published var hotKeyEnabled: Bool {
        didSet { defaults.set(hotKeyEnabled, forKey: Keys.hotKeyEnabled) }
    }
    @Published var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }
    /// Show "2,400 credits left" under the Gemini app bars.
    @Published var showRemainingCredits: Bool {
        didSet { defaults.set(showRemainingCredits, forKey: Keys.showCredits) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        credentialSource = CredentialSource(rawValue: defaults.string(forKey: Keys.credentialSource) ?? "") ?? .none
        browserProfileID = defaults.string(forKey: Keys.browserProfileID)
        accountIndex = max(0, defaults.integer(forKey: Keys.accountIndex))
        geminiAppEnabled = defaults.object(forKey: Keys.geminiAppEnabled) as? Bool ?? true
        antigravityEnabled = defaults.object(forKey: Keys.antigravityEnabled) as? Bool ?? true
        antigravityPath = defaults.string(forKey: Keys.antigravityPath) ?? ""
        let interval = defaults.integer(forKey: Keys.refreshIntervalMinutes)
        refreshIntervalMinutes = Self.refreshIntervalOptions.contains(interval) ? interval : 5
        let menuBar = StoreRules.menuBarChoice(
            storedWindow: defaults.string(forKey: Keys.menuBarMetric),
            storedSource: defaults.string(forKey: Keys.menuBarSource)
        )
        menuBarWindow = MenuBarWindow(menuBar.window)
        menuBarSource = MenuBarSource(menuBar.source)
        if menuBar.migrated {
            // didSet doesn't run in init; write the v1.0.0 "antigravity" choice back as source + window.
            defaults.set(menuBar.window.rawValue, forKey: Keys.menuBarMetric)
            defaults.set(menuBar.source.rawValue, forKey: Keys.menuBarSource)
        }
        menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: Keys.menuBarStyle) ?? "") ?? .iconAndPercent
        colorizeMenuBar = defaults.object(forKey: Keys.colorizeMenuBar) as? Bool ?? true
        usageNotificationsEnabled = defaults.object(forKey: Keys.usageNotificationsEnabled) as? Bool ?? true
        // A saved empty selection (every threshold deselected) stays empty; defaults only when unset.
        notificationThresholds = NotificationRules.thresholds(
            fromStored: defaults.array(forKey: Keys.notificationThresholds) as? [Int],
            options: Self.thresholdOptions,
            fallback: Self.defaultNotificationThresholds
        )
        resetNotificationsEnabled = defaults.object(forKey: Keys.resetNotificationsEnabled) as? Bool ?? true
        statusNotificationsEnabled = defaults.object(forKey: Keys.statusNotificationsEnabled) as? Bool ?? true
        if let ids = defaults.array(forKey: Keys.trackedStatusServiceIDs) as? [String] {
            trackedStatusServiceIDs = Set(ids)
        } else {
            trackedStatusServiceIDs = StatusService.defaultEnabledIDs
        }
        resetTimeStyle = ResetTimeStyle(rawValue: defaults.string(forKey: Keys.resetTimeStyle) ?? "") ?? .countdown
        paceMarkerEnabled = defaults.object(forKey: Keys.paceMarkerEnabled) as? Bool ?? true
        hotKeyEnabled = defaults.object(forKey: Keys.hotKeyEnabled) as? Bool ?? true
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        showRemainingCredits = defaults.object(forKey: Keys.showCredits) as? Bool ?? true
    }

    var trackedStatusServices: [StatusService] {
        StatusService.catalog.filter { trackedStatusServiceIDs.contains($0.id) }
    }

    func toggleThreshold(_ value: Int) {
        if notificationThresholds.contains(value) {
            notificationThresholds.removeAll { $0 == value }
        } else {
            notificationThresholds = (notificationThresholds + [value]).sorted()
        }
    }

    func toggleStatusService(_ id: String) {
        if trackedStatusServiceIDs.contains(id) {
            trackedStatusServiceIDs.remove(id)
        } else {
            trackedStatusServiceIDs.insert(id)
        }
    }
}
