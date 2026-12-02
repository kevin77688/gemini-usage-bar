import Foundation

// The app store's async wiring, kept apart from `UsageStore` (AppKit, WebKit, UserDefaults) so the
// checks can drive it with fakes (GeminiUsageChecks/StoreChecks): the gate that drops the results
// of passes overtaken by new credentials or other settings, the order of a Gemini app pass with
// that gate after every await, and the timers around a window's reset. See docs/DESIGN.md §4.2.

// MARK: - Refresh gate

/// One source's guard against stale results. A pass takes a ticket when it starts and, after each
/// await, goes on (and shows anything) only while that ticket is current: no new or removed
/// credentials since, the same configured inputs, and not cancelled.
@MainActor
public final class RefreshGate {
    /// What a pass started with.
    public struct Ticket: Equatable, Sendable {
        public let epoch: Int
        public let inputs: String
    }

    /// Thrown by `step` when the pass was overtaken: it ends without showing anything.
    public struct Dropped: Error, Equatable {}

    private let configuredInputs: @MainActor () -> String
    private var epoch = 0
    private var passes = StoreRules.RefreshInputs()

    /// - Parameter inputs: the settings a pass would fetch for now (`StoreRules.geminiInputs`).
    public init(inputs: @escaping @MainActor () -> String) {
        configuredInputs = inputs
    }

    /// Starts a pass with the inputs configured now. `inputsChanged`: the previous pass fetched
    /// for other settings, so an error on screen is about those.
    public func begin() -> (ticket: Ticket, inputsChanged: Bool) {
        let inputs = configuredInputs()
        let changed = passes.passStarted(with: inputs)
        return (Ticket(epoch: epoch, inputs: inputs), changed)
    }

    /// New or removed credentials: the result of every pass running now is dropped, even under
    /// unchanged settings (a pasted cookie or a new sign-in may be another person).
    public func credentialsReplaced() {
        epoch &+= 1
    }

    public func isCurrent(_ ticket: Ticket) -> Bool {
        ticket.epoch == epoch && ticket.inputs == configuredInputs() && !Task.isCancelled
    }

    /// `isCurrent`, recording a dropped result: a settings change back to the ticket's inputs (A →
    /// B → A within the debounce) still needs a pass, as nothing on screen is A's latest.
    public func keeps(_ ticket: Ticket) -> Bool {
        guard isCurrent(ticket) else {
            passes.passDropped()
            return false
        }
        return true
    }

    /// Awaits `operation`, then the gate. Every await of a pass goes through here, so nothing it
    /// learns after credentials or settings changed under it reaches the screen.
    /// - Throws: `Dropped` when the ticket is no longer current (recorded, see `keeps`).
    public func step<Value>(_ ticket: Ticket, _ operation: () async -> Value) async throws -> Value {
        let value = await operation()
        guard keeps(ticket) else { throw Dropped() }
        return value
    }

    /// Whether a settings change needs a pass: the configured inputs aren't the latest pass's, or
    /// that pass's result was dropped.
    public var needsPass: Bool {
        passes.needsPass(for: configuredInputs())
    }
}

// MARK: - Gemini app pass

/// What a Gemini app pass needs from the app (`UsageStore`): the steps that wait and their effects
/// on what is shown. `GeminiRefreshPass` calls each one only while its ticket is current, so the
/// settings they read are the ones the pass started with.
@MainActor
public protocol GeminiPassEnvironment: AnyObject {
    /// The Gemini app source's gate.
    var gate: RefreshGate { get }
    /// The source is the in-app Google sign-in and its last recovery isn't backed off: a
    /// signed-out answer may only mean Google wants fresher short-lived cookies.
    var recoversWebSession: Bool { get }

    /// The pass begins (nothing awaited yet). False when the source is off: the pass ends.
    func passStarted(inputsChanged: Bool) -> Bool
    func resolveCredentials() async -> Result<GeminiCredentials, UsageError>
    func fetchUsage(with credentials: GeminiCredentials) async -> Result<GeminiAppUsage, UsageError>
    /// Lets the hidden sign-in page rotate the session cookies; true when it loaded.
    func renewWebSession() async -> Bool
    /// The renewed web session's credentials; nil without session cookies.
    func renewedWebCredentials() async -> GeminiCredentials?
    func webSessionRecoveryFinished(succeeded: Bool)
    func show(_ error: UsageError)
    /// Shows fresh numbers. True when the account e-mail is to be looked up now.
    func show(_ usage: GeminiAppUsage, credentials: GeminiCredentials) -> Bool
    /// The account e-mail on the /usage page; nil when the lookup failed or the page named none.
    func lookUpAccountEmail(with credentials: GeminiCredentials) async -> String?
    func showLookedUpEmail(_ email: String?)
}

