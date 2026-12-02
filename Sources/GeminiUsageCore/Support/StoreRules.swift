import Foundation

/// The decisions behind the app's `UsageStore` (and the views and status item that show its data),
/// free of timers, UserDefaults and networking so they can be checked on their own (see
/// GeminiUsageChecks/StoreChecks). The store owns the state; these functions only decide.
/// See docs/DESIGN.md §4.2.
public enum StoreRules {
    // MARK: - Window resets

    /// How long after its reset time a window counts as "resetting" (the refresh that brings its
    /// new numbers is due) before it counts as waiting for new data.
    public static let resetGracePeriod: TimeInterval = 2 * 60
    /// How long after a window's reset time its new numbers are fetched.
    public static let resetRefreshDelay: TimeInterval = 30

    public enum ResetPhase: Equatable, Sendable {
        /// The reset time is ahead, or unknown: the usage counts.
        case current
        /// The reset time passed at most `resetGracePeriod` ago.
        case resetting
        /// The reset time passed longer ago and no refresh replaced the numbers (the session
        /// expired, or the Mac slept).
        case awaitingData
    }

    /// One rule for every place that shows a window (menu bar, tooltip, popover rows): from its
    /// reset time on, the usage is from before the reset and no longer counts. The grace period
    /// only changes the wording ("Resetting…" first, then "waiting for new data").
    public static func resetPhase(of window: UsageWindow, now: Date) -> ResetPhase {
        guard let resetsAt = window.resetsAt, resetsAt <= now else { return .current }
        return now.timeIntervalSince(resetsAt) > resetGracePeriod ? .awaitingData : .resetting
    }

    /// The earliest reset time ahead among `windows`: when the status item and the popover must
    /// re-render (the window stops counting), followed `resetRefreshDelay` later by a refresh.
    /// nil when no reset is ahead.
    public static func nextReset(of windows: [UsageWindow], now: Date) -> Date? {
        windows.compactMap(\.resetsAt).filter { $0 > now }.min()
    }

    // MARK: - Menu bar

    /// Which number the menu bar shows (the app's `AppSettings.MenuBarMetric`).
    public enum MenuBarMetric: String, CaseIterable, Sendable {
        case fiveHour, weekly, highest, antigravity
    }

    /// The fraction the menu bar shows (nil = unknown). Gemini app numbers when that source is on
    /// and has data, otherwise Antigravity's; windows that have reset don't count.
    /// - Parameters:
    ///   - gemini: the Gemini app usage; nil when that source is off or has no data.
    ///   - antigravityWindows: every Antigravity window; empty when that source is off or agy is
    ///     unavailable.
    public static func menuBarFraction(
        metric: MenuBarMetric,
        gemini: GeminiAppUsage?,
        antigravityWindows: [UsageWindow],
        now: Date
    ) -> Double? {
        func live(_ window: UsageWindow?) -> UsageWindow? {
            guard let window, !window.hasReset(now: now) else { return nil }
            return window
        }
        func highest(_ windows: [UsageWindow]) -> Double? {
            windows.compactMap(live).compactMap(\.usedFraction).max()
        }
        switch metric {
        case .fiveHour:
            if let gemini { return live(gemini.fiveHour)?.usedFraction }
            return highest(antigravityWindows.filter { $0.kind == .fiveHour })
        case .weekly:
            if let gemini { return live(gemini.weekly)?.usedFraction }
            return highest(antigravityWindows.filter { $0.kind == .weekly })
        case .highest:
            if let gemini { return highest(gemini.windows) }
            return highest(antigravityWindows)
        case .antigravity:
            return highest(antigravityWindows)
        }
    }

    // MARK: - Refresh passes

    /// One source's refresh bookkeeping: the inputs (the settings that decide what a fetch is for)
    /// its latest pass started with, and whether that pass's result was dropped because the
    /// inputs changed under it.
    public struct RefreshInputs: Equatable, Sendable {
        public private(set) var lastStarted: String?
        public private(set) var lastDropped = false

        public init() {}

        /// Records a pass starting with `inputs`. True when an earlier pass used other inputs (so
        /// an error on screen is about other settings).
        @discardableResult
        public mutating func passStarted(with inputs: String) -> Bool {
            let changed = lastStarted != nil && lastStarted != inputs
            lastStarted = inputs
            lastDropped = false
            return changed
        }

