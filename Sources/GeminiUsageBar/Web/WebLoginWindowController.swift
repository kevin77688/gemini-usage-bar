import AppKit
import Foundation
import GeminiUsageCore
import WebKit

/// The "Sign in to Google" window: a WKWebView on the app's persistent cookie store with a small
/// Back / Reload / host bar and a hint line. Owned by `WebSessionManager` while open.
///
/// The window signs in one Google account index n (`/u/<n>/`). Success = a navigation finished on
/// a gemini.google.com page of account n, the store holds SID / __Secure-1PSID for google.com, and
/// the page itself does not look signed out; when a session existed before the window opened, a
/// navigation must also have gone through accounts.google.com (`GeminiSignInFlow` has the rules,
/// including the one-time add-account offer when Google shows another account). Then the window
/// closes and `onFinish(.signedIn)` is called. On a page of account n judged "already signed in"
/// (the window opened on an existing session and nothing went through Google's sign-in yet) the
/// hint bar offers "Use This Account": it closes the window and reports `.keptSession` if the store
/// still holds a Google session. Closing the window otherwise calls `onFinish(.cancelled)`.
/// `onFinish` is called exactly once, on a later main-actor turn (never from inside
/// `NSWindow.close`, so the owner may release this controller in the callback).
///
/// Only https (and about:) pages may replace the main frame; `target=_blank` / `window.open` load in
/// the same view when the main frame asked for an https page, or Google's own subframe for a Google
/// page (`GeminiSignInFlow.loadsNewWindowRequest`).
@MainActor
final class WebLoginWindowController: NSObject {
    private enum PageState: String {
        case signedIn = "in"
        case signedOut = "out"
        case unknown
    }

    /// One document at one address (in-page navigations change the address, not the document).
    private struct JudgedPage: Equatable {
        let commit: Int
        let url: URL
    }

    static let windowSize = NSSize(width: 480, height: 720)
    private static let geminiHost = "gemini.google.com"

    /// Reads only whether the page carries a signed-in account (an e-mail address in Google's
    /// WIZ_global_data, `oPEP7c` on gemini.google.com). Returns "in", "out" or "unknown";
    /// the address itself is never returned.
    private static let signedInProbeScript = """
    (function () {
      try {
        var d = window.WIZ_global_data;
        if (!d || typeof d !== 'object') { return 'unknown'; }
        var looksLikeEmail = function (v) {
          return typeof v === 'string' && v.length < 320 && /^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$/.test(v);
        };
        if (looksLikeEmail(d.oPEP7c)) { return 'in'; }
        for (var k in d) {
          if (Object.prototype.hasOwnProperty.call(d, k) && looksLikeEmail(d[k])) { return 'in'; }
        }
        return 'out';
      } catch (e) {
        return 'unknown';
      }
    })();
    """

    /// The Google account index this window signs in (`/u/<n>/`).
    let accountIndex: Int
    private let startURL: URL
    private let dataStore: WKWebsiteDataStore
    private let onFinish: (GeminiSignInFlow.Outcome) -> Void
    private var flow: GeminiSignInFlow

    private let window: NSWindow
    private let webView: WKWebView
    private let backButton = NSButton()
    private let reloadButton = NSButton()
    private let lockIcon = NSImageView()
    private let hostLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let hintBar = NSStackView()
    private let hintIcon = NSImageView()
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let useAccountButton = NSButton()
    private var observations: [NSKeyValueObservation] = []

    private var finished = false
    private var isCheckingSession = false
    private var recheckRequested = false
    /// Bumped whenever a main-frame navigation starts: a page check that sees it change is stale.
    private var navigationSerial = 0
    /// Bumped whenever a main-frame navigation commits (a new document).
    private var commitSerial = 0
    /// The page the last verdict was about. Checking it again (a failed load falls back to it, or an
    /// extra check runs) must not count as Google showing that account a second time.
    private var lastJudgedPage: JudgedPage?
    /// The page whose verdict was `.alreadySignedIn`: while it is still on screen the user may keep
    /// that session. Any other verdict clears it.
    private var alreadySignedInPage: JudgedPage?
    private var probeContinuation: CheckedContinuation<PageState, Never>?
    private var probeTimeout: Task<Void, Never>?
    private var probeGeneration = 0

