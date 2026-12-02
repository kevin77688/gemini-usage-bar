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
    private var loginController: WebLoginWindowController?
    private var loginHandlers: [(Bool) -> Void] = []
    private var sessionRefreshTask: Task<Bool, Never>?

    override init() {
        super.init()
    }

    /// Opens a window with a WKWebView at gemini.google.com/u/<n>/usage. When the usage page is
    /// reached with a Google session, closes itself and calls `onFinish(true)`; closing the window
    /// early calls `onFinish(false)`.
    func presentLogin(accountIndex: Int, onFinish: @escaping (Bool) -> Void) {
        loginHandlers.append(onFinish)
        if let loginController {
            // Already open: bring it forward; every caller is told about the single outcome.
            loginController.show()
            return
        }
        let controller = WebLoginWindowController(
            startURL: GeminiWebClient.usageURL(accountIndex: accountIndex),
            dataStore: dataStore,
            userAgent: Self.safariUserAgent
        ) { [weak self] success in
            self?.loginWindowDidFinish(success: success)
        }
        loginController = controller
        isLoginWindowOpen = true
        controller.show()
    }

    /// Cookie header for `url` built from the WebKit store (nil when there is no session).
    func cookieHeader(for url: URL) async -> String? {
        let cookies = await dataStore.httpCookieStore.allCookies()
        let signedIn = Self.hasGoogleSession(in: cookies)
        updateHasSession(signedIn)
        guard signedIn else { return nil }
        let header = CookieHeaderBuilder.header(for: url, from: cookies.map(Self.browserCookie(from:)))
        return header.isEmpty ? nil : header
    }

    /// Loads the usage page in a hidden WKWebView so Google can rotate short-lived session cookies.
    /// Returns true when the page loaded signed-in.
    func refreshSession(accountIndex: Int) async -> Bool {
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
        let cookies = await dataStore.httpCookieStore.allCookies()
        updateHasSession(Self.hasGoogleSession(in: cookies))
    }

    /// Removes Google cookies/website data from the app's WebKit store.
    func signOut() async {
        // A sign-in window that is still open would immediately recreate the session.
        loginController?.cancel()

        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        let googleRecords = records.filter { Self.isGoogleSiteName($0.displayName) }
        if !googleRecords.isEmpty {
            await dataStore.removeData(ofTypes: types, for: googleRecords)
        }

        // Belt and braces: drop any Google cookie the record pass did not cover.
        let cookieStore = dataStore.httpCookieStore
        for cookie in await cookieStore.allCookies() where Self.isGoogleSiteName(cookie.domain) {
            await cookieStore.deleteCookie(cookie)
        }
        await reloadSessionState()
    }

    // MARK: - Private

    private func loginWindowDidFinish(success: Bool) {
        loginController = nil
        isLoginWindowOpen = false
        let handlers = loginHandlers
        loginHandlers.removeAll()
        if success {
            updateHasSession(true)
        } else {
            // The user may have signed in and closed the window before the usage page finished.
            Task { await self.reloadSessionState() }
        }
        for handler in handlers {
            handler(success)
        }
    }

    private func updateHasSession(_ value: Bool) {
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

    /// Website-data record names / cookie domains that belong to a Google sign-in
    /// (google.com, google.<cc>, accounts.youtube.com is part of Google's SetSID chain).
    nonisolated static func isGoogleSiteName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("google") || lower.contains("youtube")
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