/// One Gemini app refresh: credentials, usage, at most one web-session recovery, then the account
/// e-mail. Every await goes through `RefreshGate.step`, so a pass overtaken by new credentials,
/// other settings or cancellation shows nothing more (the change that overtook it queues the next
/// pass).
@MainActor
public enum GeminiRefreshPass {
    public static func run(_ env: some GeminiPassEnvironment) async {
        let gate = env.gate
        let (ticket, inputsChanged) = gate.begin()
        guard env.passStarted(inputsChanged: inputsChanged) else { return }
        do {
            var credentials: GeminiCredentials
            switch try await gate.step(ticket, { await env.resolveCredentials() }) {
            case .failure(let error):
                env.show(error)
                return
            case .success(let resolved):
                credentials = resolved
            }
            var result = try await gate.step(ticket) { await env.fetchUsage(with: credentials) }
            if case .failure(.signedOut) = result, env.recoversWebSession {
                if try await gate.step(ticket, { await env.renewWebSession() }),
                   let renewed = try await gate.step(ticket, { await env.renewedWebCredentials() }) {
                    credentials = renewed
                    result = try await gate.step(ticket) { await env.fetchUsage(with: renewed) }
                }
                env.webSessionRecoveryFinished(succeeded: (try? result.get()) != nil)
            }
            switch result {
            case .failure(let error):
                // The last good numbers stay, with the error line.
                env.show(error)
            case .success(let usage):
                guard env.show(usage, credentials: credentials) else { return }
                let lookupCredentials = credentials
                let email = try await gate.step(ticket) { await env.lookUpAccountEmail(with: lookupCredentials) }
                env.showLookedUpEmail(email)
            }
        } catch {
            // `RefreshGate.Dropped`: recorded by the gate.
        }
    }
}

// MARK: - Reset timer

/// At the earliest reset time ahead among the windows on screen, the window stops counting
/// everywhere at once (`onReset` re-renders: the menu bar, tooltip and popover all use
/// `UsageWindow.hasReset`), and `StoreRules.resetRefreshDelay` later its new numbers are fetched
/// (`onRefresh`), so pre-reset usage never lingers until the next interval tick. Timers come from
/// `startTimer`, so the checks run this on a fake clock.
@MainActor
public final class ResetRefreshTimer {
    /// Starts a one-shot timer running `action` at `date`; returns what cancels it.
    public typealias StartTimer = @MainActor (_ date: Date, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void

    private let now: @MainActor () -> Date
    private let startTimer: StartTimer
    private let windows: @MainActor () -> [UsageWindow]
    private let onReset: @MainActor () -> Void
    private let onRefresh: @MainActor () -> Void
    private var cancelReset: (@MainActor () -> Void)?
    private var cancelRefresh: (@MainActor () -> Void)?

    /// The reset the timer is armed for.
    public private(set) var armedReset: Date?
    /// When the refresh after the latest reset is due.
    public private(set) var pendingRefresh: Date?

    public init(
        now: @escaping @MainActor () -> Date,
        startTimer: @escaping StartTimer,
        windows: @escaping @MainActor () -> [UsageWindow],
        onReset: @escaping @MainActor () -> Void,
        onRefresh: @escaping @MainActor () -> Void
    ) {
        self.now = now
        self.startTimer = startTimer
        self.windows = windows
        self.onReset = onReset
        self.onRefresh = onRefresh
    }

    /// Arms the timer for the earliest reset ahead among `windows()`, replacing the armed one.
    /// Call whenever the windows on screen change (snapshot restored, successful refresh).
    public func arm() {
        arm(after: now())
    }

    /// Cancels both timers.
    public func stop() {
        cancelReset?()
        cancelReset = nil
        armedReset = nil
        cancelRefresh?()
        cancelRefresh = nil
        pendingRefresh = nil
    }

    private func arm(after reference: Date) {
        cancelReset?()
        cancelReset = nil
        armedReset = nil
        guard let reset = StoreRules.nextReset(of: windows(), now: reference) else { return }
        armedReset = reset
        cancelReset = startTimer(reset) { [weak self] in self?.resetPassed(reset) }
    }

    private func resetPassed(_ reset: Date) {
        cancelReset = nil
        armedReset = nil
        // Now, even if the refresh fails: the window that just reset stops counting.
        onReset()
        // One refresh, after the latest of resets close together.
        cancelRefresh?()
        let passed = max(now(), reset)
        let refreshAt = passed.addingTimeInterval(StoreRules.resetRefreshDelay)
        pendingRefresh = refreshAt
        cancelRefresh = startTimer(refreshAt) { [weak self] in
            guard let self else { return }
            self.cancelRefresh = nil
            self.pendingRefresh = nil
            self.onRefresh()
        }
        // The next reset; never this one again, even if the clock reads a hair before it.
        arm(after: passed)
    }
}
