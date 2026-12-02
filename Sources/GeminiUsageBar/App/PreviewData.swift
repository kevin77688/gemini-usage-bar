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

    enum State: String, CaseIterable {
        case data, setup, error, incident
    }

    /// A store + settings pair (isolated UserDefaults suite) populated for `state`.
    static func makeStore(state: State) -> (UsageStore, AppSettings, WebSessionManager) {
        let suite = "GeminiUsageBar.preview.\(state.rawValue)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults)
        let web = WebSessionManager()
        let store = UsageStore(settings: settings, webSession: web, notifications: NotificationManager(settings: settings))
        switch state {
        case .data:
            settings.credentialSource = .webLogin
            store.applyPreview(gemini: gemini, antigravity: antigravity, status: statusOK, lastRefresh: now.addingTimeInterval(-60))
        case .setup:
            settings.credentialSource = .none
            store.applyPreview(gemini: nil, geminiError: .notConfigured, antigravity: antigravity, status: statusOK, lastRefresh: nil)
        case .error:
            settings.credentialSource = .manual
            store.applyPreview(gemini: nil, geminiError: .signedOut("Your Google session expired. Sign in again."), antigravity: nil, antigravityError: .toolMissing("Antigravity CLI (agy) not found."), status: statusOK, lastRefresh: now.addingTimeInterval(-300))
        case .incident:
            settings.credentialSource = .browser
            store.applyPreview(gemini: gemini, antigravity: antigravity, status: statusIncident, lastRefresh: now)
        }
        return (store, settings, web)
    }
}
