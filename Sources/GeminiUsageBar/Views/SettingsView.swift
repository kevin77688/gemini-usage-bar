import GeminiUsageCore
import SwiftUI

/// Inline settings panel, toggled by the gear in the popover footer (DESIGN §5.2 item 7).
struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var webSession: WebSessionManager
    let actions: AppActions

    /// The user picked "Browser" but no profile yet: show the profile menu before switching.
    @ViewLocal.State private var isChoosingBrowser = false
    @ViewLocal.State private var openAtLogin = false
    @ViewLocal.State private var loginItemMessage: String?
    @ViewLocal.State private var isSigningOut = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            accountSection
            Divider()
            sourcesSection
            Divider()
            menuBarSection
            Divider()
            displaySection
            Divider()
            notificationsSection
            Divider()
            statusServicesSection
            Divider()
            generalSection
            Divider()
            aboutSection
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.1))
        )
        .onAppear {
            openAtLogin = LoginItemManager.isEnabled
            loginItemMessage = nil
        }
    }

    // MARK: Account

    private var accountSection: some View {
        SettingsGroup(title: "Account") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: connectionIcon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(connectionColor)
                Text(connectionSummary)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ChoicePills(
                selection: Binding(get: { effectiveSource }, set: { choose($0) }),
                options: [
                    ChoiceOption("Google sign-in", .webLogin),
                    ChoiceOption("Browser", .browser),
                    ChoiceOption("Cookie", .manual),
                ],
                minWidth: 52
            )

            sourceDetail

            SettingsRow(title: "Google account", subtitle: "Signed-in account number, as in gemini.google.com/u/N") {
                ChoicePills(
                    selection: Binding(get: { settings.accountIndex }, set: { setAccountIndex($0) }),
                    options: (0...4).map { ChoiceOption("\($0)", $0) },
                    minWidth: 10
                )
            }

            if canSignOut {
                HStack {
                    Spacer()
                    Button(isSigningOut ? "Signing Out…" : "Sign Out") { signOut() }
                        .buttonStyle(PillButtonStyle(kind: .destructive))
                        .disabled(isSigningOut)
                        .help("Forget the Google session, the pasted cookie and the browser choice")
                }
            }
        }
    }

    private var effectiveSource: AppSettings.CredentialSource {
        isChoosingBrowser ? .browser : settings.credentialSource
    }

    /// `BrowserProfile.availableSelection`: a saved Firefox default-profile placeholder still shows
    /// once Full Disk Access lists the real profiles instead, and so does a saved profile privacy
    /// protection hides (flagged); a placeholder with no Firefox listed any more doesn't.
    private var currentBrowserProfile: BrowserProfile? {
        guard let id = settings.browserProfileID else { return nil }
        return BrowserProfile.availableSelection(id, in: store.browserProfiles)
    }

    /// `StoreRules.offersFullDiskAccessSettings`: not just because Safari is installed.
    private var showsPrivacySettingsButton: Bool {
        StoreRules.offersFullDiskAccessSettings(
            selected: currentBrowserProfile,
            choosingProfile: isChoosingBrowser,
            listed: store.browserProfiles,
            usesBrowserCookies: settings.credentialSource == .browser,
            geminiError: store.geminiError
        )
    }

    private var connectionSummary: String {
        let email = store.gemini?.accountEmail.map { " as \($0)" } ?? ""
        switch settings.credentialSource {
        case .webLogin:
            return webSession.hasSession ? "Signed in with Google\(email)" : "Google sign-in expired — sign in again"
        case .browser:
            if let profile = currentBrowserProfile { return "Using cookies from \(profile.displayName)" }
            return "Browser cookies — choose a profile"
        case .manual:
            return store.hasManualCookie ? "Using a pasted cookie\(email)" : "No cookie pasted yet"
        case .none:
            return "Not connected"
        }
    }

    private var connectionIcon: String {
        isConnected ? "checkmark.circle.fill" : "circle.dashed"
    }

    private var connectionColor: Color {
        isConnected ? .usageGreen : .secondaryText
    }

    private var isConnected: Bool {
        switch settings.credentialSource {
        case .webLogin: return webSession.hasSession
        case .browser: return currentBrowserProfile != nil
        case .manual: return store.hasManualCookie
        case .none: return false
        }
    }

    private var canSignOut: Bool {
        settings.credentialSource != .none || webSession.hasSession || store.hasManualCookie
    }

    @ViewBuilder
    private var sourceDetail: some View {
        switch effectiveSource {
        case .webLogin:
            detailRow(
                webSession.hasSession
                    ? "Session kept in the app's own WebKit store."
                    : "Opens a Google sign-in window."
            ) {
                Button(webSession.hasSession ? "Sign In Again…" : "Sign In…", action: actions.signInWithGoogle)
                    .buttonStyle(PillButtonStyle())
            }
        case .browser:
            VStack(alignment: .leading, spacing: 4) {
                BrowserProfilesMenu(
                    profiles: store.browserProfiles,
                    selectedID: settings.credentialSource == .browser
                        ? settings.browserProfileID.flatMap { BrowserProfile.listedID(forSelection: $0, in: store.browserProfiles) }
                        : nil,
                    onSelect: { profile in
                        isChoosingBrowser = false
                        store.useBrowserProfile(profile)
                    },
                    onRescan: { store.reloadBrowserProfiles() }
                ) {
                    Text(currentBrowserProfile?.displayName ?? "Choose a browser profile…")
                }
                .fixedSize(horizontal: false, vertical: true)
                Text(BrowserAccessText.settingsDetail)
                    .font(.caption2)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if showsPrivacySettingsButton {
                    Button("Open Privacy Settings…", action: actions.openPrivacySettings)
                        .buttonStyle(PillButtonStyle())
                        .help(BrowserAccessText.buttonHelp)
                }
            }
        case .manual:
            detailRow(store.hasManualCookie ? "Stored in your macOS Keychain." : "Paste the Cookie header from your browser.") {
                Button(store.hasManualCookie ? "Replace…" : "Paste Cookie…", action: actions.openCookieEntry)
                    .buttonStyle(PillButtonStyle())
            }
        case .none:
            Text("Choose how GeminiUsageBar signs in to gemini.google.com.")
                .font(.caption2)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailRow<Trailing: View>(_ text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.caption2)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
                .fixedSize()
        }
    }

    private func choose(_ source: AppSettings.CredentialSource) {
        isChoosingBrowser = false
        switch source {
        case .webLogin:
            if webSession.hasSession {
                guard settings.credentialSource != .webLogin else { return }
                settings.credentialSource = .webLogin
                store.refreshAll(force: true)
            } else {
                actions.signInWithGoogle()
            }
        case .browser:
            guard settings.credentialSource != .browser else { return }
            if let profile = currentBrowserProfile {
                store.useBrowserProfile(profile)
            } else {
                // Which browser is the user's call; switch once a profile is picked.
                isChoosingBrowser = true
                if store.browserProfiles.isEmpty { store.reloadBrowserProfiles() }
            }
        case .manual:
            if store.hasManualCookie {
                guard settings.credentialSource != .manual else { return }
                settings.credentialSource = .manual
                store.refreshAll(force: true)
            } else {
                actions.openCookieEntry()
            }
        case .none:
            break
        }
    }

    private func setAccountIndex(_ index: Int) {
        guard index != settings.accountIndex else { return }
        settings.accountIndex = index
        store.refreshAll(force: true)
    }

    private func signOut() {
        isSigningOut = true
        isChoosingBrowser = false
        Task {
            await store.signOut()
            isSigningOut = false
        }
    }

    // MARK: Sources

    private var sourcesSection: some View {
        SettingsGroup(title: "Sources") {
            SettingsToggle(
                title: "Gemini app",
                subtitle: "5-hour and weekly limits from gemini.google.com",
                isOn: Binding(get: { settings.geminiAppEnabled }, set: { isOn in
                    settings.geminiAppEnabled = isOn
                    if isOn { Task { await store.refreshGemini() } }
                })
            )
            SettingsToggle(
                title: "Antigravity",
                // An agy that was found but can't be used says why (e.g. an Intel-only build).
                subtitle: store.antigravityAvailable
                    ? "Per-model-group quotas from the agy CLI"
                    : store.antigravityUnusableReason ?? "Needs the agy CLI — auto-detected, or set its path",
                isOn: Binding(get: { settings.antigravityEnabled }, set: { isOn in
                    settings.antigravityEnabled = isOn
                    if isOn { Task { await store.refreshAntigravity() } }
                })
            )
            if settings.antigravityEnabled {
                HStack(spacing: 8) {
                    Text("agy path")
                        .font(.caption)
                    TextField("Auto-detect (~/.gemini/bin/agy)", text: $settings.antigravityPath)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(size: 11, design: .monospaced))
                        .autocorrectionDisabled()
                        .onSubmit { Task { await store.refreshAntigravity() } }
                }
            }
        }
    }

    // MARK: Menu bar

    /// What the "From" choice means right now (nil when it needs no explanation).
    private var menuBarSourceHint: String? {
        switch settings.menuBarSource {
        case .antigravity:
            return settings.antigravityEnabled
                ? "Highest of Antigravity's model groups"
                : "Antigravity is off under Sources"
        case .geminiApp:
            return settings.geminiAppEnabled ? nil : "Gemini app is off: Antigravity's number"
        }
    }

    private var menuBarSection: some View {
        SettingsGroup(title: "Menu bar") {
            SettingsRow(title: "Shows") {
                ChoicePills(
                    selection: $settings.menuBarWindow,
                    options: AppSettings.MenuBarWindow.allCases.map { ChoiceOption($0.title, $0) },
                    minWidth: 44
                )
            }
            SettingsRow(title: "From", subtitle: menuBarSourceHint) {
                ChoicePills(
                    selection: $settings.menuBarSource,
                    options: AppSettings.MenuBarSource.allCases.map { ChoiceOption($0.title, $0) },
                    minWidth: 44
                )
            }
            SettingsRow(title: "Style") {
                ChoicePills(
                    selection: $settings.menuBarStyle,
                    options: AppSettings.MenuBarStyle.allCases.map { ChoiceOption($0.title, $0) },
                    minWidth: 40
                )
            }
            SettingsToggle(
                title: "Colour by usage",
                subtitle: "Green below 70%, yellow below 90%, red above",
                isOn: $settings.colorizeMenuBar
            )
        }
    }

    // MARK: Display

    private var displaySection: some View {
        SettingsGroup(title: "Display") {
            SettingsRow(title: "Refresh every") {
                ChoicePills(
                    selection: $settings.refreshIntervalMinutes,
                    options: AppSettings.refreshIntervalOptions.map { ChoiceOption("\($0)m", $0) },
                    minWidth: 16
                )
            }
            SettingsRow(title: "Reset times") {
                ChoicePills(
                    selection: $settings.resetTimeStyle,
                    options: [ChoiceOption("Time left", .countdown), ChoiceOption("Date", .absolute)],
                    minWidth: 48
                )
            }
            SettingsToggle(
                title: "Pace marker",
                subtitle: "Tick where usage would be if spread evenly over the window",
                isOn: $settings.paceMarkerEnabled
            )
            SettingsToggle(
                title: "Remaining credits",
                subtitle: "Show credits left under the Gemini app bars",
                isOn: $settings.showRemainingCredits
            )
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        SettingsGroup(title: "Notifications") {
            SettingsToggle(
                title: "Usage alerts",
                subtitle: "When a limit passes one of these thresholds",
                isOn: $settings.usageNotificationsEnabled
            )
            TogglePills(
                options: AppSettings.thresholdOptions.map { ChoiceOption("\($0)%", $0) },
                isSelected: { settings.notificationThresholds.contains($0) },
                toggle: { settings.toggleThreshold($0) }
            )
            .disabled(!settings.usageNotificationsEnabled)
            SettingsToggle(
                title: "Limit resets",
                subtitle: "When a window that reached 90% resets",
                isOn: $settings.resetNotificationsEnabled
            )
            SettingsToggle(
                title: "Service incidents",
                subtitle: "New and resolved incidents for tracked services",
                isOn: $settings.statusNotificationsEnabled
            )
            Button("Send Test Notification", action: actions.sendTestNotification)
                .buttonStyle(PillButtonStyle())
        }
    }

    // MARK: Status services

    private var statusServicesSection: some View {
        SettingsGroup(title: "Status services") {
            Text("Only incidents for ticked services are shown and notified.")
                .font(.caption2)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading,
                spacing: 4
            ) {
                ForEach(StatusService.catalog) { service in
                    Toggle(isOn: Binding(
                        get: { settings.trackedStatusServiceIDs.contains(service.id) },
                        set: { _ in
                            settings.toggleStatusService(service.id)
                            Task { await store.refreshStatus() }
                        }
                    )) {
                        Text(service.name)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .toggleStyle(.checkbox)
                    .help(service.feed == .workspace ? "Google Workspace Status Dashboard" : "Google Cloud Service Health")
                }
            }
        }
    }

    // MARK: General

    private var generalSection: some View {
        SettingsGroup(title: "General") {
            SettingsToggle(
                title: "Keyboard shortcut ⌥⌘G",
                subtitle: "Open this popover from anywhere",
                isOn: $settings.hotKeyEnabled
            )
            SettingsToggle(
                title: "Open at login",
                isOn: Binding(get: { openAtLogin }, set: { setOpenAtLogin($0) })
            )
            if let loginItemMessage {
                Text(loginItemMessage)
                    .font(.caption2)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsRow(title: "Appearance") {
                ChoicePills(
                    selection: $settings.appearance,
                    options: AppSettings.Appearance.allCases.map { ChoiceOption($0.title, $0) },
                    minWidth: 40
                )
            }
        }
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            try LoginItemManager.setEnabled(enabled)
            openAtLogin = LoginItemManager.isEnabled
            loginItemMessage = enabled && !openAtLogin
                ? "macOS may ask you to allow GeminiUsageBar in System Settings → General → Login Items."
                : nil
        } catch {
            openAtLogin = LoginItemManager.isEnabled
            loginItemMessage = "Couldn't change the login item: \(error.localizedDescription)"
        }
    }

    // MARK: About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("GeminiUsageBar \(AppInfo.version)")
                    .foregroundStyle(Color.secondaryText)
                Spacer(minLength: 8)
                Button {
                    actions.openURL(AppLinks.repository)
                } label: {
                    HStack(spacing: 2) {
                        Text("GitHub")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 7, weight: .semibold))
                    }
                }
                .buttonStyle(LinkButtonStyle())
                .fixedSize()
                .help(AppLinks.repository.absoluteString)
            }
            Text("Unofficial. Uses the same endpoints as gemini.google.com.")
                .foregroundStyle(Color.secondaryText)
        }
        .font(.caption2)
    }
}

// MARK: - Building blocks

/// Titled group of settings.
struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
            content
        }
    }
}

/// Title (+ optional subtitle) on the left, a compact control on the right.
struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            SettingsLabel(title: title, subtitle: subtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
    }
}

/// Title above a wider control.
struct SettingsStackedRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsLabel(title: title, subtitle: subtitle)
            control
        }
    }
}

/// Switch with the label on the left (mini switch, like ClaudeUsageBar).
struct SettingsToggle: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsLabel(title: title, subtitle: subtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }
}

private struct SettingsLabel: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
