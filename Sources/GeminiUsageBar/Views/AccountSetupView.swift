import GeminiUsageCore
import SwiftUI

/// "Connect your Google account" card, shown while the Gemini app source has no credentials.
struct AccountSetupView: View {
    @ObservedObject var store: UsageStore
    let actions: AppActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 18))
                    .foregroundStyle(LinearGradient.gemini)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect your Google account")
                        .font(.subheadline.weight(.semibold))
                    Text("GeminiUsageBar reads the same numbers as gemini.google.com/usage.")
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(action: actions.signInWithGoogle) {
                Text("Sign in with Google")
            }
            .buttonStyle(PillButtonStyle(kind: .prominent, fullWidth: true))

            HStack(spacing: 8) {
                BrowserProfilesMenu(
                    profiles: store.browserProfiles,
                    selectedID: nil,
                    fullWidth: true,
                    onSelect: { store.useBrowserProfile($0) },
                    onRescan: { store.reloadBrowserProfiles() }
                ) {
                    Text("Use browser cookies")
                }
                Button(action: actions.openCookieEntry) {
                    Text("Paste cookie…")
                }
                .buttonStyle(PillButtonStyle(fullWidth: true))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(BrowserAccessText.setupNote(fullDiskAccessNeeded: needsFullDiskAccess))
                    .font(.system(size: 10))
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if needsFullDiskAccess {
                    Button("Open Privacy Settings…", action: actions.openPrivacySettings)
                        .font(.system(size: 10))
                        .buttonStyle(LinkButtonStyle())
                        .help(BrowserAccessText.buttonHelp)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.accentColor.opacity(0.2), lineWidth: 0.5)
        )
        .onAppear {
            if store.browserProfiles.isEmpty { store.reloadBrowserProfiles() }
        }
    }

    /// Privacy protection hides a listed browser's profiles (`StoreRules.setupCardMentionsFullDiskAccess`;
    /// Safari's permanent flag alone doesn't count). Picking one that can't be read yet ends in the
    /// popover's error line, which offers "Open Privacy Settings…" too.
    private var needsFullDiskAccess: Bool {
        StoreRules.setupCardMentionsFullDiskAccess(listed: store.browserProfiles)
    }
}

/// What the setup card, Settings and the popover say about the permissions browser cookies need.
/// One wording for the pane everywhere: System Settings → Privacy & Security → Full Disk Access.
enum BrowserAccessText {
    static let pane = "System Settings → Privacy & Security → Full Disk Access"

    static let settingsDetail = "Re-read on every refresh. Chrome-based browsers ask for Keychain access once. "
        + "Browsers marked “needs Full Disk Access” (Safari, and every browser on macOS 27) can only be read after you "
        + "switch GeminiUsageBar on in \(pane). After an update, remove it there and add it again."

    /// Tooltip of the "Open Privacy Settings…" buttons.
    static let buttonHelp = "Opens \(pane): switch GeminiUsageBar on there (after an update, remove it and add it again). "
        + "If macOS asks to quit and reopen GeminiUsageBar, let it."

    static func setupNote(fullDiskAccessNeeded: Bool) -> String {
        fullDiskAccessNeeded
            ? "Chrome-based browsers ask for Keychain access once. Browsers marked “needs Full Disk Access” can be read "
                + "after you switch GeminiUsageBar on in \(pane). Cookies are only sent to Google."
            : "Chrome-based browsers ask for Keychain access once. Cookies are only sent to Google."
    }

    /// The popover's error line for a browser read that macOS privacy protection blocked: short,
    /// with the re-grant step (the most common cause after an update) but without the pane's
    /// path, which its "Open Privacy Settings…" button opens. The full advice is in the menu bar
    /// tooltip and `--diagnose`.
    /// - Parameter browserProfileID: the saved profile id ("firefox:…"), naming the browser.
    static func popoverMessage(browserProfileID: String?) -> String {
        let browser = browserProfileID
            .flatMap { $0.split(separator: ":", maxSplits: 1).first }
            .flatMap { BrowserKind(rawValue: String($0)) }
        let subject = browser.map { "\($0.displayName)'s cookies" } ?? "the browser's cookies"
        return "Can't read \(subject): GeminiUsageBar needs Full Disk Access. "
            + "If it's already on (for example after an update), remove the app from that list and add it again."
    }
}

/// Menu of detected browser profiles (with an empty-state item and a rescan action), styled as a
/// pill button so it matches the other buttons and renders outside a key window.
struct BrowserProfilesMenu<MenuLabel: View>: View {
    let profiles: [BrowserProfile]
    /// Checked profile, if any.
    let selectedID: String?
    var fullWidth = false
    let onSelect: (BrowserProfile) -> Void
    let onRescan: () -> Void
    @ViewBuilder let label: MenuLabel

    var body: some View {
        Menu {
            if profiles.isEmpty {
                Button("No supported browsers found") {}
                    .disabled(true)
            } else {
                ForEach(profiles) { profile in
                    // "… (needs Full Disk Access)" for profiles macOS privacy protection hides.
                    Toggle(profile.menuTitle, isOn: Binding(
                        get: { profile.id == selectedID },
                        set: { _ in onSelect(profile) }
                    ))
                }
            }
            Divider()
            Button("Rescan Browsers", action: onRescan)
        } label: {
            HStack(spacing: 4) {
                label
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .opacity(0.7)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(PillButtonStyle(fullWidth: fullWidth))
    }
}
