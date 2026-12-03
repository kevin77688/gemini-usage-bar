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

            Text(BrowserAccessText.setupNote(fullDiskAccessNeeded: needsFullDiskAccess))
                .font(.system(size: 10))
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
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

    /// A listed browser profile can only be read with Full Disk Access. Picking one that can't be
    /// read yet ends in the popover's error line, which offers "Open Privacy Settings…".
    private var needsFullDiskAccess: Bool {
        store.browserProfiles.contains(where: \.needsFullDiskAccess)
    }
}

/// What the setup card and Settings say about the permissions browser cookies need.
enum BrowserAccessText {
    static let settingsDetail = "Re-read on every refresh. Chrome-based browsers ask for Keychain access once. "
        + "A browser marked “needs Full Disk Access” (Safari, and on macOS 27 every browser: macOS protects their data) "
        + "can only be read once GeminiUsageBar is switched on in System Settings → Privacy & Security → Full Disk Access."

    static func setupNote(fullDiskAccessNeeded: Bool) -> String {
        fullDiskAccessNeeded
            ? "Chrome-based browsers ask for Keychain access once; browsers marked “needs Full Disk Access” need GeminiUsageBar "
                + "switched on under Privacy & Security → Full Disk Access. Cookies are only sent to Google."
            : "Chrome-based browsers ask for Keychain access once. Cookies are only sent to Google."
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
