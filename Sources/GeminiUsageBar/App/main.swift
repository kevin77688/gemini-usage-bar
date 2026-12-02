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
    // NSApplication.delegate is weak: keep the delegate alive for as long as the app runs
    // (an optimised build may otherwise release it right after the assignment).
    withExtendedLifetime(delegate) {
        app.run()
    }
}
