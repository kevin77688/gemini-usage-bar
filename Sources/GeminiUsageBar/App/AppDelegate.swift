import AppKit
import Combine
import GeminiUsageCore

// CONTRACT (owned by the "app-shell" agent): implement. See docs/DESIGN.md §4.1.
// Wires AppSettings + WebSessionManager + NotificationManager + UsageStore + StatusItemController,
// installs a hidden main menu (Edit: Undo/Cut/Copy/Paste/Select All so ⌘V works in text fields),
// registers the ⌥⌘G hotkey when enabled, and builds AppActions for the views.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Posted (distributed) by a second launch so the running instance opens its popover.
    static let showPopoverNotification = Notification.Name("com.kevin77688.GeminiUsageBar.showPopover")

    private var settings: AppSettings?
    private var webSession: WebSessionManager?
    private var notifications: NotificationManager?
    private var store: UsageStore?
    private var statusItemController: StatusItemController?
    private var hotKeyManager: HotKeyManager?
    private var cookieEntryWindowController: CookieEntryWindowController?
    private var signalSources: [DispatchSourceSignal] = []
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if handOffToRunningInstance() { return }

        installMainMenu()
        installTerminationSignalHandlers()

        let settings = AppSettings.shared
        let webSession = WebSessionManager()
        let notifications = NotificationManager(settings: settings)
        let store = UsageStore(settings: settings, webSession: webSession, notifications: notifications)
        self.settings = settings
        self.webSession = webSession
        self.notifications = notifications
        self.store = store

        let actions = makeActions(store: store, settings: settings, webSession: webSession, notifications: notifications)
        statusItemController = StatusItemController(store: store, settings: settings, webSession: webSession, actions: actions)

        observeSettings(settings)
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleShowPopoverRequest(_:)),
            name: Self.showPopoverNotification,
            object: nil
        )

        notifications.requestAuthorizationIfNeeded()
        store.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        hotKeyManager?.unregister()
        store?.stop()
    }

    /// Opening the app again (Finder, Spotlight, `open`) while it runs shows the popover.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItemController?.showPopover()
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - Actions for the views

    private func makeActions(
        store: UsageStore,
        settings: AppSettings,
        webSession: WebSessionManager,
        notifications: NotificationManager
    ) -> AppActions {
        AppActions(
            signInWithGoogle: { [weak self] in
                // `hasSession` is false from the moment a sign-out starts, so this never adopts the
                // session being wiped; `presentLogin` then opens the window once the wipe is done.
                if webSession.hasSession, settings.credentialSource != .webLogin {
                    // A session already exists (e.g. the first sign-in window was closed after Google
                    // signed in). A window opened on an existing session waits for a fresh sign-in,
                    // so use the session directly; "Sign In Again…" (source .webLogin) still opens it.
                    store.didFinishWebLogin(success: true)
                    return
                }
                self?.statusItemController?.closePopover()
                NSApp.activate()
                webSession.presentLogin(accountIndex: settings.accountIndex) { outcome in
                    let usingWebSession = settings.credentialSource == .webLogin
                    switch GeminiSignInFlow.followUp(after: outcome, usingWebSession: usingWebSession) {
                    case .adoptSession:
                        store.didFinishWebLogin(success: true)
                    case .refresh:
                        // "Use This Account" on the session in use, or closed without finishing
                        // (e.g. on a passkey prompt after signing in). Not `didFinishWebLogin`: it
                        // would clear the numbers and notification memory of an unchanged session.
                        // The window's page load did what the store's hidden-page recovery does,
                        // so re-reading its cookies now is enough, recovery backoff or not.
                        Task { await store.refreshGemini() }
                    case .nothing:
                        break
                    }
                }
            },
            openCookieEntry: { [weak self] in
                self?.showCookieEntry()
            },
            openURL: { url in
                NSWorkspace.shared.open(url)
            },
            openPrivacySettings: { [weak self] in
                // The profile list is rescanned when the popover opens again after the grant.
                self?.statusItemController?.closePopover()
                NSWorkspace.shared.open(AppLinks.fullDiskAccessSettings)
            },
            refreshNow: {
                store.refreshAll(force: true)
            },
            sendTestNotification: {
                notifications.sendTest()
            },
            closePopover: { [weak self] in
                self?.statusItemController?.closePopover()
            },
            quit: {
                NSApp.terminate(nil)
            }
        )
    }

    private func showCookieEntry() {
        statusItemController?.closePopover()
        if cookieEntryWindowController == nil {
            cookieEntryWindowController = CookieEntryWindowController { [weak self] raw in
                guard let store = self?.store else { return "GeminiUsageBar is not ready yet." }
                do {
                    try store.saveManualCookie(raw)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        }
        cookieEntryWindowController?.show()
    }

    @objc private func handleShowPopoverRequest(_ notification: Notification) {
        statusItemController?.showPopover()
    }

    // MARK: - Settings observers

    private func observeSettings(_ settings: AppSettings) {
        // @Published emits the current value on subscription, so this also applies the initial state.
        settings.$hotKeyEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in self?.setHotKeyEnabled(enabled) }
            .store(in: &cancellables)

        settings.$appearance
            .removeDuplicates()
            .sink { appearance in NSApp.appearance = Self.nsAppearance(for: appearance) }
            .store(in: &cancellables)
    }

    private func setHotKeyEnabled(_ enabled: Bool) {
        if enabled {
            if hotKeyManager == nil {
                hotKeyManager = HotKeyManager { [weak self] in
                    self?.statusItemController?.togglePopover()
                }
            }
            hotKeyManager?.register()
        } else {
            hotKeyManager?.unregister()
        }
    }

    static func nsAppearance(for appearance: AppSettings.Appearance) -> NSAppearance? {
        switch appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - Single instance

    /// When another copy of the app is already running, ask it to show its popover and quit this one.
    /// Only an *older* instance wins, so two copies launched together don't both quit.
    private func handOffToRunningInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let current = NSRunningApplication.current
        let currentLaunch = current.launchDate ?? Date()
        let older = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { other in
                guard other.processIdentifier != current.processIdentifier, !other.isTerminated else { return false }
                let otherLaunch = other.launchDate ?? .distantPast
                return otherLaunch < currentLaunch
                    || (otherLaunch == currentLaunch && other.processIdentifier < current.processIdentifier)
            }
        guard let running = older.first else { return false }

        running.activate(options: [])
        DistributedNotificationCenter.default().postNotificationName(
            Self.showPopoverNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        NSApp.terminate(nil)
        return true
    }

    // MARK: - Termination signals

    /// `kill`/`pkill` (used by scripts/install.sh) quit through NSApp so cleanup still runs.
    private func installTerminationSignalHandlers() {
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Main menu

    /// Accessory apps have no visible menu bar, but key equivalents still go through the main
    /// menu — without an Edit menu ⌘V/⌘C/⌘A do nothing in the popover's text fields.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "GeminiUsageBar")
        appMenu.addItem(withTitle: "Quit GeminiUsageBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