        /// The latest pass's result was dropped (settings or credentials changed under it).
        public mutating func passDropped() {
            lastDropped = true
        }

        /// Whether a settings change that leaves the inputs at `current` needs another pass. Also
        /// after A → B → A within the debounce: the pass for A that was running meanwhile dropped
        /// its result while the settings said B, so nothing on screen is A's latest.
        public func needsPass(for current: String) -> Bool {
            current != lastStarted || lastDropped
        }
    }

    // MARK: - Gemini identity

    /// The settings that decide which Google account the Gemini numbers belong to: credential
    /// source, account index and, for browser cookies, the profile ("browser|0|chrome:Default",
    /// "webLogin|1"). Setting values only, never a secret: it is persisted as the owner of the
    /// notification memory and of the cached numbers.
    /// - Parameter browserProfileID: nil unless the source uses a browser profile ("" when none
    ///   is chosen yet).
    public static func geminiCredentialIdentity(source: String, accountIndex: Int, browserProfileID: String?) -> String {
        var parts = [source, String(accountIndex)]
        if let browserProfileID {
            parts.append(browserProfileID)
        }
        return parts.joined(separator: "|")
    }

    /// `geminiCredentialIdentity` with the source's on/off switch: what a Gemini pass fetches for.
    public static func geminiInputs(enabled: Bool, identity: String) -> String {
        "\(enabled ? "on" : "off")|\(identity)"
    }

    /// The credential source of an identity ("browser" for "browser|0|chrome:Default").
    public static func credentialSource(ofIdentity identity: String) -> String {
        String(identity.prefix { $0 != "|" })
    }

    /// The credential behind an identity, whatever its account index ("browser|chrome:Default" for
    /// "browser|2|chrome:Default", "webLogin" for "webLogin|1"). All account indexes of one
    /// credential share its Google session cookies.
    public static func credential(ofIdentity identity: String) -> String {
        let parts = identity.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count > 2 else { return String(parts.first ?? "") }
        return "\(parts[0])|\(parts[2])"
    }

    /// Cached Gemini numbers are shown at launch only while the source is on and they were
    /// fetched with the inputs now configured: never another account's numbers.
    public static func restoresGeminiSnapshot(sourceEnabled: Bool, cachedInputs: String?, currentInputs: String) -> Bool {
        sourceEnabled && cachedInputs != nil && cachedInputs == currentInputs
    }

    // MARK: - Account e-mail

    /// How the session behind a fresh Gemini result relates to the one behind the data on screen
    /// (compared by `CookieHeaderBuilder.sessionFingerprint`, kept in memory only).
    public enum SessionChange: Equatable, Sendable {
        case same
        /// No session known for the data on screen: the first result since launch (the numbers
        /// may be restored from the snapshot) or since that data was cleared.
        case unknown
        /// Another session under the same settings: maybe another Google account.
        case switched
    }

    public static func sessionChange(previous: String?, current: String) -> SessionChange {
        guard let previous else { return .unknown }
        return previous == current ? .same : .switched
    }

    /// Re-check a confirmed e-mail this often (it costs a ~1 MB page).
    public static let emailRecheckInterval: TimeInterval = 6 * 60 * 60
    /// After a lookup that found no e-mail (offline, rate limited, page changed), retry no sooner
    /// than this, so a broken page isn't fetched on every refresh.
    public static let emailRetryInterval: TimeInterval = 30 * 60

    /// The account e-mail's lookup state. The GraphQL answer has no e-mail; the /usage page does.
    public struct EmailLookup: Equatable, Sendable {
        /// When a lookup last found the e-mail (persisted with the snapshot).
        public var foundAt: Date?
        /// When the latest lookup found none.
        public var failedAt: Date?
        /// The e-mail on screen is known to belong to the current session. One restored from the
        /// snapshot is not, until a lookup answers.
        public var isConfirmed: Bool

        public init(foundAt: Date? = nil, failedAt: Date? = nil, isConfirmed: Bool = false) {
            self.foundAt = foundAt
            self.failedAt = failedAt
            self.isConfirmed = isConfirmed
        }
    }

