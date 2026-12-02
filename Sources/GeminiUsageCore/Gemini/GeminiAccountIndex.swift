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
/// navigation went through accounts.google.com, so it does not close on the page it opened with.
public struct GeminiSignInFlow: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        /// Account n is signed in: close the window and report success.
        case signedIn
        /// Account n's page, but nothing went through Google's sign-in since the window opened on an
        /// existing session: keep the window open.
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

    /// `target=_blank` / `window.open` requests: loaded in the window's only view, and only when the
    /// main frame asked for an https page (never a subframe, never another scheme).
    public static func loadsNewWindowRequest(to url: URL?, fromMainFrame: Bool) -> Bool {
        fromMainFrame && url?.scheme?.lowercased() == "https"
    }
}
