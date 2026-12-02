import Foundation

// CONTRACT (owned by the "core-gemini" agent): keep every public signature in this file
// unchanged; implement the bodies. See docs/DESIGN.md §3.1 and the fixtures in
// Sources/GeminiUsageChecks/Fixtures/GeminiFixtures.swift.

public enum GeminiUsageParser {
    /// Removes Google's XSSI guard prefix `)]}'` (and following whitespace) if present.
    public static func stripXSSIPrefix(_ text: String) -> String {
        text
    }

    /// Parses an `executeQuery` response body (a JSON array of GraphQL results, possibly with
    /// `__defer__` chunks). Throws:
    /// - `UsageError.signedOut` when `getUsageInfo` is null and the errors are auth/permission (code 7/16),
    ///   or `viewer` is null;
    /// - `UsageError.schemaChanged` when the body is not the expected shape (HTML, 404 page, missing viewer).
    public static func parseGraphQL(_ data: Data, path: GeminiFetchPath, now: Date) throws -> GeminiAppUsage {
        throw UsageError.other("GeminiUsageParser.parseGraphQL not implemented")
    }

    /// Parses the `<script type="application/json" data-bg3-relay-preload>` block embedded in the
    /// /usage HTML: `{"events":[{"id":"usage:0","kind":"chunk","chunk":"<GraphQL JSON string>"}]}`.
    /// Also fills `accountEmail` from `WIZ_global_data.oPEP7c` when present.
    public static func parseUsagePageHTML(_ html: String, now: Date) throws -> GeminiAppUsage {
        throw UsageError.other("GeminiUsageParser.parseUsagePageHTML not implemented")
    }

    /// `"oPEP7c":"<email>"` from WIZ_global_data, if present.
    public static func extractAccountEmail(fromHTML html: String) -> String? {
        nil
    }

    /// True when an HTML body is a Google sign-in / account chooser page rather than Gemini.
    public static func looksLikeSignInPage(_ html: String) -> Bool {
        false
    }
}
