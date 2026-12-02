import AppKit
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
    /// Why the agy that was found can't be used (e.g. an Intel-only build that would need Rosetta).
    /// Unlike a plain "not found", this keeps the Antigravity section up with an auto-detected
    /// path, and Settings shows it.
    @Published private(set) var antigravityUnusableReason: String?

    let settings: AppSettings
    let webSession: WebSessionManager
    let notifications: NotificationManager

    /// Keychain account (service `KeychainStore.service`) holding the pasted Cookie header.
    static let manualCookieAccount = "gemini-cookie-header"

    private enum Timing {
        /// `refreshAll(force: false)` and timer ticks skip a source started less than this ago.
        static let minRefreshInterval: TimeInterval = 30
        /// "Antigravity at most once per 2 minutes" (a little slack for timer tolerance).
        static let antigravityMinInterval: TimeInterval = 115
        static let statusInterval: TimeInterval = 10 * 60
        static let statusIncidentInterval: TimeInterval = 3 * 60
        static let wakeDelay: Duration = .seconds(5)
        /// After a failed web-session recovery, don't reload the hidden page on every refresh.
        static let webRecoveryBackoff: TimeInterval = 15 * 60
    }

    // MARK: Private state

    private var isStarted = false
    private var usageTimer: Timer?
    private var statusTimer: Timer?
    /// One-shot: fires at the earliest known window reset.
    private var resetTimer: Timer?
    /// The refresh that follows a reset by `StoreRules.resetRefreshDelay`.
    private var resetRefreshTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var wakeRefreshTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    // One lane per source: a source is never fetched twice at the same time.
    private lazy var geminiLane = RefreshLane { [weak self] in self?.updateRefreshingState() }
    private lazy var antigravityLane = RefreshLane { [weak self] in self?.updateRefreshingState() }
    private lazy var statusLane = RefreshLane { [weak self] in self?.updateRefreshingState() }

    // Created lazily so `init` (previews, CLI) never sets up networking.
    private lazy var geminiClient = GeminiWebClient()
    private lazy var statusClient = GoogleStatusClient()

    /// Bumped when credentials are replaced or removed; results of older fetches are dropped.
    private var geminiEpoch = 0
    /// Inputs each source's latest pass started with, and whether its result was dropped
    /// (settings observers skip no-op changes, but never a change back to a dropped pass's inputs).
    private var geminiPasses = StoreRules.RefreshInputs()
    private var antigravityPasses = StoreRules.RefreshInputs()
    private var statusPasses = StoreRules.RefreshInputs()
    /// `geminiInputs` that produced `gemini`, so numbers/e-mail of another account are never shown.
    private var geminiIdentity: String?
    /// `CookieHeaderBuilder.sessionFingerprint` of the session behind `gemini` ("" when it had no
    /// session cookie, nil when unknown). Tells when the browser switched Google accounts under the
    /// same settings, so the e-mail on screen may be another account's. Memory only: never
    /// persisted or logged.
    private var geminiSessionFingerprint: String?
    /// The latest session fingerprint seen per credential (`StoreRules.credential(ofIdentity:)`:
    /// all account indexes of a credential share its session cookies). A change means the
    /// notification memory of that credential's accounts may describe someone else. Memory only.
    private var credentialFingerprints: [String: String] = [:]
    private var geminiEmailLookup = StoreRules.EmailLookup()
    private var webRecoveryBlockedUntil: Date?

    private var profilesTask: Task<[BrowserProfile], Never>?
    /// Profile picked via `useBrowserProfile`, used if a rescan does not list it (yet).
    private var chosenProfile: BrowserProfile?

    init(settings: AppSettings, webSession: WebSessionManager, notifications: NotificationManager) {
        self.settings = settings
        self.webSession = webSession
        self.notifications = notifications
    }

    // MARK: Lifecycle

    /// Restores the cached snapshot, starts timers and wake observers, kicks off a refresh.
    func start() {
        guard !isStarted else { return }
        isStarted = true

        // Before the snapshot: cached Antigravity numbers are only restored while agy is there.
        antigravityAvailable = AntigravityClient.locateBinary(customPath: customAntigravityPath) != nil
        restoreSnapshot()
        reloadBrowserProfiles()
        loadManualCookieFlag()
        notifications.requestAuthorizationIfNeeded()

        scheduleUsageTimer(minutes: settings.refreshIntervalMinutes)
        scheduleStatusTimer()
        observeWake()
        observeSettings()

        Task { await webSession.reloadSessionState() }
        refreshAll(force: true)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        usageTimer?.invalidate()
        usageTimer = nil
        statusTimer?.invalidate()
        statusTimer = nil
        resetTimer?.invalidate()
        resetTimer = nil
        resetRefreshTask?.cancel()
        resetRefreshTask = nil
        wakeRefreshTask?.cancel()
        wakeRefreshTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        cancellables.removeAll()
        geminiLane.cancel()
        antigravityLane.cancel()
        statusLane.cancel()
    }

    // MARK: Refreshing

    /// Fire-and-forget refresh of every enabled source. `force` bypasses the min-interval guard.
    func refreshAll(force: Bool = false) {
        let now = Date()
        if force || geminiLane.isDue(minInterval: Timing.minRefreshInterval, now: now) {
            startGeminiRefresh(rerunIfBusy: false)
        }
        if force || antigravityLane.isDue(minInterval: Timing.antigravityMinInterval, now: now) {
            startAntigravityRefresh(rerunIfBusy: false)
        }
        if force || statusLane.isDue(minInterval: Timing.minRefreshInterval, now: now) {
            startStatusRefresh(rerunIfBusy: false)
        }
    }

    func refreshGemini() async {
        await startGeminiRefresh(rerunIfBusy: false).value
    }

    func refreshAntigravity() async {
        await startAntigravityRefresh(rerunIfBusy: false).value
    }

    func refreshStatus() async {
        await startStatusRefresh(rerunIfBusy: false).value
    }

    // MARK: Credentials

    /// Validates + stores a pasted cookie in the Keychain, switches the source to `.manual`, refreshes.
    /// Throws `UsageError` when the text holds no Google session cookie.
    func saveManualCookie(_ raw: String) throws {
        let header = CookieHeaderBuilder.normalizePastedHeader(raw)
        guard !header.isEmpty, CookieHeaderBuilder.looksLikeGoogleSession(header) else {
            throw UsageError.other("That doesn't contain a Google session cookie (SID / __Secure-1PSID). Copy the full Cookie header from gemini.google.com.")
        }
        try KeychainStore.save(header, account: Self.manualCookieAccount)
        hasManualCookie = true
        credentialsReplaced([.manual])
        settings.credentialSource = .manual
        startGeminiRefresh(rerunIfBusy: true)
    }

    func clearManualCookie() {
        KeychainStore.delete(account: Self.manualCookieAccount)
        hasManualCookie = false
        guard settings.credentialSource == .manual else { return }
        credentialsReplaced([.manual])
        settings.credentialSource = .none
        startGeminiRefresh(rerunIfBusy: true)
    }

    /// Switches to browser-cookie mode for `profile` and refreshes.
    func useBrowserProfile(_ profile: BrowserProfile) {
        chosenProfile = profile
        settings.browserProfileID = profile.id
        settings.credentialSource = .browser
        startGeminiRefresh(rerunIfBusy: true)
    }

    /// Re-scans installed browsers (no Keychain prompts).
    func reloadBrowserProfiles() {
        profilesTask = Task { [weak self] () -> [BrowserProfile] in
            let profiles = await Task.detached(priority: .utility) {
                BrowserCookieImporter().availableProfiles()
            }.value
            self?.browserProfiles = profiles
            return profiles
        }
    }

    /// Called after the sign-in window reports success: switches to `.webLogin` and refreshes.
    func didFinishWebLogin(success: Bool) {
        guard success else { return }
        credentialsReplaced([.webLogin])
        settings.credentialSource = .webLogin
        startGeminiRefresh(rerunIfBusy: true)
    }

    /// Forgets every credential (manual cookie, WebKit session, browser choice) and sets the
    /// source to `.none`.
    func signOut() async {
        // Synchronous part first, so no refresh can pick up the old credentials meanwhile.
        credentialsReplaced(Set(AppSettings.CredentialSource.allCases))
        clearManualCookie()
        settings.credentialSource = .none
        // The browser choice too: picking "Browser" again must not silently re-import its cookies.
        settings.browserProfileID = nil
        chosenProfile = nil
        BrowserCookieImporter.forgetCachedKeys()
        await webSession.signOut()
        startGeminiRefresh(rerunIfBusy: true)
    }

    // MARK: Derived values

    /// Fraction shown in the menu bar according to `settings.menuBarMetric` (nil = unknown).
    var menuBarFraction: Double? { menuBarFraction(at: Date()) }

    /// `menuBarFraction` at `now`: Gemini app numbers when that source is on and has data,
    /// otherwise Antigravity's (only while agy is found). Windows that have reset don't count.
    func menuBarFraction(at now: Date) -> Double? {
        StoreRules.menuBarFraction(
            metric: settings.menuBarMetric.storeRule,
            gemini: settings.geminiAppEnabled ? gemini : nil,
            antigravityWindows: settings.antigravityEnabled && antigravityAvailable ? (antigravity?.windows ?? []) : [],
            now: now
        )
    }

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
        self.antigravityUnusableReason = nil
    }

    // MARK: - Gemini app

    @discardableResult
    private func startGeminiRefresh(rerunIfBusy: Bool) -> Task<Void, Never> {
        geminiLane.run(rerunIfBusy: rerunIfBusy) { [weak self] in
            await self?.performGeminiRefresh()
        }
    }

    /// Settings that decide which account/credentials the Gemini numbers belong to.
    private var geminiInputs: String {
        StoreRules.geminiInputs(enabled: settings.geminiAppEnabled, identity: geminiCredentialIdentity)
    }

    /// Credential source, account index and browser profile: `geminiInputs` without the on/off
    /// flag. Owner of the Gemini notification memory (turning the source off and on again keeps it).
    private var geminiCredentialIdentity: String {
        StoreRules.geminiCredentialIdentity(
            source: settings.credentialSource.rawValue,
            accountIndex: settings.accountIndex,
            browserProfileID: settings.credentialSource == .browser ? settings.browserProfileID ?? "" : nil
        )
    }

    /// False once credentials/settings changed under a running fetch (its result must be dropped).
    private func isCurrentGemini(epoch: Int, inputs: String) -> Bool {
        epoch == geminiEpoch && inputs == geminiInputs && !Task.isCancelled
    }

    /// `isCurrentGemini`, recording a dropped result: a settings change back to `inputs` must
    /// still queue a pass (the change that dropped it may be undone within the debounce).
    private func keepsGeminiResult(epoch: Int, inputs: String) -> Bool {
        guard isCurrentGemini(epoch: epoch, inputs: inputs) else {
            geminiPasses.passDropped()
            return false
        }
        return true
    }

    private func performGeminiRefresh() async {
        let epoch = geminiEpoch
        let inputs = geminiInputs
        let identity = geminiCredentialIdentity
        let inputsChanged = geminiPasses.passStarted(with: inputs)

        guard settings.geminiAppEnabled else {
            if gemini != nil || geminiError != nil || geminiIdentity != nil {
                clearGeminiData(error: nil)
            }
            return
        }
        if inputsChanged {
            // The previous error was about other credentials.
            geminiError = nil
        }
        if gemini != nil, geminiIdentity != inputs {
            // Settings now point at other credentials: never show the previous account's numbers.
            clearGeminiData(error: geminiError)
        }

        let source = settings.credentialSource
        let accountIndex = settings.accountIndex
        let usageURL = GeminiWebClient.usageURL(accountIndex: accountIndex)

        var credentials: GeminiCredentials
        do {
            credentials = try await resolveCredentials(source: source, accountIndex: accountIndex, usageURL: usageURL)
        } catch {
            guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }
            geminiError = Self.usageError(from: error)
            return
        }
        guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }

        var result = await fetchGemini(with: credentials)
        // Credentials replaced or settings changed while the request ran: drop the result, success
        // or failure (the pass queued by that change fetches the current account).
        guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }
        if source == .webLogin, Self.isSignedOut(result), webRecoveryAllowed {
            // Google may only want fresher short-lived cookies: let the page rotate them, retry once.
            let recovered = await webSession.refreshSession(accountIndex: accountIndex)
            guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }
            if recovered, let header = await webSession.cookieHeader(for: usageURL) {
                guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }
                credentials = GeminiCredentials(cookieHeader: header, userAgent: WebSessionManager.safariUserAgent, accountIndex: accountIndex)
                result = await fetchGemini(with: credentials)
                guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }
            }
            if case .success = result {
                webRecoveryBlockedUntil = nil
            } else {
                webRecoveryBlockedUntil = Date().addingTimeInterval(Timing.webRecoveryBackoff)
            }
        }
        // Also after the recovery's last await (a nil cookie header skips the check above).
        guard keepsGeminiResult(epoch: epoch, inputs: inputs) else { return }

        switch result {
        case .failure(let error):
            // Keep showing the last good numbers, with the error line.
            geminiError = error
        case .success(var usage):
            let now = Date()
            let fingerprint = CookieHeaderBuilder.sessionFingerprint(credentials.cookieHeader) ?? ""
            // Compared with the session behind the data on screen; none known yet = the first
            // result since launch or since that data was cleared (a restored e-mail stays until a
            // lookup answers).
            let session = StoreRules.sessionChange(previous: geminiSessionFingerprint, current: fingerprint)
            geminiSessionFingerprint = fingerprint
            let emailPlan = StoreRules.planEmail(
                usageHasEmail: usage.accountEmail != nil,
                session: session,
                lookup: geminiEmailLookup,
                now: now
            )
            geminiEmailLookup = emailPlan.lookup
            if emailPlan.keepsShownEmail {
                usage.accountEmail = gemini?.accountEmail
            }
            // A browser profile can switch Google accounts under the same settings; its session
            // cookie tells. Then none of that credential's accounts may be compared with their
            // notification memory any more.
            let credential = StoreRules.credential(ofIdentity: identity)
            if let known = credentialFingerprints[credential], known != fingerprint {
                notifications.forgetGeminiWindows(.credential(ofIdentity: identity))
            }
            credentialFingerprints[credential] = fingerprint
            gemini = usage
            geminiIdentity = inputs
            geminiError = nil
            lastRefresh = now
            notifications.bindGeminiWindows(to: identity)
            notifications.evaluate(windows: usage.windows, sourceName: "Gemini app")
            saveSnapshot()
            scheduleResetRefresh()
            if emailPlan.looksUp {
                await lookUpAccountEmail(credentials: credentials, epoch: epoch, inputs: inputs)
            }
        }
    }

    /// The GraphQL answer has no e-mail; the /usage HTML does (display only). A lookup that finds
    /// none (an error, or a page without it) keeps what is shown and is retried after
    /// `StoreRules.emailRetryInterval`.
    private func lookUpAccountEmail(credentials: GeminiCredentials, epoch: Int, inputs: String) async {
        let page = try? await geminiClient.fetchUsageFromHTML(credentials: credentials)
        // Credentials or settings changed meanwhile: the data on screen isn't this lookup's.
        guard isCurrentGemini(epoch: epoch, inputs: inputs), geminiIdentity == inputs, gemini != nil else { return }
        let email = page?.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        geminiEmailLookup = StoreRules.emailLookupFinished(found: !email.isEmpty, lookup: geminiEmailLookup, now: Date())
        guard !email.isEmpty else { return }
        gemini?.accountEmail = email
        saveSnapshot()
    }

    private func fetchGemini(with credentials: GeminiCredentials) async -> Result<GeminiAppUsage, UsageError> {
        do {
            return .success(try await geminiClient.fetchUsage(credentials: credentials))
        } catch {
            return .failure(Self.usageError(from: error))
        }
    }

    private func resolveCredentials(
        source: AppSettings.CredentialSource,
        accountIndex: Int,
        usageURL: URL
    ) async throws -> GeminiCredentials {
        switch source {
        case .none:
            throw UsageError.notConfigured

        case .webLogin:
            guard let header = await webSession.cookieHeader(for: usageURL) else {
                throw UsageError.signedOut("Sign in with Google again.")
            }
            return GeminiCredentials(cookieHeader: header, userAgent: WebSessionManager.safariUserAgent, accountIndex: accountIndex)

        case .browser:
            guard let profileID = settings.browserProfileID,
                  let profile = await browserProfile(withID: profileID) else {
                throw UsageError.notConfigured
            }
            // Re-imported on every refresh (never persisted); may block on a Keychain prompt.
            let cookies = try await Task.detached(priority: .userInitiated) {
                try BrowserCookieImporter().cookies(for: profile, domainSuffixes: ["google.com"])
            }.value
            let header = CookieHeaderBuilder.header(for: usageURL, from: cookies)
            guard !header.isEmpty, CookieHeaderBuilder.looksLikeGoogleSession(header) else {
                throw UsageError.signedOut("No Google session found in \(profile.browser.displayName). Sign in to gemini.google.com there first.")
            }
            return GeminiCredentials(cookieHeader: header, userAgent: profile.browser.userAgent, accountIndex: accountIndex)

        case .manual:
            let account = Self.manualCookieAccount
            let stored = await Task.detached(priority: .userInitiated) {
                KeychainStore.load(account: account)
            }.value
            guard let header = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty else {
                hasManualCookie = false
                throw UsageError.notConfigured
            }
            hasManualCookie = true
            // The origin browser is unknown; Chrome's UA is the most likely match for a pasted header.
            return GeminiCredentials(cookieHeader: header, userAgent: BrowserKind.chrome.userAgent, accountIndex: accountIndex)
        }
    }

    private func browserProfile(withID id: String) async -> BrowserProfile? {
        if let match = browserProfiles.first(where: { $0.id == id }) {
            return match
        }
        // At launch the first refresh can run before the profile scan has finished.
        if profilesTask == nil {
            reloadBrowserProfiles()
        }
        if let scanned = await profilesTask?.value, let match = scanned.first(where: { $0.id == id }) {
            return match
        }
        if let chosenProfile, chosenProfile.id == id {
            return chosenProfile
        }
        return nil
    }

    private var webRecoveryAllowed: Bool {
        guard let until = webRecoveryBlockedUntil else { return true }
        return Date() >= until
    }

    /// New or removed credentials of `sources`: drop in-flight results and the previous session's
    /// data. A pasted cookie or a new sign-in may be another person even under the same settings,
    /// so what those sources' accounts were notified about is forgotten too.
    private func credentialsReplaced(_ sources: Set<AppSettings.CredentialSource>) {
        geminiEpoch &+= 1
        webRecoveryBlockedUntil = nil
        clearGeminiData(error: nil)
        let names = Set(sources.map(\.rawValue))
        credentialFingerprints = credentialFingerprints.filter {
            !names.contains(StoreRules.credentialSource(ofIdentity: $0.key))
        }
        notifications.forgetGeminiWindows(.sources(names))
    }

    private func clearGeminiData(error: UsageError?) {
        let hadData = gemini != nil || geminiIdentity != nil
        gemini = nil
        geminiError = error
        geminiIdentity = nil
        geminiSessionFingerprint = nil
        geminiEmailLookup = StoreRules.EmailLookup()
        if hadData {
            saveSnapshot()
        }
    }

    private func loadManualCookieFlag() {
        // With the pasted cookie in use, the first refresh reads the Keychain anyway.
        guard settings.credentialSource != .manual else { return }
        let account = Self.manualCookieAccount
        Task { [weak self] in
            // Attributes only: reading the secret here could raise a Keychain prompt at launch.
            let stored = await Task.detached(priority: .utility) {
                KeychainStore.exists(account: account)
            }.value
            if stored {
                self?.hasManualCookie = true
            }
        }
    }

    // MARK: - Antigravity

    @discardableResult
    private func startAntigravityRefresh(rerunIfBusy: Bool) -> Task<Void, Never> {
        antigravityLane.run(rerunIfBusy: rerunIfBusy) { [weak self] in
            await self?.performAntigravityRefresh()
        }
    }

    /// nil = auto-detect.
    private var customAntigravityPath: String? {
        let trimmed = settings.antigravityPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : (trimmed as NSString).expandingTildeInPath
    }

    private var antigravityInputs: String {
        "\(settings.antigravityEnabled ? "on" : "off")|\(customAntigravityPath ?? "")"
    }

    /// False once the settings changed under a running fetch, recording the dropped result.
    private func keepsAntigravityResult(inputs: String) -> Bool {
        guard inputs == antigravityInputs, !Task.isCancelled else {
            antigravityPasses.passDropped()
            return false
        }
        return true
    }

    private func performAntigravityRefresh() async {
        let inputs = antigravityInputs
        antigravityPasses.passStarted(with: inputs)

        guard settings.antigravityEnabled else {
            antigravityUnusableReason = nil
            if antigravity != nil || antigravityError != nil {
                antigravity = nil
                antigravityError = nil
                saveSnapshot()
            }
            return
        }
        let customPath = customAntigravityPath
        do {
            _ = try AntigravityClient.resolveBinary(customPath: customPath)
        } catch {
            // Keeps resolveBinary's specific text (an Intel-only agy that would need Rosetta), which
            // the popover and Settings show; otherwise says where we looked.
            let failure = StoreRules.agyLookupFailure(error, customPath: customPath)
            antigravityAvailable = false
            antigravityError = failure.error
            antigravityUnusableReason = failure.isSpecific ? failure.error.errorDescription : nil
            // Numbers from before agy went missing can't be refreshed: they must not linger in the
            // menu bar, tooltip or snapshot. They come back once agy is found again.
            if antigravity != nil {
                antigravity = nil
                saveSnapshot()
            }
            return
        }
        antigravityAvailable = true
        antigravityUnusableReason = nil

        do {
            let usage = try await AntigravityClient(customPath: customPath).fetchUsage()
            guard keepsAntigravityResult(inputs: inputs) else { return }
            antigravity = usage
            antigravityError = nil
            lastRefresh = Date()
            // Per group, so titles say which quota it is ("Antigravity (Claude + GPT) · Weekly limit at 75%").
            for group in usage.groups {
                notifications.evaluate(windows: group.windows, sourceName: "Antigravity (\(group.shortName))")
            }
            saveSnapshot()
            scheduleResetRefresh()
        } catch {
            guard keepsAntigravityResult(inputs: inputs) else { return }
            antigravityError = Self.usageError(from: error)
        }
    }

    // MARK: - Status

    @discardableResult
    private func startStatusRefresh(rerunIfBusy: Bool) -> Task<Void, Never> {
        statusLane.run(rerunIfBusy: rerunIfBusy) { [weak self] in
            await self?.performStatusRefresh()
        }
    }

    private var statusInputs: String {
        settings.trackedStatusServiceIDs.sorted().joined(separator: ",")
    }

    /// False once the tracked services changed under a running fetch, recording the dropped result.
    private func keepsStatusResult(inputs: String) -> Bool {
        guard inputs == statusInputs, !Task.isCancelled else {
            statusPasses.passDropped()
            return false
        }
        return true
    }

    private func performStatusRefresh() async {
        let inputs = statusInputs
        statusPasses.passStarted(with: inputs)
        // Re-arm the poll after every check (10 min, 3 min while an incident is active).
        defer { scheduleStatusTimer() }

        let services = settings.trackedStatusServices
        guard !services.isEmpty else {
            if status != nil || statusError != nil {
                status = nil
                statusError = nil
                saveSnapshot()
            }
            return
        }
        do {
            let fetched = try await statusClient.fetch(services: services)
            guard keepsStatusResult(inputs: inputs) else { return }
            let previous = status
            // One feed failed: keep the last known incidents of the services it covers (no false
            // "operational", no repeated banner once it loads again) and say what wasn't checked.
            let merged = NotificationRules.mergePartialStatus(fetched, previous: previous, tracked: services)
            status = merged.snapshot
            statusError = merged.unchecked.isEmpty
                ? nil
                : "Couldn't check \(merged.unchecked.map(\.name).joined(separator: ", "))."
            notifications.evaluateStatus(previous: previous, current: merged.snapshot)
            saveSnapshot()
        } catch {
            guard keepsStatusResult(inputs: inputs) else { return }
            statusError = Self.usageError(from: error).errorDescription ?? "Couldn't check Google's status pages."
        }
    }

    // MARK: - Timers, wake, settings

    private func scheduleUsageTimer(minutes: Int) {
        usageTimer?.invalidate()
        usageTimer = nil
        guard isStarted else { return }
        let interval = TimeInterval(max(1, minutes) * 60)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.usageTimerFired() }
        }
        timer.tolerance = min(30, interval / 10)
        RunLoop.main.add(timer, forMode: .common)
        usageTimer = timer
    }

    private func usageTimerFired() {
        let now = Date()
        if geminiLane.isDue(minInterval: Timing.minRefreshInterval, now: now) {
            startGeminiRefresh(rerunIfBusy: false)
        }
        if antigravityLane.isDue(minInterval: Timing.antigravityMinInterval, now: now) {
            startAntigravityRefresh(rerunIfBusy: false)
        }
    }

    private func scheduleStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = nil
        guard isStarted else { return }
        let incidentActive = !(status?.incidents.isEmpty ?? true)
        let interval = incidentActive ? Timing.statusIncidentInterval : Timing.statusInterval
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusTimerFired() }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    private func statusTimerFired() {
        statusTimer = nil
        // The refresh re-arms the timer when it finishes.
        startStatusRefresh(rerunIfBusy: false)
    }

    /// Arms a one-shot timer for the earliest reset time ahead among the windows on screen. At that
    /// moment the window stops counting everywhere at once (menu bar, tooltip and popover all use
    /// `UsageWindow.hasReset`), and its new numbers are fetched `StoreRules.resetRefreshDelay`
    /// later, so pre-reset usage never lingers until the next interval tick. Re-armed after the
    /// snapshot is restored and after each successful refresh.
    private func scheduleResetRefresh() {
        resetTimer?.invalidate()
        resetTimer = nil
        guard isStarted else { return }
        let windows = (gemini?.windows ?? []) + (antigravity?.windows ?? [])
        guard let nextReset = StoreRules.nextReset(of: windows, now: Date()) else { return }
        let timer = Timer(fire: nextReset, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetTimerFired() }
        }
        // Small: the status item and the popover re-render on this tick, not on their own clocks.
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        resetTimer = timer
    }

    private func resetTimerFired() {
        resetTimer = nil
        // Re-render now: the window that just reset stops counting even if the refresh fails.
        objectWillChange.send()
        resetRefreshTask?.cancel()
        resetRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(StoreRules.resetRefreshDelay))
            guard !Task.isCancelled else { return }
            self?.refreshAll(force: false)
        }
        // Arms the next reset (the one that just passed is ignored now); a successful refresh re-arms it again.
        scheduleResetRefresh()
    }

    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
    }

    private func systemDidWake() {
        wakeRefreshTask?.cancel()
        wakeRefreshTask = Task { [weak self] in
            // Give Wi-Fi a moment to come back.
            try? await Task.sleep(for: Timing.wakeDelay)
            guard !Task.isCancelled else { return }
            self?.refreshAll(force: false)
        }
    }

    private func observeSettings() {
        // @Published emits before the property changes: use the emitted value, or debounce.
        settings.$refreshIntervalMinutes
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] minutes in self?.scheduleUsageTimer(minutes: minutes) }
            .store(in: &cancellables)

        Publishers.MergeMany(
            settings.$credentialSource.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$browserProfileID.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$accountIndex.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$geminiAppEnabled.dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
        .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in self?.geminiSettingsChanged() }
        .store(in: &cancellables)

        // Debounced longer: the agy path is typed character by character.
        Publishers.Merge(
            settings.$antigravityEnabled.dropFirst().map { _ in () },
            settings.$antigravityPath.dropFirst().map { _ in () }
        )
        .debounce(for: .milliseconds(700), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in self?.antigravitySettingsChanged() }
        .store(in: &cancellables)

        settings.$trackedStatusServiceIDs
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.statusSettingsChanged() }
            .store(in: &cancellables)
    }

    private func geminiSettingsChanged() {
        // Another account, source or profile: its predecessor's numbers go now, not only when the
        // queued pass starts (a running pass finishes first, and its result is dropped).
        if gemini != nil, geminiIdentity != geminiInputs {
            clearGeminiData(error: nil)
        }
        guard geminiPasses.needsPass(for: geminiInputs) else { return }
        startGeminiRefresh(rerunIfBusy: true)
    }

    private func antigravitySettingsChanged() {
        antigravityAvailable = AntigravityClient.locateBinary(customPath: customAntigravityPath) != nil
        if antigravityAvailable {
            antigravityUnusableReason = nil
        }
        guard antigravityPasses.needsPass(for: antigravityInputs) else { return }
        startAntigravityRefresh(rerunIfBusy: true)
    }

    private func statusSettingsChanged() {
        guard statusPasses.needsPass(for: statusInputs) else { return }
        startStatusRefresh(rerunIfBusy: true)
    }

    private func updateRefreshingState() {
        let busy = geminiLane.isRunning || antigravityLane.isRunning || statusLane.isRunning
        if isRefreshing != busy {
            isRefreshing = busy
        }
    }

    // MARK: - Snapshot cache (no secrets: usage numbers, plan, e-mail, status only)

    private struct CachedSnapshot: Codable {
        var version: Int
        var gemini: GeminiAppUsage?
        /// Which settings produced `gemini` (credential source, account index, browser profile id).
        var geminiIdentity: String?
        /// When a lookup last found `gemini`'s account e-mail.
        var geminiEmailCheckedAt: Date?
        var antigravity: AntigravityUsage?
        var status: StatusSnapshot?
        var lastRefresh: Date?
    }

    private static let snapshotVersion = 1

    /// ~/Library/Application Support/GeminiUsageBar/snapshot.json
    private static var snapshotURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GeminiUsageBar", isDirectory: true)
            .appendingPathComponent("snapshot.json", isDirectory: false)
    }

    private func restoreSnapshot() {
        guard let url = Self.snapshotURL,
              let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(CachedSnapshot.self, from: data),
              cached.version == Self.snapshotVersion else {
            return
        }
        // Only show cached Gemini numbers if they belong to the currently configured credentials.
        if let usage = cached.gemini, StoreRules.restoresGeminiSnapshot(
            sourceEnabled: settings.geminiAppEnabled,
            cachedInputs: cached.geminiIdentity,
            currentInputs: geminiInputs
        ) {
            gemini = usage
            geminiIdentity = cached.geminiIdentity
            // Shown, but unconfirmed: the session behind it isn't known until the first refresh.
            geminiEmailLookup = StoreRules.EmailLookup(foundAt: cached.geminiEmailCheckedAt)
        }
        // Without agy the popover hides the section, so its old numbers must not reappear elsewhere.
        if settings.antigravityEnabled, antigravityAvailable {
            antigravity = cached.antigravity
        }
        if !settings.trackedStatusServiceIDs.isEmpty {
            status = cached.status
        }
        lastRefresh = cached.lastRefresh
        scheduleResetRefresh()
    }

    /// Only the started (app) store persists: previews and CLI runs must never clobber the cache.
    private func saveSnapshot() {
        guard isStarted, let url = Self.snapshotURL else { return }
        let snapshot = CachedSnapshot(
            version: Self.snapshotVersion,
            gemini: gemini,
            geminiIdentity: gemini == nil ? nil : geminiIdentity,
            geminiEmailCheckedAt: gemini == nil ? nil : geminiEmailLookup.foundAt,
            antigravity: antigravity,
            status: status,
            lastRefresh: lastRefresh
        )
        do {
            let data = try JSONEncoder().encode(snapshot)
            // Mode 0600 from the first byte, replaced atomically (holds the account e-mail).
            try PrivateFile.write(data, to: url)
        } catch {
            // Best-effort cache; the next successful refresh tries again.
        }
    }

    // MARK: - Helpers

    private static func usageError(from error: Error) -> UsageError {
        if let usageError = error as? UsageError { return usageError }
        if let urlError = error as? URLError { return .network(urlError.localizedDescription) }
        return .other(error.localizedDescription)
    }

    private static func isSignedOut(_ result: Result<GeminiAppUsage, UsageError>) -> Bool {
        if case .failure(.signedOut) = result { return true }
        return false
    }
}

