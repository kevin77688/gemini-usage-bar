import AppKit
import Combine
import GeminiUsageCore
import SwiftUI

// CONTRACT (owned by the "app-shell" agent): keep the init and method signatures; implement.
// See docs/DESIGN.md §4.1. Left click toggles the popover, right click shows a small menu
// (Refresh, Open gemini.google.com/usage, Quit). The icon/title update whenever the store or
// settings publish changes.

@MainActor
final class StatusItemController: NSObject {
    private let store: UsageStore
    private let settings: AppSettings
    private let webSession: WebSessionManager
    private let actions: AppActions

    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()

    /// Set when the transient popover closed because of a mouse-down on our own status item, so the
    /// matching mouse-up does not immediately reopen it.
    private var popoverClosedByStatusItemClickAt: Date?
    private var popoverClosedAt: Date?
    /// Last rendered icon inputs, to avoid redrawing an identical image on every store change.
    private var renderedIconKey: String?

    init(store: UsageStore, settings: AppSettings, webSession: WebSessionManager, actions: AppActions) {
        self.store = store
        self.settings = settings
        self.webSession = webSession
        self.actions = actions
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureStatusItem()
        configurePopover()
        observeChanges()
        updateStatusItem()
    }

    var isPopoverShown: Bool { popover.isShown }

    func togglePopover() {
        if popover.isShown {
            closePopover()
            return
        }
        if isMouseUpThatJustClosedPopover() {
            return
        }
        showPopover()
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        // An accessory app must be active for the popover's text fields and ⌘V to work.
        NSApp.activate()
        if popover.isShown {
            popover.contentViewController?.view.window?.makeKey()
            return
        }
        updatePopoverAppearance()
        store.refreshAll(force: false)
        // With browser cookies in use or the setup card up: a cheap re-scan (filesystem only, off
        // the main thread, never the Keychain) picks up a Full Disk Access grant that reached the
        // running app, or a browser installed since.
        store.popoverWillOpen()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
    }

    func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    /// Re-renders the menu bar icon/title from the store.
    func updateStatusItem() {
        guard let button = statusItem.button else { return }

        // One clock for the number and the tooltip, so both agree on which windows have reset.
        let now = Date()
        let fraction = store.menuBarFraction(at: now)
        let level = UsageLevel.level(for: fraction)
        let severity = store.statusSeverity
        let style = settings.menuBarStyle
        // Unknown usage stays neutral: a green icon would suggest "all good". So does a Gemini
        // number the last refresh couldn't confirm (the tooltip says why and how old it is).
        let colorize = settings.colorizeMenuBar && fraction != nil && !isShowingUnconfirmedGemini

        if style == .percentOnly {
            if renderedIconKey != nil {
                button.image = nil
                renderedIconKey = nil
            }
        } else {
            let key = "\(level.rawValue)|\(severity.rawValue)|\(colorize)"
            if key != renderedIconKey || button.image == nil {
                button.image = MenuBarIconRenderer.image(level: level, severity: severity, colorize: colorize)
                renderedIconKey = key
            }
        }

        let title = MenuBarIconRenderer.title(fraction: fraction, style: style)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        ]
        if colorize {
            attributes[.foregroundColor] = MenuBarIconRenderer.color(for: level)
        }
        button.attributedTitle = NSAttributedString(string: title, attributes: attributes)

        switch style {
        case .iconAndPercent: button.imagePosition = .imageLeading
        case .percentOnly: button.imagePosition = .noImage
        case .iconOnly: button.imagePosition = .imageOnly
        }

