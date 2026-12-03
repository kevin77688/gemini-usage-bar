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

    /// Where the menu bar number comes from (the app's `AppSettings.MenuBarSource`).
    public enum MenuBarSource: String, CaseIterable, Sendable {
        case geminiApp, antigravity
    }

    /// Which limit the menu bar number shows (the app's `AppSettings.MenuBarWindow`).
    public enum MenuBarWindow: String, CaseIterable, Sendable {
        case fiveHour, weekly, highest
    }

    /// The menu bar choice stored in settings.
    public struct MenuBarChoice: Equatable, Sendable {
        public var source: MenuBarSource
        public var window: MenuBarWindow
        /// True when the stored values were in the v1.0.0 format and must be written back.
        public var migrated: Bool

        public init(source: MenuBarSource, window: MenuBarWindow, migrated: Bool = false) {
            self.source = source
            self.window = window
            self.migrated = migrated
        }
    }

    /// Reads the stored menu bar choice. Up to v1.0.0 a single `menu_bar_metric` held 5-hour,
    /// weekly, highest or "antigravity" (Antigravity's highest window); it now holds the window
    /// only, next to a separate source. A stored "antigravity" becomes Antigravity + highest
    /// (unless a source is stored too) and is reported as migrated, so the caller writes both
    /// values back: otherwise a later window change would lose the Antigravity source.
    public static func menuBarChoice(storedWindow: String?, storedSource: String?) -> MenuBarChoice {
        let source = storedSource.flatMap(MenuBarSource.init(rawValue:))
        if storedWindow == "antigravity" {
            return MenuBarChoice(source: source ?? .antigravity, window: .highest, migrated: true)
        }
        return MenuBarChoice(
            source: source ?? .geminiApp,
            window: storedWindow.flatMap(MenuBarWindow.init(rawValue:)) ?? .highest
        )
    }

    /// The fraction the menu bar shows (nil = unknown); windows that have reset don't count.
    /// - `.geminiApp`: the Gemini app's chosen window while that source is on and has data,
    ///   otherwise Antigravity's.
    /// - `.antigravity`: Antigravity's only — the highest of its model groups' windows of the chosen
    ///   kind (5-hour, weekly, or any for highest); nil while agy has no data, never the Gemini
    ///   app's number.
    /// - Parameters:
    ///   - gemini: the Gemini app usage; nil when that source is off or has no data.
    ///   - antigravityWindows: every Antigravity window; empty when that source is off or agy is
    ///     unavailable.
    public static func menuBarFraction(
        source: MenuBarSource,
        window: MenuBarWindow,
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
        guard source == .geminiApp, let gemini else {
            switch window {
            case .fiveHour: return highest(antigravityWindows.filter { $0.kind == .fiveHour })
            case .weekly: return highest(antigravityWindows.filter { $0.kind == .weekly })
            case .highest: return highest(antigravityWindows)
            }
        }
        switch window {
        case .fiveHour: return live(gemini.fiveHour)?.usedFraction
        case .weekly: return live(gemini.weekly)?.usedFraction
        case .highest: return highest(gemini.windows)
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
        /// How far the e-mail on screen is known to belong to the numbers on screen.
        public enum Standing: Equatable, Sendable {
            /// Shown with the numbers it was saved with (restored from the snapshot), or none is
            /// shown.
            case unverified
            /// Kept above fresh numbers whose session it was never checked against (the first
            /// result after launch). It may be another account's: it stays only while the lookup
            /// started with those numbers runs, goes if that lookup finds no e-mail, and is never
            /// saved with them.
            case provisional
            /// Found for the session behind the numbers on screen.
            case confirmed
        }

        /// When a lookup last found the e-mail on screen (persisted with the snapshot).
        public var foundAt: Date?
        /// When the latest lookup found none.
        public var failedAt: Date?
        public var standing: Standing

        public init(foundAt: Date? = nil, failedAt: Date? = nil, standing: Standing = .unverified) {
            self.foundAt = foundAt
            self.failedAt = failedAt
            self.standing = standing
        }

        public var isConfirmed: Bool { standing == .confirmed }

        /// Whether the snapshot may store the e-mail on screen with the numbers on screen. Saved,
        /// a provisional one would label those numbers again after the next launch.
        public var savesEmail: Bool { standing != .provisional }
    }

    /// The account e-mail on screen and its lookup state.
    public struct ShownEmail: Equatable, Sendable {
        public var email: String?
        public var lookup: EmailLookup

        public init(email: String?, lookup: EmailLookup) {
            self.email = email
            self.lookup = lookup
        }
    }

    public struct EmailPlan: Equatable, Sendable {
        /// The e-mail to show with the new numbers.
        public var email: String?
        /// Fetch the /usage page for the e-mail now.
        public var looksUp: Bool
        public var lookup: EmailLookup

        public init(email: String?, looksUp: Bool, lookup: EmailLookup) {
            self.email = email
            self.looksUp = looksUp
            self.lookup = lookup
        }
    }

    /// What a successful Gemini result means for the account e-mail.
    /// - Parameters:
    ///   - usageEmail: the e-mail the result carries itself (the HTML fetch path).
    ///   - shownEmail: the e-mail on screen with the previous numbers.
    public static func planEmail(usageEmail: String?, shownEmail: String?, session: SessionChange, lookup: EmailLookup, now: Date) -> EmailPlan {
        if let own = normalizedEmail(usageEmail) {
            return EmailPlan(email: own, looksUp: false, lookup: EmailLookup(foundAt: now, standing: .confirmed))
        }
        let retryAllowed = lookup.failedAt.map { now.timeIntervalSince($0) >= emailRetryInterval } ?? true
        let shownEmail = normalizedEmail(shownEmail)
        switch session {
        case .switched:
            // The e-mail on screen may be another account's: drop it and look the new one up (the
            // old session's back-off doesn't apply).
            return EmailPlan(email: nil, looksUp: true, lookup: EmailLookup())
        case .same where lookup.isConfirmed:
            let due = lookup.foundAt.map { now.timeIntervalSince($0) >= emailRecheckInterval } ?? true
            return EmailPlan(email: shownEmail, looksUp: due && retryAllowed, lookup: lookup)
        case .same, .unknown:
            // Nothing ties the e-mail on screen to these numbers' session (it was restored from the
            // snapshot, or its lookup never answered): it stays only while a lookup checks it now.
            guard retryAllowed else {
                return EmailPlan(email: nil, looksUp: false, lookup: EmailLookup(failedAt: lookup.failedAt))
            }
            guard let shownEmail else {
                return EmailPlan(email: nil, looksUp: true, lookup: EmailLookup(failedAt: lookup.failedAt))
            }
            return EmailPlan(
                email: shownEmail,
                looksUp: true,
                lookup: EmailLookup(foundAt: lookup.foundAt, failedAt: lookup.failedAt, standing: .provisional)
            )
        }
    }

    /// The e-mail on screen after a lookup.
    /// - Parameter pageEmail: the e-mail the /usage page named; nil when the lookup failed
    ///   (offline, rate limited) or the page named none (it changed).
    public static func emailLookupFinished(pageEmail: String?, shownEmail: String?, lookup: EmailLookup, now: Date) -> ShownEmail {
        if let found = normalizedEmail(pageEmail) {
            return ShownEmail(email: found, lookup: EmailLookup(foundAt: now, standing: .confirmed))
        }
        if lookup.isConfirmed {
            // A failed re-check under the same session: its e-mail still holds.
            var failed = lookup
            failed.failedAt = now
            return ShownEmail(email: normalizedEmail(shownEmail), lookup: failed)
        }
        // Nothing confirmed the e-mail kept for these numbers, and it may be another account's
        // (signed out and in again while the app wasn't running): it goes until a retry finds one.
        return ShownEmail(email: nil, lookup: EmailLookup(failedAt: now))
    }

    private static func normalizedEmail(_ email: String?) -> String? {
        guard let trimmed = email?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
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

    // MARK: - Browser profiles and Full Disk Access

    /// What the store does with a finished browser profile scan (`UsageStore.reloadBrowserProfiles`).
    public struct ProfileScanOutcome: Equatable, Sendable {
        /// Replace the published profile list.
        public var publishes: Bool
        /// Run the Gemini refresh again.
        public var rerunsRefresh: Bool

        public init(publishes: Bool, rerunsRefresh: Bool) {
            self.publishes = publishes
            self.rerunsRefresh = rerunsRefresh
        }
    }

    /// Only the latest scan is published (an older one finishing late is dropped), and only a list
    /// that changed. When a profile the previous list flagged as needing Full Disk Access is no
    /// longer flagged (a grant made in System Settings reached the app) while browser cookies are
    /// in use and the last refresh failed for lack of that access, the refresh runs again: its
    /// error is stale. Nothing else re-reads browser cookies, which for Chromium browsers means a
    /// Keychain read; access taken away shows in the next regular refresh.
    public static func profileScanFinished(
        isLatestScan: Bool,
        previous: [BrowserProfile],
        scanned: [BrowserProfile],
        usesBrowserCookies: Bool,
        geminiError: UsageError?
    ) -> ProfileScanOutcome {
        guard isLatestScan, scanned != previous else { return ProfileScanOutcome(publishes: false, rerunsRefresh: false) }
        func flagged(_ profiles: [BrowserProfile]) -> Set<String> {
            Set(profiles.filter(\.needsFullDiskAccess).map(\.id))
        }
        var failedForAccess = false
        if case .permissionDenied? = geminiError { failedForAccess = true }
        let accessLifted = !flagged(previous).subtracting(flagged(scanned)).isEmpty
        return ProfileScanOutcome(publishes: true, rerunsRefresh: usesBrowserCookies && failedForAccess && accessLifted)
    }

    /// Opening the popover re-scans browser profiles only while the popover can show them or an
    /// error about them: browser cookies in use, or the setup card up. Every scan makes macOS log
    /// a denied access to each browser folder it protects, so it isn't done for everyone.
    public static func rescansBrowsersOnPopoverOpen(usesBrowserCookies: Bool, showsSetupCard: Bool) -> Bool {
        usesBrowserCookies || showsSetupCard
    }

    /// Settings → Account offers the Full Disk Access pane ("Open Privacy Settings…") while the
    /// selected browser profile needs that access, while the last read failed for lack of it, or
    /// while a profile is to be chosen (none selected yet, or the user is picking one) and a
    /// listed one needs it. Not merely because Safari, which always needs it, is installed.
    public static func offersFullDiskAccessSettings(
        selected: BrowserProfile?,
        choosingProfile: Bool,
        listed: [BrowserProfile],
        usesBrowserCookies: Bool,
        geminiError: UsageError?
    ) -> Bool {
        if selected?.needsFullDiskAccess == true { return true }
        if usesBrowserCookies, case .permissionDenied? = geminiError { return true }
        return (choosingProfile || selected == nil) && listed.contains(where: \.needsFullDiskAccess)
    }

    /// The setup card mentions Full Disk Access (and offers its pane) while privacy protection
    /// hides a listed browser's profiles. Safari's flag alone doesn't count: Safari always needs
    /// that access, and its menu item says so.
    public static func setupCardMentionsFullDiskAccess(listed: [BrowserProfile]) -> Bool {
        listed.contains { $0.needsFullDiskAccess && $0.browser != .safari }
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
