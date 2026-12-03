import Foundation

/// Actions the SwiftUI views ask the AppKit layer to perform (windows, URLs, quitting).
/// Built by AppDelegate; views receive it as a plain value so they stay previewable.
struct AppActions {
    /// Opens the in-app Google sign-in window.
    var signInWithGoogle: () -> Void
    /// Opens the "Paste cookie" window.
    var openCookieEntry: () -> Void
    var openURL: (URL) -> Void
    /// Opens System Settings → Privacy & Security → Full Disk Access, where the user switches
    /// GeminiUsageBar on to read browser cookies macOS protects.
    var openPrivacySettings: () -> Void
    var refreshNow: () -> Void
    var sendTestNotification: () -> Void
    /// Closes the popover (e.g. before opening a window).
    var closePopover: () -> Void
    var quit: () -> Void

    static let noop = AppActions(
        signInWithGoogle: {},
        openCookieEntry: {},
        openURL: { _ in },
        openPrivacySettings: {},
        refreshNow: {},
        sendTestNotification: {},
        closePopover: {},
        quit: {}
    )
}

enum AppLinks {
    static let usagePage = URL(string: "https://gemini.google.com/usage")!
    static let repository = URL(string: "https://github.com/kevin77688/gemini-usage-bar")!
    static let workspaceStatus = URL(string: "https://www.google.com/appsstatus/dashboard/")!
    static let cloudStatus = URL(string: "https://status.cloud.google.com/")!
    static let aiStudioStatus = URL(string: "https://aistudio.google.com/status")!
    static let googleOneAI = URL(string: "https://one.google.com/ai")!
    /// System Settings → Privacy & Security → Full Disk Access.
    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!

    static func usagePage(accountIndex: Int) -> URL {
        URL(string: "https://gemini.google.com/u/\(max(0, accountIndex))/usage")!
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static let bundleIdentifier = "com.kevin77688.GeminiUsageBar"
}
