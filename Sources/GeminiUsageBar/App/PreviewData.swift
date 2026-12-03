import Foundation
import GeminiUsageCore

/// Sample data shaped like real responses (Dec 2026), for --render-preview and UI work.
@MainActor
enum PreviewData {
    static let now = Date()

    static var gemini: GeminiAppUsage {
        GeminiAppUsage(
            plan: .pro,
            rawSubscriptionTier: "TIER1",
            attributes: GeminiAccountAttributes(isDasherAccount: false, isTier1ConsumerAccount: true, isTier2ConsumerAccount: false, isTierNeonConsumerAccount: false),
            fiveHour: UsageWindow(id: "gemini.fiveHour", title: "5-hour limit", kind: .fiveHour, usedFraction: 0.42, resetsAt: now.addingTimeInterval(2 * 3600 + 13 * 60), remainingCredits: 1392),
            weekly: UsageWindow(id: "gemini.weekly", title: "Weekly limit", kind: .weekly, usedFraction: 0.18, resetsAt: now.addingTimeInterval(5 * 86400 + 3 * 3600), remainingCredits: 39_674),
            extraUsageEnabled: false,
            canSeeUsageLimits: true,
            accountEmail: "you@example.com",
            fetchedAt: now.addingTimeInterval(-60),
            path: .graphQL
        )
    }

    /// The last good numbers from before the session stopped working, hours ago: the 5-hour window
    /// has reset since, the weekly one hasn't.
    static var staleGemini: GeminiAppUsage {
        var usage = gemini
        usage.fiveHour = UsageWindow(id: "gemini.fiveHour", title: "5-hour limit", kind: .fiveHour, usedFraction: 0.96, resetsAt: now.addingTimeInterval(-2 * 3600 - 10 * 60), remainingCredits: 96)
        usage.weekly = UsageWindow(id: "gemini.weekly", title: "Weekly limit", kind: .weekly, usedFraction: 0.58, resetsAt: now.addingTimeInterval(4 * 86400 + 21 * 3600), remainingCredits: 20_321)
        usage.fetchedAt = now.addingTimeInterval(-6 * 3600 - 40 * 60)
        return usage
    }

    /// A custom agy path that doesn't exist (with auto-detect the section would just be hidden).
    static let missingAgyPath = "/usr/local/bin/agy"

    static var antigravity: AntigravityUsage {
        AntigravityUsage(
            groups: [
                AntigravityGroup(
                    name: "Gemini Models",
                    models: ["Gemini 4 Neon", "Gemini 4 Carbon", "Gemini 4 Hydrogen"],
                    fiveHour: UsageWindow(id: "antigravity.gemini-5h", title: "5-hour", kind: .fiveHour, usedFraction: 0.27, resetsAt: now.addingTimeInterval(3 * 3600 + 5 * 60)),
                    weekly: UsageWindow(id: "antigravity.gemini-weekly", title: "Weekly", kind: .weekly, usedFraction: 0.09, resetsAt: now.addingTimeInterval(6 * 86400))
                ),
                AntigravityGroup(
                    name: "Claude and GPT models",
                    models: ["Claude Opus 5.5", "Claude Sonnet 5.5"],
                    fiveHour: UsageWindow(id: "antigravity.3p-5h", title: "5-hour", kind: .fiveHour, usedFraction: 0.0, resetsAt: nil),
                    weekly: UsageWindow(id: "antigravity.3p-weekly", title: "Weekly", kind: .weekly, usedFraction: 0.0, resetsAt: nil)
                ),
            ],
            note: "Within each group, models share a weekly limit and a 5-hour limit.",
            fetchedAt: now.addingTimeInterval(-60)
        )
    }

    static var statusOK: StatusSnapshot {
        StatusSnapshot(incidents: [], checkedServiceIDs: Array(StatusService.defaultEnabledIDs), fetchedAt: now)
    }

    static var statusIncident: StatusSnapshot {
        StatusSnapshot(
            incidents: [
                StatusIncident(
                    id: "preview-incident",
                    feed: .workspace,
                    serviceIDs: ["npdyhgECDJ6tB66MxXyo"],
                    serviceNames: ["Gemini app"],
                    severity: .major,
                    summary: "Elevated error rates with Gemini Pro models on web and mobile.",
                    begin: now.addingTimeInterval(-3600),
                    updatedAt: now.addingTimeInterval(-600),
                    url: URL(string: "https://www.google.com/appsstatus/dashboard/")
                ),
            ],
            checkedServiceIDs: Array(StatusService.defaultEnabledIDs),
            fetchedAt: now
        )
    }

    /// What browser discovery lists on macOS 27 for an app without Full Disk Access.
    static let protectedBrowserProfiles = [
        BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Default", needsFullDiskAccess: true),
        BrowserProfile(browser: .firefox, profileID: BrowserProfile.firefoxDefaultProfileID, displayName: "Firefox — default profile", needsFullDiskAccess: true),
        BrowserProfile(browser: .safari, profileID: "default", displayName: "Safari", needsFullDiskAccess: true),
    ]

