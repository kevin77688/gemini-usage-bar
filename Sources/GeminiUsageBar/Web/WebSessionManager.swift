import AppKit
import Combine
import Foundation
import GeminiUsageCore
import WebKit

// CONTRACT (owned by the "app-data" agent): keep every internal signature unchanged;
// implement the bodies (a WebLoginWindowController.swift next to this file is expected).
// See docs/DESIGN.md §4.3.

/// Owns the app's persistent WebKit cookie store used by "Sign in with Google".
///
/// Cookie values never leave this class except as the `Cookie` header handed to `UsageStore`
/// (which passes it straight to `GeminiWebClient`); nothing here logs or persists them —
/// WebKit's own store is the only place they live.
@MainActor
final class WebSessionManager: NSObject, ObservableObject {
    /// True when the WebKit store holds Google session cookies (SID / __Secure-1PSID).
    @Published private(set) var hasSession = false
    @Published private(set) var isLoginWindowOpen = false
    /// True while `signOut` wipes the store. `hasSession` is already false then, no cookie header is
    /// handed out, and a sign-in window opens only once the wipe is done.
    @Published private(set) var isSigningOut = false

    /// Safari-style UA (version read from /Applications/Safari.app) so Google treats the
    /// embedded view as Safari rather than refusing an "embedded browser".
    static var safariUserAgent: String {
        cachedSafariUserAgent
    }

    /// Cookie names that prove a signed-in Google session (checked for the `google.com` domain).
    nonisolated static let sessionCookieNames: Set<String> = ["SID", "__Secure-1PSID"]

    /// Used when Safari's Info.plist cannot be read.
    nonisolated static let fallbackSafariVersion = "26.0"

    private static let cachedSafariUserAgent = makeSafariUserAgent()

    /// One persistent store for the whole app (created lazily so previews/CLI runs never touch WebKit).
    private lazy var dataStore: WKWebsiteDataStore = .default()
    /// The open sign-in window, if any.
    private var loginWindow: LoginWindow?
    /// Callers waiting for each window's outcome, by window id (a replaced window's callers still
    /// hear how it ended).
    private var loginHandlers: [Int: [(GeminiSignInFlow.Outcome) -> Void]] = [:]
    private var lastLoginWindowID = 0
    private var sessionRefreshTask: Task<Bool, Never>?
    private var signOutTask: Task<Void, Never>?
    /// Bumped when a sign-out starts: a store read that spans it may predate the wipe.
    private var signOutGeneration = 0

    private struct LoginWindow {
        let id: Int
        let controller: WebLoginWindowController
    }

    override init() {
        super.init()
    }

    /// Opens a window with a WKWebView at gemini.google.com/u/<n>/usage. When a signed-in page of
    /// account n is reached, closes itself and calls `onFinish(.signedIn)`; closing the window early
    /// calls `onFinish(.cancelled)`. If a session already exists, `.signedIn` also needs a pass
    /// through Google's sign-in; the user may instead keep the signed-in account n
    /// ("Use This Account", `.keptSession`: the session in use, not a new sign-in; see
    /// `WebLoginWindowController`). A window already open for another account is cancelled (its
    /// callers get `.cancelled`) and replaced. During a sign-out the window opens once the wipe is
    /// done.
    func presentLogin(accountIndex: Int, onFinish: @escaping (GeminiSignInFlow.Outcome) -> Void) {
        if let signOutTask {
            // Opened now, the window would show (and could finish on) the session being wiped, and
            // the wipe would then remove the new sign-in.
            Task { [weak self] in
                await signOutTask.value
                guard let self else {
                    onFinish(.cancelled)
                    return
                }
                self.presentLogin(accountIndex: accountIndex, onFinish: onFinish)
            }
            return
        }
        let accountIndex = max(0, accountIndex)
        if let open = loginWindow {
            if open.controller.accountIndex == accountIndex {
                // Already open: bring it forward; every caller is told about the single outcome.
                loginHandlers[open.id, default: []].append(onFinish)
                open.controller.show()
                return
            }
            cancelLoginWindow()
        }
        lastLoginWindowID += 1
        let id = lastLoginWindowID
        loginHandlers[id] = [onFinish]
        let controller = WebLoginWindowController(
            accountIndex: accountIndex,
            sessionExists: hasSession,
            dataStore: dataStore,
            userAgent: Self.safariUserAgent
        ) { [weak self] outcome in
            self?.loginWindowDidFinish(id: id, outcome: outcome)
        }
        loginWindow = LoginWindow(id: id, controller: controller)
        isLoginWindowOpen = true
        controller.show()
    }

