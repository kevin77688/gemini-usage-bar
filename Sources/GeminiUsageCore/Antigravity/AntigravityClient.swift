import Foundation

// CONTRACT (owned by the "core-logic" agent): keep every public signature unchanged; implement
// the bodies. See docs/DESIGN.md §3.3 and Sources/GeminiUsageChecks/Fixtures/AntigravityFixtures.swift.

public enum AntigravityParser {
    /// Parses `agy -p /usage --output-format json` stdout:
    /// `{"status":"SUCCESS","command":{"name":"usage","data":{"description":…,"groups":[{"name":…,
    ///   "description":"Models within this group: A, B","buckets":[{"id":"gemini-weekly","name":…,
    ///   "window":"weekly","remaining_fraction":1,"reset_time":"2026-12-09T08:18:31Z"}, …]}]}}, "response":"<tsv>"}`
    /// Falls back to the tab-separated `response` text when `command.data` is missing.
    /// `reset_time` "1970-01-01T00:00:00Z" means "window not started" -> `resetsAt = nil`.
    public static func parse(_ data: Data, now: Date) throws -> AntigravityUsage {
        throw UsageError.other("AntigravityParser.parse not implemented")
    }
}

public final class AntigravityClient: @unchecked Sendable {
    private let customPath: String?

    /// - Parameter customPath: user override; nil/empty = auto-detect.
    public init(customPath: String? = nil) {
        self.customPath = customPath
    }

    /// Search order: customPath, $ANTIGRAVITY_CLI_PATH, ~/.gemini/bin/agy, ~/.local/bin/agy,
    /// /opt/homebrew/bin/agy, /usr/local/bin/agy, then Gemini.app/Antigravity.app bundled helpers.
    public static func locateBinary(customPath: String?) -> URL? {
        nil
    }

    /// Runs `agy -p /usage --output-format json` (env AGY_CLI_DISABLE_AUTO_UPDATE=true,
    /// cwd = a private app-support dir, stdin closed), kills it after `timeout`.
    /// Throws `UsageError.toolMissing` / `.toolFailed` / `.signedOut` (when agy reports not logged in).
    public func fetchUsage(timeout: TimeInterval = 45) async throws -> AntigravityUsage {
        _ = customPath
        throw UsageError.other("AntigravityClient.fetchUsage not implemented")
    }
}
