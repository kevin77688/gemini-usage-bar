import GeminiUsageCore
import SwiftUI

// CONTRACT (owned by the "app-ui" agent): keep the init signature; implement the view tree
// (split into more files under Views/ as needed). See docs/DESIGN.md §5.

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var webSession: WebSessionManager
    let actions: AppActions

    init(store: UsageStore, settings: AppSettings, webSession: WebSessionManager, actions: AppActions) {
        self.store = store
        self.settings = settings
        self.webSession = webSession
        self.actions = actions
    }

    var body: some View {
        Text("Gemini Usage")
            .padding()
            .frame(width: PopoverView.width)
    }

    static let width: CGFloat = 360
}

/// Content of the "Paste cookie" window.
struct CookieEntryView: View {
    /// Returns nil on success or an error message to display.
    let onSave: (String) -> String?
    let onCancel: () -> Void

    var body: some View {
        Text("Paste cookie")
            .padding()
    }
}
