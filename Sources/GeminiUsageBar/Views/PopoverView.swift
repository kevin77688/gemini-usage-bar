import AppKit
import Combine
import GeminiUsageCore
import SwiftUI

// CONTRACT (owned by the "app-ui" agent): keep the init signature; implement the view tree
// (split into more files under Views/ as needed). See docs/DESIGN.md §5.

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var webSession: WebSessionManager
    let actions: AppActions

    @ViewLocal.State private var showSettings = false
    @ViewLocal.State private var showIncidents = false
    /// Drives every countdown and "N min ago"; ticks once a minute.
    @ViewLocal.State private var now = Date()
    @Environment(\.colorScheme) private var colorScheme

    private let minuteTicker = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    init(store: UsageStore, settings: AppSettings, webSession: WebSessionManager, actions: AppActions) {
        self.store = store
        self.settings = settings
        self.webSession = webSession
        self.actions = actions
    }

    static let width: CGFloat = 360
    static let minHeight: CGFloat = 100
    static let maxHeight: CGFloat = 600

    /// Scroll target when Settings opens: the footer row, so the gear stays in view above the panel.
    private static let settingsScrollAnchor = "popover.footer"

    var body: some View {
        ScrollViewReader { proxy in
            // Height = content height clamped to 100...600. Content that fits is laid out directly;
            // only taller content goes into a ScrollView. Besides matching the popover to its
            // content, this keeps the view renderable by ImageRenderer (`--render-preview`), which
            // draws a ScrollView as blank.
            PopoverHeightLayout(width: Self.width, minHeight: Self.minHeight, maxHeight: Self.maxHeight) {
                ViewThatFits(in: .vertical) {
                    content(scrollable: false)
                    ScrollView(.vertical) {
                        content(scrollable: true)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .background(Color.popoverScrim(colorScheme))
            .onChange(of: showSettings) { _, isOpen in
                guard isOpen else { return }
                // Give the popover a moment to grow (and switch to its scrolling layout) first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(Self.settingsScrollAnchor, anchor: .top)
                    }
                }
            }
        }
        .frame(width: Self.width)
        .background(keyboardShortcuts)
        .onAppear { now = Date() }
        .onReceive(minuteTicker) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.willShowNotification)) { _ in
            now = Date()
        }
        // Any store change, including the tick at a window's reset time, re-reads the clock, so
        // the rows drop a window that has reset together with the menu bar and its tooltip.
        .onReceive(store.objectWillChange) { _ in now = Date() }
        .preferredColorScheme(preferredColorScheme)
    }

    private var preferredColorScheme: ColorScheme? {
        switch settings.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// A custom agy path is set: if it's wrong, the section stays up to say so (with auto-detect,
    /// a missing agy just hides the section).
    private var hasCustomAgyPath: Bool {
        !settings.antigravityPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Also when an auto-detected agy can't be used (an Intel-only build): the section says why
    /// instead of Antigravity silently disappearing.
    private var showsAntigravity: Bool {
        StoreRules.showsAntigravitySection(
            enabled: settings.antigravityEnabled,
            agyAvailable: store.antigravityAvailable,
            hasCustomPath: hasCustomAgyPath,
            unusableReason: store.antigravityUnusableReason
        )
    }

    /// When the numbers on screen were fetched: the oldest of the sources shown with data, so a
    /// fresh Antigravity result can't make hours-old Gemini bars look current.
    private var dataUpdatedAt: Date? {
        var fetched: [Date] = []
        if settings.geminiAppEnabled, !store.needsSetup, let gemini = store.gemini {
            fetched.append(gemini.fetchedAt)
        }
        if showsAntigravity, let antigravity = store.antigravity {
            fetched.append(antigravity.fetchedAt)
        }
        return fetched.min() ?? store.lastRefresh
    }

    // MARK: Content

    private func content(scrollable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            PopoverHeader(
                // A cached plan/email would contradict the "Connect your Google account" card.
                plan: store.needsSetup ? nil : store.gemini?.plan,
                email: store.needsSetup ? nil : store.gemini?.accountEmail,
                isRefreshing: store.isRefreshing
            )

            if store.needsSetup {
                AccountSetupView(store: store, actions: actions)
            } else if settings.geminiAppEnabled {
                GeminiSectionView(store: store, settings: settings, actions: actions, now: now)
            }

            if showsAntigravity {
                if store.needsSetup || settings.geminiAppEnabled {
                    Divider()
                }
                AntigravitySectionView(
                    usage: store.antigravity,
                    error: store.antigravityError,
                    resetStyle: settings.resetTimeStyle,
                    showPace: settings.paceMarkerEnabled,
                    now: now,
                    hasCustomPath: hasCustomAgyPath,
                    agyIsUnusable: store.antigravityUnusableReason != nil
                )
            }

            if !settings.geminiAppEnabled && !showsAntigravity {
                Text(settings.antigravityEnabled
                     ? "The Gemini app source is off and the agy CLI wasn't found. Check Settings → Sources."
                     : "All usage sources are off. Turn one on in Settings → Sources.")
                    .font(.caption)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            StatusSectionView(
                status: store.status,
                statusError: store.statusError,
                severity: store.statusSeverity,
                trackedServices: settings.trackedStatusServices,
                now: now,
                isExpanded: $showIncidents,
                openURL: actions.openURL
            )

            Divider()

            footer
                // Only the scrolling copy is a scroll target; ids must be unique for the reader.
                .id(scrollable ? Self.settingsScrollAnchor : "popover.footer.static")

            if showSettings {
                SettingsView(store: store, settings: settings, webSession: webSession, actions: actions)
            }
        }
        .padding(16)
        .frame(width: Self.width, alignment: .topLeading)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 2) {
            Text(store.isRefreshing ? "Refreshing…" : UsageFormatting.updatedDescription(dataUpdatedAt, now: now))
                .font(.caption)
                .foregroundStyle(Color.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            footerButton("arrow.clockwise", help: "Refresh now (⌘R)", action: actions.refreshNow)
                .disabled(store.isRefreshing)
            footerButton("arrow.up.right.square", help: "Open gemini.google.com/usage") {
                actions.openURL(AppLinks.usagePage(accountIndex: settings.accountIndex))
            }
            footerButton(showSettings ? "gearshape.fill" : "gearshape", help: showSettings ? "Hide settings (⌘,)" : "Settings (⌘,)") {
                showSettings.toggle()
            }
            footerButton("power", help: "Quit GeminiUsageBar", action: actions.quit)
        }
    }

    private func footerButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(IconButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    /// ⌘R / ⌘, registered once, outside the ViewThatFits candidates (each holds a copy of the
    /// content, so shortcuts on the visible buttons could fire twice).
    private var keyboardShortcuts: some View {
        ZStack {
            Button("Refresh", action: actions.refreshNow)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.isRefreshing)
            Button("Settings") { showSettings.toggle() }
                .keyboardShortcut(",", modifiers: .command)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Fixed width; height = the content's ideal height at that width, clamped to min...max.
/// Computed synchronously during layout (no measure-then-resize pass), so the first frame and
/// offscreen renders already have the right size.
struct PopoverHeightLayout: Layout {
    var width: CGFloat
    var minHeight: CGFloat
    var maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews
            .map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
            .max() ?? 0
        return CGSize(width: width, height: min(max(natural.rounded(.up), minHeight), maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
            )
        }
    }
}

/// "Gemini Usage  [PRO]" with the account email and a spinner while refreshing.
private struct PopoverHeader: View {
    let plan: GeminiPlan?
    let email: String?
    let isRefreshing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 6) {
                Text("Gemini Usage")
                    .font(.headline)
                if let plan {
                    PlanBadge(plan: plan)
                }
                Spacer(minLength: 8)
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .frame(width: 16, height: 16)
                        .accessibilityLabel("Refreshing")
                }
            }
            .frame(minHeight: 18)
            if let email, !email.isEmpty {
                Text(email)
                    .font(.caption)
                    .foregroundStyle(Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

/// Content of the "Paste cookie" window.
struct CookieEntryView: View {
    /// Returns nil on success or an error message to display.
    let onSave: (String) -> String?
    let onCancel: () -> Void

    @ViewLocal.State private var text = ""
    @ViewLocal.State private var message: String?
    @ViewLocal.State private var messageIsError = true
    @FocusState private var editorFocused: Bool

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Paste your Gemini cookie")
                    .font(.headline)
                Text("Use this when Sign in with Google and browser cookies aren't an option.")
                    .font(.caption)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 5) {
                step(1, "Open [gemini.google.com/usage](https://gemini.google.com/usage) in your browser")
                step(2, "Open Developer Tools → Network, reload")
                step(3, "Select the **executeQuery** (or **usage**) request")
                step(4, "Copy the **Cookie** request header — or right-click → **Copy as cURL**; the whole command works")
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .focused($editorFocused)
                    .padding(6)
                if text.isEmpty {
                    Text("SID=…; __Secure-1PSID=…; __Secure-1PSIDTS=…")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.secondaryText.opacity(0.7))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 140, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(editorFocused ? 0.3 : 0.15), lineWidth: 1)
            )

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "lock.fill")
                Text("Stored in your macOS Keychain. Sent only to gemini.google.com.")
            }
            .font(.caption2)
            .foregroundStyle(Color.secondaryText)

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(messageIsError ? Color.red : Color.usageGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 420, idealWidth: 480, maxWidth: .infinity, minHeight: 400, idealHeight: 440, maxHeight: .infinity)
        .onAppear { editorFocused = true }
        .onChange(of: text) { _, newText in
            // Editing clears a stale message (but not the "Saved" note when the editor is emptied).
            if messageIsError || !newText.isEmpty { message = nil }
        }
    }

    private func step(_ number: Int, _ markdown: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .monospacedDigit()
                .foregroundStyle(Color.secondaryText)
                .frame(width: 14, alignment: .trailing)
            Text(LocalizedStringKey(markdown))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        if let error = onSave(text) {
            messageIsError = true
            message = error
        } else {
            messageIsError = false
            message = "Saved. Refreshing usage…"
            // Don't keep the secret around in the editor.
            text = ""
        }
    }
}