    /// - Parameter sessionExists: the store already held a Google session ("Sign In Again…").
    init(
        accountIndex: Int,
        sessionExists: Bool,
        dataStore: WKWebsiteDataStore,
        userAgent: String,
        onFinish: @escaping (GeminiSignInFlow.Outcome) -> Void
    ) {
        self.accountIndex = max(0, accountIndex)
        self.startURL = GeminiWebClient.usageURL(accountIndex: accountIndex)
        self.flow = GeminiSignInFlow(accountIndex: accountIndex, sessionExisted: sessionExists)
        self.dataStore = dataStore
        self.onFinish = onFinish

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        // WebKit defaults this to YES on macOS, which lets any frame's script open windows without
        // a click; with NO only user-initiated window.open / target=_blank reach createWebViewWith.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: NSRect(origin: .zero, size: Self.windowSize), configuration: configuration)
        webView.customUserAgent = userAgent
        webView.allowsBackForwardNavigationGestures = true

        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        configureWindow()
        observeWebView()
    }

    /// Shows (or re-focuses) the window; starts loading the usage page on first show.
    func show() {
        guard !finished else { return }
        if webView.url == nil && !webView.isLoading {
            webView.load(URLRequest(url: startURL))
        }
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(webView)
    }

    /// Closes the window without success (e.g. when signing out while it is open).
    func cancel() {
        finish(.cancelled, closeWindow: true)
    }

    // MARK: - Window

    private func configureWindow() {
        window.title = accountIndex == 0 ? "Sign in to Google" : "Sign in to Google (account \(accountIndex))"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 380, height: 480)
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self

        configureButton(backButton, symbol: "chevron.backward", label: "Back", action: #selector(goBack))
        configureButton(reloadButton, symbol: "arrow.clockwise", label: "Reload", action: #selector(reload))

        lockIcon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Secure connection")
        lockIcon.contentTintColor = .secondaryLabelColor
        lockIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        lockIcon.setContentHuggingPriority(.required, for: .horizontal)

        hostLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hostLabel.textColor = .secondaryLabelColor
        hostLabel.lineBreakMode = .byTruncatingMiddle
        hostLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setContentHuggingPriority(.required, for: .horizontal)

        let bar = NSStackView(views: [backButton, reloadButton, lockIcon, hostLabel, spinner])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 10)
        bar.setCustomSpacing(10, after: reloadButton)
        bar.setCustomSpacing(4, after: lockIcon)

        configureHintBar()

        // The hint line sits under the bar and takes no space while hidden.
        let header = NSStackView(views: [bar, hintBar])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 0
        header.detachesHiddenViews = true

        let separator = NSBox()
        separator.boxType = .separator

        let container = NSView(frame: NSRect(origin: .zero, size: Self.windowSize))
        for view in [header, separator, webView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.widthAnchor.constraint(equalTo: header.widthAnchor),
            bar.heightAnchor.constraint(equalToConstant: 32),
            hintBar.widthAnchor.constraint(equalTo: header.widthAnchor),

            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            webView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        window.contentView = container
        window.setContentSize(Self.windowSize)
        window.center()
        updateChrome()
    }

    private func configureHintBar() {
        hintIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        hintIcon.setContentHuggingPriority(.required, for: .horizontal)
        hintIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        hintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hintLabel.textColor = .labelColor
        hintLabel.isSelectable = false
        hintLabel.maximumNumberOfLines = 3
        hintLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        useAccountButton.title = "Use This Account"
        useAccountButton.bezelStyle = .push
        useAccountButton.controlSize = .small
        useAccountButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        useAccountButton.toolTip = "Keep the Google account that is signed in here and close this window"
        useAccountButton.target = self
        useAccountButton.action = #selector(useSignedInAccount)
        useAccountButton.setContentHuggingPriority(.required, for: .horizontal)
        useAccountButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        useAccountButton.isHidden = true

        hintBar.orientation = .horizontal
        hintBar.alignment = .centerY
        hintBar.spacing = 6
        hintBar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 6, right: 10)
        hintBar.detachesHiddenViews = true
        hintBar.addArrangedSubview(hintIcon)
        hintBar.addArrangedSubview(hintLabel)
        hintBar.addArrangedSubview(useAccountButton)
        hintBar.isHidden = true
    }

