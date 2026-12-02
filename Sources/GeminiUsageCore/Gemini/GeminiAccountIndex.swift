import Foundation

// Google multi-login ("/u/<n>/") helpers shared by `GeminiWebClient` and the app's
// "Sign in to Google" window. See docs/DESIGN.md §1.1 (multi-login) and §4.3 (web login).

extension GeminiWebClient {
    /// The Google account index a URL addresses: the `<n>` of a `/u/<n>/…` path, else of an
    /// `authuser=<n>` query item. Any other URL (`/app`, `authuser=<e-mail>`, …) addresses the
    /// default account, 0.
    public static func accountIndex(in url: URL) -> Int {
        let components = url.path.split(separator: "/")
        if components.count >= 2, components[0] == "u", let index = accountNumber(components[1]) {
            return index
        }
        if let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "authuser" })?.value,
           let index = accountNumber(value) {
            return index
        }
        return 0
    }

    /// Google's "add another account" sign-in, continuing to account `n`'s usage page:
    /// `https://accounts.google.com/AddSession?continue=<percent-encoded usageURL(accountIndex: n)>`.
    public static func addSessionURL(accountIndex: Int) -> URL {
        let target = usageURL(accountIndex: accountIndex).absoluteString
        return URL(string: "https://accounts.google.com/AddSession?continue=\(strictlyEncoded(target))")!
    }

    private static func accountNumber<S: StringProtocol>(_ text: S) -> Int? {
        guard let index = Int(text), index >= 0 else { return nil }
        return index
    }
}

