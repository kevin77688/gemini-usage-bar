import AppKit
import Combine
import GeminiUsageCore

// CONTRACT (owned by the "app-shell" agent): implement. See docs/DESIGN.md §4.1.
// Wires AppSettings + WebSessionManager + NotificationManager + UsageStore + StatusItemController,
// installs a hidden main menu (Edit: Undo/Cut/Copy/Paste/Select All so ⌘V works in text fields),
// registers the ⌥⌘G hotkey when enabled, and builds AppActions for the views.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {}

    func applicationWillTerminate(_ notification: Notification) {}
}