// MARK: - Refresh lane

/// Serializes the refreshes of one source: never two fetches at once. Callers that changed the
/// inputs while a fetch runs (`rerunIfBusy`) get one more pass right after it; others just join it.
@MainActor
private final class RefreshLane {
    private(set) var task: Task<Void, Never>?
    /// When the latest pass started (min-interval guards).
    private(set) var lastStarted: Date?
    private var rerunRequested = false
    private let onStateChange: @MainActor () -> Void

    init(onStateChange: @escaping @MainActor () -> Void) {
        self.onStateChange = onStateChange
    }

    var isRunning: Bool { task != nil }

    func isDue(minInterval: TimeInterval, now: Date) -> Bool {
        guard let lastStarted else { return true }
        return now.timeIntervalSince(lastStarted) >= minInterval
    }

    @discardableResult
    func run(rerunIfBusy: Bool, _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let task {
            if rerunIfBusy { rerunRequested = true }
            return task
        }
        let task = Task { @MainActor [weak self] in
            repeat {
                self?.rerunRequested = false
                self?.lastStarted = Date()
                await operation()
            } while self?.rerunRequested == true && !Task.isCancelled
            self?.task = nil
            self?.onStateChange()
        }
        self.task = task
        onStateChange()
        return task
    }

    func cancel() {
        task?.cancel()
    }
}
