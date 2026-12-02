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
    init(store: UsageStore, settings: AppSettings, webSession: WebSessionManager, actions: AppActions) {
        super.init()
    }

    func togglePopover() {}

    func showPopover() {}

    func closePopover() {}

    /// Re-renders the menu bar icon/title from the store.
    func updateStatusItem() {}
}