    public struct EmailPlan: Equatable, Sendable {
        /// Keep the e-mail on screen for the new numbers (they carry none of their own).
        public var keepsShownEmail: Bool
        /// Fetch the /usage page for the e-mail now.
        public var looksUp: Bool
        public var lookup: EmailLookup
    }

    /// What a successful Gemini result means for the account e-mail.
    /// - Parameter usageHasEmail: the result carries the e-mail itself (the HTML fetch path).
    public static func planEmail(usageHasEmail: Bool, session: SessionChange, lookup: EmailLookup, now: Date) -> EmailPlan {
        if usageHasEmail {
            return EmailPlan(keepsShownEmail: false, looksUp: false, lookup: EmailLookup(foundAt: now, isConfirmed: true))
        }
        switch session {
        case .switched:
            // The e-mail on screen may be another account's: drop it and look the new one up.
            return EmailPlan(keepsShownEmail: false, looksUp: true, lookup: EmailLookup())
        case .unknown:
            // Same settings as the e-mail on screen (restored or kept), but the session can't be
            // compared: keep showing it until a lookup answers.
            var lookup = lookup
            lookup.isConfirmed = false
            return EmailPlan(keepsShownEmail: true, looksUp: retryAllowed(lookup, now: now), lookup: lookup)
        case .same:
            let due = !lookup.isConfirmed
                || lookup.foundAt.map { now.timeIntervalSince($0) >= emailRecheckInterval } ?? true
            return EmailPlan(keepsShownEmail: true, looksUp: due && retryAllowed(lookup, now: now), lookup: lookup)
        }
    }

    /// The lookup state after a lookup: `found` when the page named an e-mail.
    public static func emailLookupFinished(found: Bool, lookup: EmailLookup, now: Date) -> EmailLookup {
        guard found else {
            var failed = lookup
            failed.failedAt = now
            return failed
        }
        return EmailLookup(foundAt: now, isConfirmed: true)
    }

    private static func retryAllowed(_ lookup: EmailLookup, now: Date) -> Bool {
        lookup.failedAt.map { now.timeIntervalSince($0) >= emailRetryInterval } ?? true
    }

    // MARK: - Antigravity

    /// Why agy can't be used, for the Antigravity section.
    public struct AgyLookupFailure: Equatable, Sendable {
        public var error: UsageError
        /// The message says more than "not found" (an Intel-only agy that would need Rosetta), so
        /// it is shown even when the path is auto-detected; a plain "not found" then just hides
        /// the section.
        public var isSpecific: Bool
    }

    /// `AntigravityClient.resolveBinary`'s error as the section shows it: its own text when that is
    /// specific, otherwise where the app looked.
    public static func agyLookupFailure(_ error: Error, customPath: String?) -> AgyLookupFailure {
        if case .toolMissing(let message)? = error as? UsageError, message != AntigravityClient.missingBinaryMessage {
            return AgyLookupFailure(error: .toolMissing(message), isSpecific: true)
        }
        let message = customPath.map { "Antigravity CLI not found at \($0)." } ?? "Antigravity CLI (agy) not found."
        return AgyLookupFailure(error: .toolMissing(message), isSpecific: false)
    }

    /// The popover shows the Antigravity section while agy is found, while a custom path is set (a
    /// wrong one is explained there), or while agy's lookup has something specific to say. With
    /// auto-detect, a missing agy just hides it.
    public static func showsAntigravitySection(enabled: Bool, agyAvailable: Bool, hasCustomPath: Bool, unusableReason: String?) -> Bool {
        enabled && (agyAvailable || hasCustomPath || unusableReason != nil)
    }
}

extension UsageWindow {
    /// True from the reset time on: these numbers are from before the reset and don't count any
    /// more, in the menu bar, the tooltip or the popover (see `StoreRules.resetPhase`).
    public func hasReset(now: Date) -> Bool {
        StoreRules.resetPhase(of: self, now: now) != .current
    }

    /// True once the reset time is more than `StoreRules.resetGracePeriod` in the past and no
    /// refresh has replaced the numbers yet.
    public func isAwaitingDataAfterReset(now: Date) -> Bool {
        StoreRules.resetPhase(of: self, now: now) == .awaitingData
    }
}
