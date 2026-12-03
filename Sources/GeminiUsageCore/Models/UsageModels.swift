import Foundation

// MARK: - Usage window

/// One rolling usage window, e.g. Gemini's 5-hour ("Current usage") or weekly limit.
public struct UsageWindow: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case fiveHour
        case weekly
        case other

        /// Nominal length of the window, used for pace calculations.
        public var defaultDuration: TimeInterval? {
            switch self {
            case .fiveHour: return 5 * 60 * 60
            case .weekly: return 7 * 24 * 60 * 60
            case .other: return nil
            }
        }
    }

    /// Stable identifier, e.g. "gemini.fiveHour", "antigravity.gemini-5h".
    public var id: String
    /// Human title, e.g. "5-hour limit".
    public var title: String
    public var kind: Kind
    /// Fraction of the window consumed, 0...1. `nil` when the service did not report it.
    public var usedFraction: Double?
    /// When the window refreshes. `nil` when unknown or when the window has not started yet.
    public var resetsAt: Date?
    /// Total length of the window. Defaults to `kind.defaultDuration`.
    public var duration: TimeInterval?
    /// Remaining credits/units for this window, when the service reports them
    /// (Gemini app: `remainingCredits` of the matching GXU pool).
    public var remainingCredits: Int?

    public init(
        id: String,
        title: String,
        kind: Kind,
        usedFraction: Double?,
        resetsAt: Date?,
        duration: TimeInterval? = nil,
        remainingCredits: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.usedFraction = usedFraction.map { min(max($0, 0), 1) }
        self.resetsAt = resetsAt
        self.duration = duration ?? kind.defaultDuration
        self.remainingCredits = remainingCredits
    }

    /// Whole percent used, rounded the same way gemini.google.com/usage rounds it (0.86% -> "1%").
    public var usedPercent: Int? {
        usedFraction.map { Int(($0 * 100).rounded()) }
    }
}

// MARK: - Gemini app (gemini.google.com/usage)

/// `viewer.status.accountAttributes` from the usage page query.
public struct GeminiAccountAttributes: Codable, Equatable, Hashable, Sendable {
    public var isDasherAccount: Bool?
    public var isTier1ConsumerAccount: Bool?
    public var isTier2ConsumerAccount: Bool?
    public var isTierNeonConsumerAccount: Bool?

    public init(
        isDasherAccount: Bool? = nil,
        isTier1ConsumerAccount: Bool? = nil,
        isTier2ConsumerAccount: Bool? = nil,
        isTierNeonConsumerAccount: Bool? = nil
    ) {
        self.isDasherAccount = isDasherAccount
        self.isTier1ConsumerAccount = isTier1ConsumerAccount
        self.isTier2ConsumerAccount = isTier2ConsumerAccount
        self.isTierNeonConsumerAccount = isTierNeonConsumerAccount
    }
}

/// The user's Gemini plan. Only mappings verified against live data are named;
/// anything else is carried through as `.other(raw)` rather than guessed.
public enum GeminiPlan: Codable, Equatable, Hashable, Sendable {
    case free
    case pro        // subscriptionTier "TIER1" (verified: page badge "PRO")
    case ultra      // subscriptionTier "TIER2" (page upsells "AI Ultra" as tier 2)
    case workspace  // Google Workspace (Dasher) account without a consumer tier
    case other(String)

    /// Maps `getUsageInfo.subscriptionTier` (+ optional account attributes) to a plan.
    public static func from(subscriptionTier raw: String?, attributes: GeminiAccountAttributes?) -> GeminiPlan? {
        let tier = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch tier {
        case "TIER1": return .pro
        case "TIER2": return .ultra
        case "FREE", "TIER0", "NONE", "TIER_UNSPECIFIED", "SUBSCRIPTION_TIER_UNSPECIFIED":
            return attributes?.isDasherAccount == true ? .workspace : .free
        case "":
            if attributes?.isTier2ConsumerAccount == true { return .ultra }
            if attributes?.isTier1ConsumerAccount == true { return .pro }
            if attributes?.isDasherAccount == true { return .workspace }
            return attributes == nil ? nil : .free
        default:
            return .other(tier)
        }
    }

    /// Short badge text, matching the web page where known ("PRO").
    public var badge: String {
        switch self {
        case .free: return "FREE"
        case .pro: return "PRO"
        case .ultra: return "ULTRA"
        case .workspace: return "WORKSPACE"
        case .other(let raw):
            let cleaned = raw.replacingOccurrences(of: "TIER_", with: "").replacingOccurrences(of: "_", with: " ")
            return cleaned.isEmpty ? "?" : cleaned
        }
    }

    public var displayName: String {
        switch self {
        case .free: return "Free"
        case .pro: return "Google AI Pro"
        case .ultra: return "Google AI Ultra"
        case .workspace: return "Google Workspace"
        case .other(let raw): return raw.capitalized
        }
    }
}

/// Which request produced a `GeminiAppUsage`.
public enum GeminiFetchPath: String, Codable, Sendable {
    case graphQL        // current web client persisted query (includeUsageLimits)
    case graphQLLegacy  // older persisted query (CodexBar's signature)
    case html           // server-rendered preload block in /usage HTML
}