    private func configureButton(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = true
        button.toolTip = label
        button.target = self
        button.action = action
        button.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func observeWebView() {
        // KVO on WKWebView fires on the main thread.
        let refresh: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.updateChrome() }
        }
        let urlChanged: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.webViewURLDidChange() }
        }
        observations = [
            webView.observe(\.url, options: [.new]) { _, _ in urlChanged() },
            webView.observe(\.canGoBack, options: [.new]) { _, _ in refresh() },
            webView.observe(\.isLoading, options: [.new]) { _, _ in refresh() },
        ]
    }

    /// The main frame's URL changed: a new load, a redirect hop, or an in-page navigation.
    private func webViewURLDidChange() {
        guard !finished else { return }
        updateChrome()
        flow.noteNavigation(to: webView.url)
        // In-page navigations (history.pushState) get no didFinish: check the new address here.
        if !webView.isLoading {
            checkForSignedInSession()
        }
    }

    private func updateChrome() {
        guard !finished else { return }
        let url = webView.url ?? startURL
        hostLabel.stringValue = url.host ?? url.absoluteString
        lockIcon.isHidden = url.scheme?.lowercased() != "https"
        backButton.isEnabled = webView.canGoBack
        if webView.isLoading {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        let offersAccount = isShowingAlreadySignedInPage
        if useAccountButton.isHidden == offersAccount {
            useAccountButton.isHidden = !offersAccount
            if offersAccount {
                showHint(alreadySignedInHint)
            } else if hintLabel.stringValue == alreadySignedInHint {
                // Left that page (e.g. signing out in Google's menu): "use it" no longer applies.
                hintBar.isHidden = true
            }
            updateHintLayoutWidth()
        }
    }

    /// The page judged "already signed in" is still on screen: same document, same address, and no
    /// navigation under way (a sign-out link, or Google's sign-in, would replace it).
    private var isShowingAlreadySignedInPage: Bool {
        guard !finished, let page = alreadySignedInPage, !webView.isLoading else { return false }
        return page.commit == commitSerial && webView.url == page.url
    }

    /// Switching accounts in Google's menu only opens another account index (which then gets the
    /// add-account offer), so this does not suggest it.
    private var alreadySignedInHint: String {
        "Account \(accountIndex) is already signed in. Use it, or sign out of Google on this page and sign in with the account you want."
    }

    /// Shows `text` on the hint line under the bar (it stays until replaced).
    private func showHint(_ text: String, warning: Bool = false) {
        // In-page navigations can repeat a verdict: don't re-announce the same hint.
        guard !finished, hintBar.isHidden || hintLabel.stringValue != text else { return }
        hintIcon.image = NSImage(
            systemSymbolName: warning ? "exclamationmark.triangle.fill" : "info.circle.fill",
            accessibilityDescription: warning ? "Warning" : "Note"
        )
        hintIcon.contentTintColor = warning ? .systemOrange : .secondaryLabelColor
        hintLabel.stringValue = text
        hintLabel.toolTip = text
        updateHintLayoutWidth()
        hintBar.isHidden = false
        NSAccessibility.post(
            element: hintLabel,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    /// A wrapping label sizes its height for `preferredMaxLayoutWidth`: keep that at the line's width.
    private func updateHintLayoutWidth() {
        let insets = hintBar.edgeInsets.left + hintBar.edgeInsets.right
        let icon = hintIcon.intrinsicContentSize.width + hintBar.spacing
        let button = useAccountButton.isHidden ? 0 : useAccountButton.intrinsicContentSize.width + hintBar.spacing
        let width = window.contentLayoutRect.width - insets - icon - button
        hintLabel.preferredMaxLayoutWidth = max(120, width.rounded(.down))
    }

    @objc private func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    @objc private func reload() {
        if webView.url == nil {
            webView.load(URLRequest(url: startURL))
        } else {
            webView.reload()
        }
    }

    @objc private func useSignedInAccount() {
        guard isShowingAlreadySignedInPage else {
            // The page moved on since the verdict: there is nothing to keep any more.
            updateChrome()
            return
        }
        finish(.keptSession, closeWindow: true)
    }

    // MARK: - Completion

    /// - Parameter closeWindow: false when AppKit is already closing the window (`windowWillClose`).
    private func finish(_ outcome: GeminiSignInFlow.Outcome, closeWindow: Bool) {
        guard !finished else { return }
        finished = true

        observations.forEach { $0.invalidate() }
        observations.removeAll()
        cancelPendingProbe()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        window.delegate = nil
        if closeWindow {
            window.close()
        }

        // Deliver on a later turn: the owner releases this controller (and its window) in the
        // callback, which must not happen while AppKit is still inside -[NSWindow close].
        let onFinish = self.onFinish
        let dataStore = self.dataStore
        Task { @MainActor in
            var outcome = outcome
            // The "already signed in" verdict a kept session rests on may be old: it stands only if
            // the store still holds a Google session.
            if outcome == .keptSession,
               !WebSessionManager.hasGoogleSession(in: await dataStore.httpCookieStore.allCookies()) {
                outcome = .cancelled
            }
            withExtendedLifetime(self) {
                onFinish(outcome)
            }
        }
    }

    /// Called after a navigation finished (or the address changed in place). Coalesces
    /// overlapping checks.
    private func checkForSignedInSession() {
        guard !finished else { return }
        if isCheckingSession {
            recheckRequested = true
            return
        }
        isCheckingSession = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                self.recheckRequested = false
                if let page = await self.signedInGeminiPage(), page != self.lastJudgedPage {
                    self.lastJudgedPage = page
                    self.handle(self.flow.verdict(forSignedInPage: page.url), on: page)
                }
            } while self.recheckRequested && !self.finished
            self.isCheckingSession = false
        }
    }

    /// The signed-in gemini.google.com page on screen, or nil: another host, no Google session in
    /// the store, a page that shows its signed-out state, or it navigated meanwhile.
    private func signedInGeminiPage() async -> JudgedPage? {
        let serial = navigationSerial
        let commit = commitSerial
        guard !finished, let url = webView.url, Self.isGeminiPage(url) else { return nil }
        let cookies = await dataStore.httpCookieStore.allCookies()
        guard WebSessionManager.hasGoogleSession(in: cookies), isStillShowing(url, serial: serial) else { return nil }
        // Stale cookies from an old session keep SID around while the page shows its signed-out
        // state; only an explicit "signed out" verdict blocks success.
        let state = await probePageState()
        guard state != .signedOut, isStillShowing(url, serial: serial), commit == commitSerial else { return nil }
        return JudgedPage(commit: commit, url: url)
    }

    /// Still on the same page after an await? (It may have navigated or redirected meanwhile.)
    private func isStillShowing(_ url: URL, serial: Int) -> Bool {
        !finished && serial == navigationSerial && webView.url == url
    }

    private static func isGeminiPage(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == geminiHost
    }

    private func handle(_ verdict: GeminiSignInFlow.Verdict, on page: JudgedPage) {
        guard !finished else { return }
        if case .alreadySignedIn = verdict {
            alreadySignedInPage = page
        } else {
            alreadySignedInPage = nil
        }
        defer { updateChrome() }
        switch verdict {
        case .signedIn:
            finish(.signedIn, closeWindow: true)
        case .alreadySignedIn:
            showHint(alreadySignedInHint)
        case .offerAddAccount(let opened, let addAccountURL):
            showHint("Google opened account \(opened) — sign in to the account to use as account \(accountIndex).")
            // A pending re-check would be about the page this load replaces.
            recheckRequested = false
            webView.load(URLRequest(url: addAccountURL))
        case .accountUnavailable(let opened):
            showHint(
                "Google has no account \(accountIndex) (it opened account \(opened)). Close this window and pick another account number in Settings.",
                warning: true
            )
        }
    }

    /// Runs the probe script with a short timeout (a hung web process must not block later checks).
    private func probePageState() async -> PageState {
        cancelPendingProbe()
        probeGeneration &+= 1
        let generation = probeGeneration
        return await withCheckedContinuation { (continuation: CheckedContinuation<PageState, Never>) in
            probeContinuation = continuation
            webView.evaluateJavaScript(Self.signedInProbeScript) { [weak self] result, _ in
                self?.resumeProbe(PageState(rawValue: result as? String ?? "") ?? .unknown, generation: generation)
            }
            probeTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.resumeProbe(.unknown, generation: generation)
            }
        }
    }

    /// Late answers of an earlier probe (after its timeout) are ignored.
    private func resumeProbe(_ state: PageState, generation: Int) {
        guard generation == probeGeneration, let continuation = probeContinuation else { return }
        probeContinuation = nil
        probeTimeout?.cancel()
        probeTimeout = nil
        continuation.resume(returning: state)
    }

    private func cancelPendingProbe() {
        resumeProbe(.unknown, generation: probeGeneration)
    }
}