    /// The error a browser read gets without Full Disk Access (the importer's wording).
    static let fullDiskAccessError = UsageError.permissionDenied(
        "GeminiUsageBar can't read Firefox's profiles. Switch GeminiUsageBar on in System Settings → Privacy & Security → Full Disk Access. "
            + "If it's already on (for example after updating the app), remove GeminiUsageBar from the list and add it again."
    )

    enum State: String, CaseIterable {
        case data, setup, error, incident, permission
    }

    /// The UserDefaults suite behind a preview's settings. The settings themselves stay in memory
    /// (`InMemoryDefaults`); earlier builds wrote them to this suite, so renders remove it afterwards
    /// with `removeSuite(for:)`.
    static func suiteName(for state: State) -> String {
        "GeminiUsageBar.preview.\(state.rawValue)"
    }

    /// Deletes a preview suite: its values, then its plist in ~/Library/Preferences, which cfprefsd
    /// keeps (empty) after `removePersistentDomain`, and which `defaults delete` no longer sees.
    static func removeSuite(for state: State) {
        let suite = suiteName(for: state)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        CFPreferencesAppSynchronize(suite as CFString)
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let plist = library.appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("\(suite).plist", isDirectory: false)
        // Only an emptied file: if cfprefsd hasn't written the removal yet, deleting the file now
        // would race that write; the next render deletes it instead.
        if let contents = NSDictionary(contentsOf: plist), contents.count == 0 {
            try? FileManager.default.removeItem(at: plist)
        }
    }

    /// A store + settings pair (settings kept in memory, never in a defaults domain) populated for `state`.
    static func makeStore(state: State) -> (UsageStore, AppSettings, WebSessionManager) {
        let defaults = InMemoryDefaults(suiteName: suiteName(for: state)) ?? InMemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        let web = WebSessionManager()
        let store = UsageStore(settings: settings, webSession: web, notifications: NotificationManager(settings: settings))
        switch state {
        case .data:
            settings.credentialSource = .webLogin
            store.applyPreview(gemini: gemini, antigravity: antigravity, status: statusOK, lastRefresh: now.addingTimeInterval(-60))
        case .setup:
            // Browsers as macOS 27 lists them before Full Disk Access is granted.
            settings.credentialSource = .none
            store.applyPreview(
                gemini: nil,
                geminiError: .notConfigured,
                antigravity: antigravity,
                status: statusOK,
                lastRefresh: nil,
                browserProfiles: protectedBrowserProfiles
            )
        case .error:
            // What the app shows once Google stops accepting a pasted cookie: the last good numbers
            // stay under the error line. Antigravity points at a custom agy path that doesn't exist:
            // the section (with its error) is shown for that case, while a missing auto-detected agy
            // just hides it.
            settings.credentialSource = .manual
            settings.antigravityPath = missingAgyPath
            let stale = staleGemini
            store.applyPreview(
                gemini: stale,
                geminiError: .signedOut("Not signed in to Gemini — sign in again."),
                antigravity: nil,
                antigravityError: .toolMissing("Antigravity CLI not found at \(missingAgyPath)."),
                status: statusOK,
                lastRefresh: stale.fetchedAt
            )
        case .incident:
            settings.credentialSource = .browser
            store.applyPreview(gemini: gemini, antigravity: antigravity, status: statusIncident, lastRefresh: now)
        case .permission:
            // Firefox cookies chosen, but macOS 27 keeps Firefox's data from the app until it has
            // Full Disk Access (or after an update, until it is re-granted).
            settings.credentialSource = .browser
            settings.browserProfileID = "firefox:abcd1234.default-release"
            store.applyPreview(
                gemini: nil,
                geminiError: fullDiskAccessError,
                antigravity: antigravity,
                status: statusOK,
                lastRefresh: nil,
                browserProfiles: protectedBrowserProfiles
            )
        }
        return (store, settings, web)
    }
}

/// UserDefaults that keep a preview's settings in this process. Anything written to a real suite
/// goes through cfprefsd, which leaves a plist in ~/Library/Preferences even after the domain is
/// removed again. Every value getter and setter is overridden, so nothing reaches the backing
/// suite (the preview suite, never the app's own domain).
private final class InMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? { values[defaultName] }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    override func removeObject(forKey defaultName: String) { values[defaultName] = nil }

    override func set(_ value: Int, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Float, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Double, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Bool, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ url: URL?, forKey defaultName: String) { values[defaultName] = url }

    override func string(forKey defaultName: String) -> String? { values[defaultName] as? String }
    override func array(forKey defaultName: String) -> [Any]? { values[defaultName] as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { values[defaultName] as? [String: Any] }
    override func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    override func stringArray(forKey defaultName: String) -> [String]? { values[defaultName] as? [String] }
    override func integer(forKey defaultName: String) -> Int { values[defaultName] as? Int ?? 0 }
    override func float(forKey defaultName: String) -> Float { values[defaultName] as? Float ?? 0 }
    override func double(forKey defaultName: String) -> Double { values[defaultName] as? Double ?? 0 }
    override func bool(forKey defaultName: String) -> Bool { values[defaultName] as? Bool ?? false }
    override func url(forKey defaultName: String) -> URL? { values[defaultName] as? URL }
}