public struct GeminiAppUsage: Codable, Equatable, Sendable {
    public var plan: GeminiPlan?
    public var rawSubscriptionTier: String?
    public var attributes: GeminiAccountAttributes?
    /// "Current usage" on the web page — the rolling 5-hour window (poolType GXU_FIVE_HOURLY).
    public var fiveHour: UsageWindow?
    /// "Weekly limit" (poolType GXU_WEEKLY).
    public var weekly: UsageWindow?
    /// "Extra usage" toggle: keep using Gemini with AI credits after hitting limits (`useOverageAiCredits`).
    public var extraUsageEnabled: Bool?
    /// `viewer.status.featureGates.canSeeUsageLimits` when reported.
    public var canSeeUsageLimits: Bool?
    /// Only known when the HTML page was fetched (WIZ_global_data.oPEP7c). Never sent anywhere.
    public var accountEmail: String?
    public var fetchedAt: Date
    public var path: GeminiFetchPath

    public init(
        plan: GeminiPlan? = nil,
        rawSubscriptionTier: String? = nil,
        attributes: GeminiAccountAttributes? = nil,
        fiveHour: UsageWindow? = nil,
        weekly: UsageWindow? = nil,
        extraUsageEnabled: Bool? = nil,
        canSeeUsageLimits: Bool? = nil,
        accountEmail: String? = nil,
        fetchedAt: Date,
        path: GeminiFetchPath
    ) {
        self.plan = plan
        self.rawSubscriptionTier = rawSubscriptionTier
        self.attributes = attributes
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.extraUsageEnabled = extraUsageEnabled
        self.canSeeUsageLimits = canSeeUsageLimits
        self.accountEmail = accountEmail
        self.fetchedAt = fetchedAt
        self.path = path
    }

    public var windows: [UsageWindow] { [fiveHour, weekly].compactMap { $0 } }
}

// MARK: - Antigravity (agy CLI `/usage`)

public struct AntigravityGroup: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Group name as reported, e.g. "Gemini Models", "Claude and GPT models".
    public var id: String { name }
    public var name: String
    /// Model names parsed from the group description ("Models within this group: A, B").
    public var models: [String]
    public var fiveHour: UsageWindow?
    public var weekly: UsageWindow?

    public init(name: String, models: [String] = [], fiveHour: UsageWindow? = nil, weekly: UsageWindow? = nil) {
        self.name = name
        self.models = models
        self.fiveHour = fiveHour
        self.weekly = weekly
    }

    public var windows: [UsageWindow] { [fiveHour, weekly].compactMap { $0 } }

    /// Compact label for tight UI: "Gemini", "Claude + GPT", otherwise the name.
    public var shortName: String {
        let lower = name.lowercased()
        if lower.hasPrefix("gemini") { return "Gemini" }
        if lower.contains("claude") && lower.contains("gpt") { return "Claude + GPT" }
        return name
    }
}

public struct AntigravityUsage: Codable, Equatable, Sendable {
    public var groups: [AntigravityGroup]
    /// Explanatory text from the CLI ("Within each group, models share a weekly limit and a 5-hour limit...").
    public var note: String?
    public var fetchedAt: Date

    public init(groups: [AntigravityGroup], note: String? = nil, fetchedAt: Date) {
        self.groups = groups
        self.note = note
        self.fetchedAt = fetchedAt
    }

    public var windows: [UsageWindow] { groups.flatMap(\.windows) }
}

// MARK: - Errors

public enum UsageError: Error, Equatable, Hashable, Sendable, Codable, LocalizedError {
    /// No credential source configured yet.
    case notConfigured
    /// Session cookies missing/expired; message says what to do.
    case signedOut(String)
    case rateLimited
    case network(String)
    case http(Int)
    /// Response shape changed (query signature retired, fields renamed...).
    case schemaChanged(String)
    /// Required local tool (e.g. `agy`) not found.
    case toolMissing(String)
    case toolFailed(String)
    /// Keychain access denied/failed (e.g. "Chrome Safe Storage").
    case keychain(String)
    /// macOS privacy permission missing (Full Disk Access for Safari cookies, and on macOS 27 for
    /// every browser's). The message says how to grant it; the popover offers to open the pane.
    case permissionDenied(String)
    case other(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Connect your Google account to see Gemini usage."
        case .signedOut(let message): return message
        case .rateLimited: return "Gemini is rate limiting usage checks. Will retry later."
        case .network(let message): return "Network error: \(message)"
        case .http(let code): return "Unexpected HTTP \(code) from Google."
        case .schemaChanged(let message): return "Google changed the usage format: \(message)"
        case .toolMissing(let message): return message
        case .toolFailed(let message): return message
        case .keychain(let message): return message
        case .permissionDenied(let message): return message
        case .other(let message): return message
        }
    }

    /// True when the fix is re-authenticating.
    public var isAuthProblem: Bool {
        switch self {
        case .notConfigured, .signedOut: return true
        default: return false
        }
    }
}
