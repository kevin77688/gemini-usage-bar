import Foundation

/// The Gemini app's notification memory per Google account. The window ids ("gemini.weekly") are
/// the same for every account, so the memory has an owner: the credential identity that produced
/// the usage (`StoreRules.geminiCredentialIdentity`, setting values only, no secrets).
///
/// The current owner's windows live in the ordinary window memory, which
/// `NotificationRules.evaluateUsage` reads and writes. Other owners' windows are parked, most
/// recently used first, and come back with their owner, so switching account 0 → 1 → 0 neither
/// repeats account 0's alerts nor compares one account's usage with another's. At most `limit`
/// owners are remembered in all (the current one included); the least recently used go first.
public enum NotificationOwnerMemory {
    public typealias Memory = [String: NotificationRules.WindowMemory]

    public static let defaultLimit = 8

    /// One owner's parked windows.
    public struct Parked: Codable, Equatable, Sendable {
        public var owner: String
        public var windows: Memory

        public init(owner: String, windows: Memory) {
            self.owner = owner
            self.windows = windows
        }
    }

    public struct State: Equatable, Sendable {
        /// Every window's memory: the current owner's Gemini windows and other sources' windows.
        public var memory: Memory
        /// Owner of the Gemini windows in `memory`; nil when unknown (an upgrade from before
        /// owners were stored) or forgotten.
        public var owner: String?
        /// Other owners, most recently used first.
        public var parked: [Parked]

        public init(memory: Memory, owner: String?, parked: [Parked]) {
            self.memory = memory
            self.owner = owner
            self.parked = parked
        }
    }

    /// Whose memory to forget.
    public enum Scope: Equatable, Sendable {
        case all
        /// Every account of these credential sources ("manual", "webLogin"): new credentials, so
        /// any of them may be someone else now.
        case sources(Set<String>)
        /// Every account index of the credential behind this identity: its session changed.
        case credential(ofIdentity: String)

        public func matches(_ owner: String) -> Bool {
            switch self {
            case .all:
                return true
            case .sources(let sources):
                return sources.contains(StoreRules.credentialSource(ofIdentity: owner))
            case .credential(let identity):
                return StoreRules.credential(ofIdentity: owner) == StoreRules.credential(ofIdentity: identity)
            }
        }
    }

    /// Makes `owner` the current owner before its usage is evaluated: the current owner's Gemini
    /// windows are parked and `owner`'s come back (none if it has none), silently. A memory without
    /// a known owner is adopted (an upgrade keeps its memory without repeating alerts), unless
    /// `owner` has parked windows of its own. Other sources' windows are untouched.
    public static func bind(_ state: State, to owner: String, windowPrefix: String, limit: Int = defaultLimit) -> State {
        guard state.owner != owner else { return state }
        let current = state.memory.filter { $0.key.hasPrefix(windowPrefix) }
        let returning = state.parked.first { $0.owner == owner }?.windows
        var parked = state.parked.filter { $0.owner != owner && $0.owner != state.owner }
        let windows: Memory
        if let previous = state.owner {
            if !current.isEmpty {
                parked.insert(Parked(owner: previous, windows: current), at: 0)
            }
            windows = returning ?? [:]
        } else {
            windows = returning ?? current
        }
        parked = Array(parked.prefix(max(0, limit - 1)))
        let memory = NotificationRules.forgetMemory(state.memory, windowPrefix: windowPrefix)
            .merging(windows) { _, new in new }
        return State(memory: memory, owner: owner, parked: parked)
    }

    /// One Gemini app result's notification step, in the only safe order: forget `scope` (the
    /// session behind the credential changed), make `owner` the current owner (`bind`), then
    /// evaluate `owner`'s `windows` against its own memory. One function, so no caller can compare
    /// one account's usage with another account's memory, or with memory it was about to forget.
    public static func evaluate(
        _ state: State,
        windows: [UsageWindow],
        owner: String,
        forgetting scope: Scope?,
        thresholds: [Int],
        now: Date,
        windowPrefix: String,
        limit: Int = defaultLimit
    ) -> (state: State, events: [NotificationRules.UsageEvent]) {
        var state = scope.map { forget(state, scope: $0, windowPrefix: windowPrefix) } ?? state
        state = bind(state, to: owner, windowPrefix: windowPrefix, limit: limit)
        let outcome = NotificationRules.evaluateUsage(windows: windows, memory: state.memory, thresholds: thresholds, now: now)
        state.memory = outcome.memory
        return (state, outcome.events)
    }

    /// Forgets the Gemini windows of the owners in `scope`, silently. A current memory without a
    /// known owner is always forgotten (it may belong to anyone).
    public static func forget(_ state: State, scope: Scope, windowPrefix: String) -> State {
        var state = state
        if state.owner.map(scope.matches) ?? true {
            state.memory = NotificationRules.forgetMemory(state.memory, windowPrefix: windowPrefix)
            state.owner = nil
        }
        state.parked.removeAll { scope.matches($0.owner) }
        return state
    }
}