    /// Cookie header for `url` built from the WebKit store (nil when there is no session, and while
    /// signing out).
    func cookieHeader(for url: URL) async -> String? {
        // A refresh must not pick up (and show, save, notify about) the session being wiped.
        guard !isSigningOut else { return nil }
        let generation = signOutGeneration
        let cookies = await dataStore.httpCookieStore.allCookies()
        guard generation == signOutGeneration else { return nil }
        let signedIn = Self.hasGoogleSession(in: cookies)
        updateHasSession(signedIn)
        guard signedIn else { return nil }
        let header = CookieHeaderBuilder.header(for: url, from: cookies.map(Self.browserCookie(from:)))
        return header.isEmpty ? nil : header
    }

    /// Loads the usage page in a hidden WKWebView so Google can rotate short-lived session cookies.
    /// Returns true when the page loaded signed-in.
    func refreshSession(accountIndex: Int) async -> Bool {
        // Its page load would write the session being wiped back into the store.
        guard !isSigningOut else { return false }
        if let running = sessionRefreshTask {
            return await running.value
        }
        let url = GeminiWebClient.usageURL(accountIndex: accountIndex)
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            let loader = HiddenPageLoader(dataStore: self.dataStore, userAgent: Self.safariUserAgent)
            let outcome = await loader.load(url, timeout: 20)
            await self.reloadSessionState()
            self.sessionRefreshTask = nil
            if case .finished(let finalURL) = outcome, Self.isSignInPage(finalURL) {
                // Google bounced the page to its sign-in form: the stored session is dead.
                return false
            }
            return self.hasSession
        }
        sessionRefreshTask = task
        return await task.value
    }

    /// Re-reads the WebKit store and updates `hasSession`.
    func reloadSessionState() async {
        let generation = signOutGeneration
        let cookies = await dataStore.httpCookieStore.allCookies()
        // A read that overlapped a sign-out may predate the wipe (the sign-out re-reads when done).
        guard generation == signOutGeneration else { return }
        updateHasSession(Self.hasGoogleSession(in: cookies))
    }

    /// Removes all website data (cookies, storage, caches) from the app's WebKit store: Google's, and
    /// that of every other site visited in the sign-in window, such as a Workspace identity
    /// provider whose session would otherwise sign the user straight back in. A second call while
    /// one runs waits for it.
    func signOut() async {
        if let running = signOutTask {
            await running.value
            return
        }
        // Before any await: the wipe can take a while (it waits for a hidden refresh), and meanwhile
        // "Sign in with Google" must neither adopt the old session (`hasSession`) nor read it
        // (`cookieHeader`), and a new sign-in must not start only to be wiped (`presentLogin`).
        signOutGeneration &+= 1
        isSigningOut = true
        updateHasSession(false)
        // A sign-in window that is still open would immediately recreate the session.
        cancelLoginWindow()

        let task = Task { [weak self] in
            guard let self else { return }
            await self.removeAllWebsiteData()
            // Cleared inside the task, so whoever awaits it sees the sign-out as over.
            self.isSigningOut = false
            self.signOutTask = nil
            await self.reloadSessionState()
        }
        signOutTask = task
        await task.value
    }

    // MARK: - Private

    private func removeAllWebsiteData() async {
        // A hidden session refresh ignores cancellation and could write cookies back after the
        // wipe: let it finish first (no new one starts while signing out).
        while let running = sessionRefreshTask {
            _ = await running.value
        }

        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)

        // Belt and braces: no cookie may survive.
        let cookieStore = dataStore.httpCookieStore
        for cookie in await cookieStore.allCookies() {
            await cookieStore.deleteCookie(cookie)
        }
    }

    /// Closes the open sign-in window, if any; its callers hear `.cancelled` on the next turn. It is
    /// detached right away, so a new `presentLogin` opens a fresh window.
    private func cancelLoginWindow() {
        guard let open = loginWindow else { return }
        loginWindow = nil
        isLoginWindowOpen = false
        open.controller.cancel()
    }

    private func loginWindowDidFinish(id: Int, outcome: GeminiSignInFlow.Outcome) {
        let isCurrent = loginWindow?.id == id
        if isCurrent {
            loginWindow = nil
            isLoginWindowOpen = false
        }
        // A window detached by `cancelLoginWindow` (sign-out, or replaced by another account's)
        // reports `.cancelled` even if it succeeded just before.
        let outcome = isCurrent ? outcome : .cancelled
        let handlers = loginHandlers.removeValue(forKey: id) ?? []
        switch outcome {
        case .signedIn, .keptSession:
            updateHasSession(true)
        case .cancelled:
            // The user may have signed in and closed the window before the usage page finished.
            Task { await self.reloadSessionState() }
        }
        for handler in handlers {
            handler(outcome)
        }
    }

    private func updateHasSession(_ value: Bool) {
        // Nothing brings back the session a running sign-out is wiping.
        let value = value && !isSigningOut
        if hasSession != value {
            hasSession = value
        }
    }

    // MARK: - Helpers (pure; no cookie values leave these functions)

    /// True when `cookies` contain an unexpired SID / __Secure-1PSID for google.com.
    nonisolated static func hasGoogleSession(in cookies: [HTTPCookie], now: Date = Date()) -> Bool {
        cookies.contains { cookie in
            guard sessionCookieNames.contains(cookie.name), !cookie.value.isEmpty else { return false }
            if let expires = cookie.expiresDate, expires <= now { return false }
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == "google.com"
        }
    }

    nonisolated static func browserCookie(from cookie: HTTPCookie) -> BrowserCookie {
        BrowserCookie(
            domain: cookie.domain,
            name: cookie.name,
            value: cookie.value,
            path: cookie.path.isEmpty ? "/" : cookie.path,
            expires: cookie.expiresDate,
            isSecure: cookie.isSecure,
            isHTTPOnly: cookie.isHTTPOnly
        )
    }

    nonisolated static func isSignInPage(_ url: URL?) -> Bool {
        url?.host?.lowercased() == "accounts.google.com"
    }

    /// "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)
    /// Version/<Safari version> Safari/605.1.15" — the version comes from Safari's Info.plist.
    nonisolated static func makeSafariUserAgent(
        infoPlist: URL = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
    ) -> String {
        var version = fallbackSafariVersion
        if let data = try? Data(contentsOf: infoPlist),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let raw = plist["CFBundleShortVersionString"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isPlausibleVersion(trimmed) {
                version = trimmed
            }
        }
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Safari/605.1.15"
    }

    /// "26", "26.1", "26.1.2" — digits separated by single dots.
    nonisolated static func isPlausibleVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 6 && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }
}