        let label = accessibilityLabel(fraction: fraction, severity: severity)
        button.setAccessibilityLabel(label)
        button.toolTip = toolTip(fallback: label, now: now)
    }

    /// True when the menu bar number comes from the Gemini app (the same choice as
    /// `UsageStore.menuBarFraction`) and its last refresh failed, so the number may be out of date.
    private var isShowingUnconfirmedGemini: Bool {
        settings.geminiAppEnabled && settings.menuBarMetric != .antigravity
            && store.gemini != nil && store.geminiError != nil
    }

    // MARK: - Setup

    private func configureStatusItem() {
        statusItem.autosaveName = "GeminiUsageBar"
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let rootView = PopoverView(store: store, settings: settings, webSession: webSession, actions: actions)
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func observeChanges() {
        // objectWillChange fires before the new value is stored; the debounce (on the main queue,
        // which also runs while a menu is tracking) reads the settled state.
        store.objectWillChange
            .merge(with: settings.objectWillChange)
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)

        // Keep an open popover in step with the Appearance setting / system dark mode.
        settings.$appearance
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePopoverAppearance() }
            .store(in: &cancellables)
        NSApp.publisher(for: \.effectiveAppearance)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePopoverAppearance() }
            .store(in: &cancellables)
    }

    /// The status item lives in the menu bar, whose appearance follows the wallpaper rather than
    /// the system/app setting, so pin the popover to the app's effective light/dark appearance.
    private func updatePopoverAppearance() {
        let name = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
        if popover.appearance?.name != name {
            popover.appearance = NSAppearance(named: name)
        }
    }

    // MARK: - Clicks

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isContextClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isContextClick {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func isMouseUpThatJustClosedPopover() -> Bool {
        // Only a click on the status item itself can be the one that just closed the popover
        // (the hotkey path never matches).
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp,
              let buttonWindow = statusItem.button?.window, event.window === buttonWindow else {
            return false
        }
        let now = Date()
        defer {
            popoverClosedByStatusItemClickAt = nil
            popoverClosedAt = nil
        }
        if let closedAt = popoverClosedByStatusItemClickAt, now.timeIntervalSince(closedAt) < 1.5 {
            return true
        }
        // Fallback when the closing event was not observable: a close a moment ago means this
        // click is the one that dismissed the popover.
        if let closedAt = popoverClosedAt, now.timeIntervalSince(closedAt) < 0.2 {
            return true
        }
        return false
    }

    private func showContextMenu() {
        closePopover()
        popoverClosedByStatusItemClickAt = nil
        popoverClosedAt = nil
        let menu = NSMenu()
        menu.autoenablesItems = false

        let refresh = NSMenuItem(title: "Refresh Now", action: #selector(menuRefresh), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        let usagePage = NSMenuItem(title: "Open Gemini Usage Page", action: #selector(menuOpenUsagePage), keyEquivalent: "")
        usagePage.target = self
        menu.addItem(usagePage)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit GeminiUsageBar", action: #selector(menuQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        // Attach the menu only for this click so a plain left click keeps toggling the popover.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() {
        actions.refreshNow()
    }

    @objc private func menuOpenUsagePage() {
        actions.openURL(AppLinks.usagePage(accountIndex: settings.accountIndex))
    }

    @objc private func menuQuit() {
        actions.quit()
    }

    // MARK: - Accessibility

    private func accessibilityLabel(fraction: Double?, severity: StatusSeverity) -> String {
        var label = fraction == nil
            ? "Gemini usage unavailable"
            : "Gemini usage" + MenuBarIconRenderer.title(fraction: fraction, style: .iconAndPercent)
        if fraction != nil && isShowingUnconfirmedGemini {
            label += ", may be out of date"
        }
        if severity > .operational {
            label += ", Google status: \(severity.label)"
        }
        return label
    }

    private func toolTip(fallback: String, now: Date) -> String {
        var lines: [String] = []
        if settings.geminiAppEnabled {
            let error = store.geminiError.map {
                GeminiErrorText.message(for: $0, source: settings.credentialSource, accountIndex: settings.accountIndex)
            }
            if let gemini = store.gemini {
                let parts = [("5-hour", gemini.fiveHour), ("weekly", gemini.weekly)].compactMap { name, window -> String? in
                    guard let window else { return nil }
                    // Numbers from before a reset that has since happened don't count any more (the
                    // menu bar drops them at the same moment).
                    if window.hasReset(now: now) { return "\(name) reset" }
                    guard let percent = window.usedPercent else { return nil }
                    return "\(name) \(percent)%"
                }
                if !parts.isEmpty {
                    var line = "Gemini app: " + parts.joined(separator: " · ")
                    if error != nil {
                        line += " (as of \(RelativeTime.timestamp(gemini.fetchedAt, now: now)))"
                    }
                    lines.append(line)
                }
                if let error {
                    lines.append((parts.isEmpty ? "Gemini app: " : "Couldn't refresh: ") + error)
                }
            } else if let error {
                lines.append("Gemini app: " + error)
            }
        }
        // Only while agy is found: numbers kept from before it went missing can't be refreshed.
        if let antigravity = store.antigravity, settings.antigravityEnabled, store.antigravityAvailable {
            let parts = antigravity.groups.compactMap { group -> String? in
                let used = group.windows
                    .filter { !$0.hasReset(now: now) }
                    .compactMap(\.usedFraction)
                    .max()
                return used.map { "\(group.shortName) \(Int(($0 * 100).rounded()))%" }
            }
            if !parts.isEmpty {
                lines.append("Antigravity: " + parts.joined(separator: " · "))
            }
        }
        if let status = store.status, status.overall > .operational {
            lines.append(status.headline)
        }
        return lines.isEmpty ? fallback : lines.joined(separator: "\n")
    }
}

// MARK: - NSPopoverDelegate

extension StatusItemController: NSPopoverDelegate {
    func popoverWillClose(_ notification: Notification) {
        popoverClosedAt = Date()
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown,
           let buttonWindow = statusItem.button?.window,
           event.window === buttonWindow {
            popoverClosedByStatusItemClickAt = Date()
        }
    }

    func popoverDidShow(_ notification: Notification) {
        statusItem.button?.highlight(true)
    }

    func popoverDidClose(_ notification: Notification) {
        popoverClosedAt = Date()
        statusItem.button?.highlight(false)
    }
}
