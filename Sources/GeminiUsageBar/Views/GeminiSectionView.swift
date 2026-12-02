import GeminiUsageCore
import SwiftUI

/// Gemini app usage (gemini.google.com/usage): the rolling 5-hour window ("Current usage") and the
/// weekly limit, the Extra usage state, and the error line. Stale data stays visible under an
/// error so a failed refresh doesn't blank the bars.
struct GeminiSectionView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    let actions: AppActions
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = displayedError {
                errorLine(for: error)
            }

            if let usage = store.gemini {
                if let window = usage.fiveHour {
                    row(title: "Current usage · 5-hour", window: window)
                }
                if let window = usage.weekly {
                    row(title: "Weekly limit", window: window)
                }
                if usage.windows.isEmpty {
                    Text(usage.canSeeUsageLimits == false
                         ? "This account has no Gemini usage limits to show."
                         : "Google didn't report any usage limits for this account.")
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let extraUsage = usage.extraUsageEnabled {
                    extraUsageLink(isOn: extraUsage)
                        // Belongs to the rows above rather than being a row of its own.
                        .padding(.top, usage.windows.isEmpty ? 0 : -8)
                }
            } else if displayedError == nil {
                LoadingLine(text: "Checking Gemini usage…")
            }
        }
    }

    // MARK: Rows

    private func row(title: String, window: UsageWindow) -> some View {
        UsageWindowRow(
            title: title,
            window: window,
            resetStyle: settings.resetTimeStyle,
            showPace: settings.paceMarkerEnabled,
            showCredits: settings.showRemainingCredits,
            now: now
        )
    }

    private func extraUsageLink(isOn: Bool) -> some View {
        Button {
            actions.openURL(AppLinks.usagePage(accountIndex: settings.accountIndex))
        } label: {
            HStack(spacing: 3) {
                Text("Extra usage: \(isOn ? "On" : "Off")")
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8, weight: .semibold))
            }
            .font(.caption)
        }
        .buttonStyle(LinkButtonStyle(color: .secondaryText))
        .help("Keep using Gemini with AI credits after reaching a limit. Opens gemini.google.com/usage.")
    }

    // MARK: Errors

    /// `.notConfigured` is already explained by the setup card.
    private var displayedError: UsageError? {
        guard let error = store.geminiError else { return nil }
        if error == .notConfigured && store.needsSetup { return nil }
        return error
    }

    private func errorLine(for error: UsageError) -> some View {
        let message = error.errorDescription ?? "Couldn't read Gemini usage."
        guard error.isAuthProblem else {
            return ErrorLine(message: message)
        }
        switch settings.credentialSource {
        case .webLogin, .none:
            return ErrorLine(message: message, buttonTitle: "Sign in again", action: actions.signInWithGoogle)
        case .manual:
            return ErrorLine(message: message, buttonTitle: "Sign in again", action: actions.openCookieEntry)
        case .browser:
            // Cookies are re-read from the browser on every refresh: sign in there, then retry.
            return ErrorLine(message: message, buttonTitle: "Retry", action: actions.refreshNow)
        }
    }
}
