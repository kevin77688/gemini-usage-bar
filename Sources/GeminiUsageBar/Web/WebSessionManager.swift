import AppKit
import Combine
import Foundation
import WebKit

// CONTRACT (owned by the "app-data" agent): keep every internal signature unchanged;
// implement the bodies (a WebLoginWindowController.swift next to this file is expected).
// See docs/DESIGN.md §4.3.

/// Owns the app's persistent WebKit cookie store used by "Sign in with Google".
@MainActor
final class WebSessionManager: NSObject, ObservableObject {
    /// True when the WebKit store holds Google session cookies (SID / __Secure-1PSID).
    @Published private(set) var hasSession = false
    @Published private(set) var isLoginWindowOpen = false

    /// Safari-style UA (version read from /Applications/Safari.app) so Google treats the
    /// embedded view as Safari rather than refusing an "embedded browser".
    static var safariUserAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    }

    override init() {
        super.init()
    }

    /// Opens a window with a WKWebView at gemini.google.com/u/<n>/usage. When the usage page is
    /// reached with a Google session, closes itself and calls `onFinish(true)`; closing the window
    /// early calls `onFinish(false)`.
    func presentLogin(accountIndex: Int, onFinish: @escaping (Bool) -> Void) {
        onFinish(false)
    }

    /// Cookie header for `url` built from the WebKit store (nil when there is no session).
    func cookieHeader(for url: URL) async -> String? {
        nil
    }

    /// Loads the usage page in a hidden WKWebView so Google can rotate short-lived session cookies.
    /// Returns true when the page loaded signed-in.
    func refreshSession(accountIndex: Int) async -> Bool {
        false
    }

    /// Re-reads the WebKit store and updates `hasSession`.
    func reloadSessionState() async {}

    /// Removes Google cookies/website data from the app's WebKit store.
    func signOut() async {}
}