/// What the in-app "Sign in to Google" window may count as a finished sign-in, and which pages it
/// may show. Pure state (no WebKit), so the checks can drive it; the window feeds it every
/// main-frame navigation and every signed-in gemini.google.com page it finishes loading.
///
/// The window is opened for one account index n and succeeds only on a signed-in page of account n:
/// Google answers an index it has no account for with another account's page (`/u/1/usage` →
/// `/u/0/app`), which must not count. The first time that happens the window offers Google's
/// add-account sign-in for n; later mismatches only explain that Google has no account n (no loop).
/// A window opened while a session already exists ("Sign In Again…") succeeds only after a
/// navigation went through accounts.google.com, so it does not close on the page it opened with;
/// on that page the user may keep the session instead (`Outcome.keptSession`).
public struct GeminiSignInFlow: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        /// Account n is signed in: close the window and report success.
        case signedIn
        /// Account n's page, but nothing went through Google's sign-in since the window opened on an
        /// existing session: keep the window open (the user may keep that session).
        case alreadySignedIn
        /// First time Google showed account `opened` instead of n: load `addAccountURL` (Google's
        /// add-account sign-in, continuing to account n).
        case offerAddAccount(opened: Int, addAccountURL: URL)
        /// Google showed account `opened` again: it has no account n. Keep the window open for the
        /// user to close.
        case accountUnavailable(opened: Int)
    }

    /// The account index the window signs in (`/u/<n>/`).
    public let accountIndex: Int
    /// True when a session existed before the window opened.
    public let requiresSignInNavigation: Bool
    /// A main-frame navigation went through accounts.google.com.
    public private(set) var passedThroughSignIn = false
    /// The add-account sign-in was offered (it is offered at most once).
    public private(set) var offeredAddAccount = false

    public init(accountIndex: Int, sessionExisted: Bool) {
        self.accountIndex = max(0, accountIndex)
        self.requiresSignInNavigation = sessionExisted
    }

    /// Call for every main-frame navigation the window allows: requests, redirects and commits.
    public mutating func noteNavigation(to url: URL?) {
        if let url, Self.isSignInURL(url) {
            passedThroughSignIn = true
        }
    }

    /// Call when a gemini.google.com page finished loading signed in (`url` = the page's URL).
    public mutating func verdict(forSignedInPage url: URL) -> Verdict {
        let opened = GeminiWebClient.accountIndex(in: url)
        if opened == accountIndex {
            return requiresSignInNavigation && !passedThroughSignIn ? .alreadySignedIn : .signedIn
        }
        if offeredAddAccount {
            return .accountUnavailable(opened: opened)
        }
        offeredAddAccount = true
        return .offerAddAccount(opened: opened, addAccountURL: GeminiWebClient.addSessionURL(accountIndex: accountIndex))
    }

    /// How a sign-in window ended.
    public enum Outcome: Equatable, Sendable {
        /// A `.signedIn` verdict: the session may be new, and another person's account under the
        /// same index.
        case signedIn
        /// The user kept the session the window opened on ("Use This Account" on an
        /// `.alreadySignedIn` page): nothing went through Google's sign-in, so it is the session
        /// already in use.
        case keptSession
        /// Closed, replaced by another window or cancelled by a sign-out without either.
        case cancelled
    }

    /// What the app does once a sign-in window ended.
    public enum FollowUp: Equatable, Sendable {
        /// Take the window's session as new credentials: switch to the in-app sign-in and fetch,
        /// dropping the numbers and notification memory of the previous credentials.
        case adoptSession
        /// Fetch again with the credentials in use, keeping their numbers and notification memory:
        /// the window's page load may have rotated the session's short-lived cookies, and the
        /// refresh still notices a changed session by its fingerprint.
        case refresh
        case nothing
    }

    /// - Parameter usingWebSession: the app's credential source is the in-app sign-in when the
    ///   window ends.
    public static func followUp(after outcome: Outcome, usingWebSession: Bool) -> FollowUp {
        switch outcome {
        case .signedIn:
            return .adoptSession
        case .keptSession:
            // Adopting the unchanged session would clear its numbers and show the threshold
            // notifications already shown again. Kept after another source was picked meanwhile,
            // it replaces that source like a sign-in does.
            return usingWebSession ? .refresh : .adoptSession
        case .cancelled:
            // Closed on a page that may have left a working session (e.g. a passkey prompt after
            // signing in): don't keep the error up until the next timer refresh.
            return usingWebSession ? .refresh : .nothing
        }
    }

    /// Google's sign-in host (sign-in, add-account and account-switching pages).
    public static func isSignInURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "accounts.google.com"
    }

    /// Main-frame (and new-window) navigations the window allows: https pages and `about:` only, so
    /// no `data:`, `javascript:`, `file:`, plain-http or app-scheme page can replace the sign-in page.
    public static func allowsMainFrameNavigation(to url: URL?) -> Bool {
        switch url?.scheme?.lowercased() {
        case "https", "about": return true
        default: return false
        }
    }

    /// Where a `target=_blank` / `window.open` request came from.
    public enum NewWindowSource: Equatable, Sendable {
        case mainFrame
        /// A subframe whose security origin is `scheme://host` (nil when unknown; an opaque origin
        /// has empty parts).
        case subframe(scheme: String?, host: String?)
    }

    /// `target=_blank` / `window.open` requests (the window lets only user-initiated ones through):
    /// loaded in the window's only view when they ask for an https page. The main frame may open
    /// any https page. A subframe may open only a Google page, and only when it is Google's own
    /// frame too: Google's account menu is an ogs.google.com frame whose "Add another account" and
    /// similar items open new windows, while a third-party or user-content frame (an embed, a
    /// generated preview) must not replace the sign-in page. Every other scheme is refused.
    public static func loadsNewWindowRequest(to url: URL?, from source: NewWindowSource) -> Bool {
        guard let url, url.scheme?.lowercased() == "https" else { return false }
        switch source {
        case .mainFrame:
            return true
        case .subframe(let scheme, let host):
            return scheme?.lowercased() == "https" && isGoogleHost(host) && isGoogleHost(url.host(percentEncoded: true))
        }
    }

    /// google.com or one of its subdomains, written as a plain DNS name: no percent-encoding, IP
    /// literal, empty label or trailing dot that another URL parser could read differently.
    static func isGoogleHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        let isPlainName = host.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == ".")
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard isPlainName, !labels.contains(where: \.isEmpty) else { return false }
        return host == "google.com" || host.hasSuffix(".google.com")
    }
}