// MARK: - Hidden page loader (session refresh)

/// Loads one page in a WKWebView that is never put on screen, sharing the app's cookie store, so
/// Google's page scripts can rotate short-lived cookies (`__Secure-1PSIDTS`).
@MainActor
private final class HiddenPageLoader: NSObject, WKNavigationDelegate {
    enum Outcome {
        /// The page finished loading; carries the final URL (after redirects).
        case finished(URL?)
        case failed
        case timedOut
    }

    /// Extra time after `didFinish` so the page's own scripts can run (cookie rotation).
    private static let settleDelay: Duration = .seconds(3)

    private let webView: WKWebView
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?

    init(dataStore: WKWebsiteDataStore, userAgent: String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.customUserAgent = userAgent
        super.init()
        webView.navigationDelegate = self
    }

    func load(_ url: URL, timeout: TimeInterval) async -> Outcome {
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            self.continuation = continuation
            self.webView.load(URLRequest(url: url))
            self.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                self?.complete(.timedOut)
            }
        }
        webView.stopLoading()
        webView.navigationDelegate = nil
        return outcome
    }

    private func complete(_ outcome: Outcome) {
        timeoutTask?.cancel()
        timeoutTask = nil
        settleTask?.cancel()
        settleTask = nil
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: outcome)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // A script redirect started another load: wait for that one instead.
        settleTask?.cancel()
        settleTask = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled, let self else { return }
            self.complete(.finished(self.webView.url))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !Self.isInterruption(error) else { return }
        complete(.failed)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !Self.isInterruption(error) else { return }
        complete(.failed)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        complete(.failed)
    }

    /// Cancelled loads (a newer navigation replaced this one) are not failures.
    private static func isInterruption(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return true }
        // WebKitErrorFrameLoadInterruptedByPolicyChange
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return true }
        return false
    }
}
