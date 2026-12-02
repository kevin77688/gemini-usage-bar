import AppKit

// CONTRACT (owned by the "app-shell" agent). Entry point: debug CLI flags are handled first
// (see CommandLineInterface), otherwise the menu bar app starts.

MainActor.assumeIsolated {
    if let exitCode = CommandLineInterface.runIfRequested(arguments: CommandLine.arguments) {
        exit(exitCode)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
