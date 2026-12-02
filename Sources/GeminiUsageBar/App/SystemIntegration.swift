import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement
import SwiftUI

// CONTRACT (owned by the "app-shell" agent): keep signatures; implement.

/// Global ⌥⌘G hotkey via Carbon RegisterEventHotKey (no Accessibility permission needed).
final class HotKeyManager {
    private let handler: () -> Void

    /// Four-char code 'GUBR' identifying this app's hot keys.
    static let signature: OSType = 0x4755_4252
    private static var nextID: UInt32 = 1

    /// ⌥⌘G
    static let keyCode = UInt32(kVK_ANSI_G)
    static let modifiers = UInt32(cmdKey | optionKey)
    static let displayString = "⌥⌘G"

    private let hotKeyID: UInt32
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(handler: @escaping () -> Void) {
        self.handler = handler
        hotKeyID = Self.nextID
        Self.nextID &+= 1
    }

    deinit {
        unregister()
    }

    var isRegistered: Bool { hotKeyRef != nil }

    func register() {
        guard hotKeyRef == nil else { return }

        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let userData = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var pressed = EventHotKeyID()
                let error = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &pressed
                )
                guard error == noErr else { return error }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                guard pressed.signature == HotKeyManager.signature, pressed.id == manager.hotKeyID else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async { manager.handler() }
                return noErr
            }, 1, &eventType, userData, &eventHandlerRef)
            guard status == noErr else {
                NSLog("GeminiUsageBar: could not install the hot key handler (OSStatus %d)", status)
                eventHandlerRef = nil
                return
            }
        }

        let id = EventHotKeyID(signature: Self.signature, id: hotKeyID)
        let status = RegisterEventHotKey(Self.keyCode, Self.modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr {
            // Most likely another app already owns ⌥⌘G.
            NSLog("GeminiUsageBar: could not register %@ (OSStatus %d)", Self.displayString, status)
            hotKeyRef = nil
            unregister()
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }
}

/// "Open at Login" via SMAppService.mainApp.
@MainActor
enum LoginItemManager {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// True when registered but waiting for the user to allow it in System Settings → Login Items.
    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled {
                try service.register()
            }
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
    }
}

/// Small window hosting CookieEntryView (TextEditor needs a key window for ⌘V).
@MainActor
final class CookieEntryWindowController: NSObject {
    static let contentSize = NSSize(width: 520, height: 420)

    private let onSave: (String) -> String?
    private var window: NSWindow?

    /// `onSave` receives the raw pasted text; return nil on success or an error message to show.
    init(onSave: @escaping (String) -> String?) {
        self.onSave = onSave
        super.init()
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        let window = self.window ?? makeWindow()
        if self.window == nil {
            self.window = window
            window.center()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let view = CookieEntryView(
            onSave: { [weak self] raw in
                guard let self else { return nil }
                let message = self.onSave(raw)
                if message == nil {
                    // Let the button action finish before tearing the window down.
                    DispatchQueue.main.async { [weak self] in self?.close() }
                }
                return message
            },
            onCancel: { [weak self] in
                self?.close()
            }
        )
        let hosting = NSHostingController(rootView: view)
        // Keep the window at 520×420 unless the content needs more room.
        hosting.sizingOptions = [.minSize]

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Paste Google Cookie"
        window.contentViewController = hosting
        window.setContentSize(Self.contentSize)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self
        return window
    }
}

extension CookieEntryWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        // Drop the window (and the pasted text held by its view) once it has closed;
        // the next show() builds a fresh one.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            self.window?.contentViewController = nil
            self.window = nil
        }
    }
}