// MARK: - NSWindowDelegate

extension WebLoginWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        finish(.cancelled, closeWindow: false)
    }

    func windowDidResize(_ notification: Notification) {
        updateHintLayoutWidth()
    }
}

// MARK: - WKNavigationDelegate

extension WebLoginWindowController: WKNavigationDelegate {
    /// Only https and about: pages may replace the main frame (no data:, javascript:, file:, http:
    /// or app-scheme page in the window where the password is typed). Subframes are not limited.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let targetsMainFrame = navigationAction.targetFrame?.isMainFrame
        if targetsMainFrame == false {
            decisionHandler(.allow)
            return
        }
        // nil target = a new window (target=_blank); createWebViewWith decides whether it loads here.
        let url = navigationAction.request.url
        guard GeminiSignInFlow.allowsMainFrameNavigation(to: url) else {
            decisionHandler(.cancel)
            return
        }
        if targetsMainFrame == true {
            flow.noteNavigation(to: url)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationSerial &+= 1
        flow.noteNavigation(to: webView.url)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        flow.noteNavigation(to: webView.url)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        commitSerial &+= 1
        flow.noteNavigation(to: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updateChrome()
        checkForSignedInSession()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateChrome()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        updateChrome()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !finished else { return }
        webView.reload()
    }
}

// MARK: - WKUIDelegate

extension WebLoginWindowController: WKUIDelegate {
    /// There is only one window: a `target=_blank` link or `window.open` loads in the same view when
    /// the main frame asked for an https page, or Google's own subframe (the account menu) for a
    /// Google page; a third-party or user-content frame cannot replace the sign-in page this way.
    /// Only user-initiated requests get here (`javaScriptCanOpenWindowsAutomatically` is off).
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // `sourceFrame` is declared non-null but can be nil; read it through an Optional.
        let source: GeminiSignInFlow.NewWindowSource
        if let frame = navigationAction.sourceFrame as WKFrameInfo? {
            source = frame.isMainFrame
                ? .mainFrame
                : .subframe(scheme: frame.securityOrigin.protocol, host: frame.securityOrigin.host)
        } else {
            source = .subframe(scheme: nil, host: nil)
        }
        if GeminiSignInFlow.loadsNewWindowRequest(to: navigationAction.request.url, from: source) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
