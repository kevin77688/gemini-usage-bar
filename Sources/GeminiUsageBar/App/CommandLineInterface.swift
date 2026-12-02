import AppKit
import Foundation
import GeminiUsageCore

// CONTRACT (owned by the "app-shell" agent): implement. See docs/DESIGN.md §4.5.
//   --help
//   --render-preview <out.png> [--dark] [--state data|setup|error|incident]
//   --diagnose [gemini|antigravity|status|all]   (redacted output; never prints cookies)
//   --list-browsers

enum CommandLineInterface {
    /// Returns an exit code when a CLI flag was handled, nil to launch the app normally.
    @MainActor
    static func runIfRequested(arguments: [String]) -> Int32? {
        nil
    }
}
