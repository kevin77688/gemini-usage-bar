import AppKit
import Foundation
import WebKit

/// The "Sign in to Google" window: a WKWebView on the app's persistent cookie store with a small
/// Back / Reload / host bar. Owned by `WebSessionManager` while open.
///
/// Success = a navigation finished on gemini.google.com, the store holds SID / __Secure-1PSID for
/// google.com, and the page itself does not look signed out. Then the window closes and
/// `onFinish(true)` is called. Closing the window before that calls `onFinish(false)`.
/// `onFinish` is called exactly once, on the next main-actor turn (never from inside
/// `NSWindow.close`, so the owner may release this controller in the callback).
@MainActor
final class WebLoginWindowController: NSObject {
    private enum PageState: String {
        case signedIn = "in"
        case signedOut = "out"
        case unknown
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

    private let startURL: URL
    private let dataStore: WKWebsiteDataStore
    private let onFinish: (Bool) -> Void

    private let window: NSWindow
    private let webView: WKWebView
    private let backButton = NSButton()
    private let reloadButton = NSButton()
    private let lockIcon = NSImageView()
    private let hostLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var observations: [NSKeyValueObservation] = []

    private var finished = false
    private var isCheckingSession = false
    private var recheckRequested = false
    private var probeContinuation: CheckedContinuation<PageState, Never>?
    private var probeTimeout: Task<Void, Never>?
    private var probeGeneration = 0

    init(startURL: URL, dataStore: WKWebsiteDataStore, userAgent: String, onFinish: @escaping (Bool) -> Void) {
        self.startURL = startURL
        self.dataStore = dataStore
        self.onFinish = onFinish

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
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
        finish(success: false, closeWindow: true)
    }

    // MARK: - Window

    private func configureWindow() {
        window.title = "Sign in to Google"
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

        let separator = NSBox()
        separator.boxType = .separator

        let container = NSView(frame: NSRect(origin: .zero, size: Self.windowSize))
        for view in [bar, separator, webView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 32),

            separator.topAnchor.constraint(equalTo: bar.bottomAnchor),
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
        observations = [
            webView.observe(\.url, options: [.new]) { _, _ in refresh() },
            webView.observe(\.canGoBack, options: [.new]) { _, _ in refresh() },
            webView.observe(\.isLoading, options: [.new]) { _, _ in refresh() },
        ]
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

    // MARK: - Completion

    /// - Parameter closeWindow: false when AppKit is already closing the window (`windowWillClose`).
    private func finish(success: Bool, closeWindow: Bool) {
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

        // Deliver on the next turn: the owner releases this controller (and its window) in the
        // callback, which must not happen while AppKit is still inside -[NSWindow close].
        let onFinish = self.onFinish
        Task { @MainActor in
            withExtendedLifetime(self) {
                onFinish(success)
            }
        }
    }

    /// Called after a navigation finished. Coalesces overlapping checks.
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
                if await self.reachedSignedInUsagePage() {
                    self.finish(success: true, closeWindow: true)
                    break
                }
            } while self.recheckRequested && !self.finished
            self.isCheckingSession = false
        }
    }

    private func reachedSignedInUsagePage() async -> Bool {
        guard !finished, webView.url?.host?.lowercased() == Self.geminiHost else { return false }
        let cookies = await dataStore.httpCookieStore.allCookies()
        guard WebSessionManager.hasGoogleSession(in: cookies) else { return false }
        // Still there after the await? (The page may have redirected meanwhile.)
        guard !finished, webView.url?.host?.lowercased() == Self.geminiHost else { return false }
        // Stale cookies from an old session keep SID around while the page shows its signed-out
        // state; only an explicit "signed out" verdict blocks success.
        return await probePageState() != .signedOut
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
        finish(success: false, closeWindow: false)
    }
}

// MARK: - WKNavigationDelegate

extension WebLoginWindowController: WKNavigationDelegate {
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
    /// `target=_blank` links and `window.open` load in the same view (there is only one window).
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, url.scheme?.lowercased() != "about" {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
