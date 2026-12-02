import AppKit
import Foundation

// CONTRACT (owned by the "app-shell" agent): keep signatures; implement.

/// Global ⌥⌘G hotkey via Carbon RegisterEventHotKey (no Accessibility permission needed).
final class HotKeyManager {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    func register() {
        _ = handler
    }

    func unregister() {}
}

/// "Open at Login" via SMAppService.mainApp.
@MainActor
enum LoginItemManager {
    static var isEnabled: Bool { false }

    static func setEnabled(_ enabled: Bool) throws {}
}

/// Small window hosting CookieEntryView (TextEditor needs a key window for ⌘V).
@MainActor
final class CookieEntryWindowController: NSObject {
    /// `onSave` receives the raw pasted text; return nil on success or an error message to show.
    init(onSave: @escaping (String) -> String?) {
        super.init()
    }

    func show() {}

    func close() {}
}
