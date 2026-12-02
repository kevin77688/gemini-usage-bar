import Foundation

// CONTRACT (owned by the "core-gemini" agent): keep every public signature in this file
// unchanged; implement the bodies. See docs/DESIGN.md §3.1.

/// Credentials for gemini.google.com requests. The cookie header is a secret:
/// never log it, never persist it from here.
public struct GeminiCredentials: Sendable {
    public var cookieHeader: String
    public var userAgent: String
    /// Google multi-login index (`/u/<n>/`). 0 = first signed-in account.
    public var accountIndex: Int

    public init(cookieHeader: String, userAgent: String, accountIndex: Int = 0) {
        self.cookieHeader = cookieHeader
        self.userAgent = userAgent
        self.accountIndex = accountIndex
    }
}

/// A persisted GraphQL query the Gemini web client uses for the usage page.
public struct GeminiQuery: Codable, Equatable, Hashable, Sendable {
    public var signature: String
    /// JSON object string sent as the `variables` query parameter.
    public var variablesJSON: String
    public var path: GeminiFetchPath

    public init(signature: String, variablesJSON: String, path: GeminiFetchPath) {
        self.signature = signature
        self.variablesJSON = variablesJSON
        self.path = path
    }

    /// Query used by the live web client (build boq_gemini-web-uiserver_20261201.10).
    public static let current = GeminiQuery(
        signature: "2/kQMkcXOADdujzEdpmM+sSd9GyTeqxydhOIheQmmrcaQ=",
        variablesJSON: #"{"includeUsageLimits":true,"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER","GEMINI_USAGE_SETTINGS_AI_CREDITS_UPSELL_CARD","GEMINI_USAGE_SETTINGS_UPGRADE_AND_CREDITS_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[{"recommendationSurface":{"rpOnramp":"GEMINI_CHAT_USAGE_LIMITS_UPSELL","version":"1"},"maxRecommendationCount":1}]}}"#,
        path: .graphQL
    )

    /// Older UsagePageQuery signature (also used by CodexBar). Kept as a fallback.
    public static let legacy = GeminiQuery(
        signature: "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g=",
        variablesJSON: #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}"#,
        path: .graphQLLegacy
    )

    public static let defaults: [GeminiQuery] = [.current, .legacy]
}

public final class GeminiWebClient: @unchecked Sendable {
    public static let origin = URL(string: "https://gemini.google.com")!

    private let session: URLSession
    private let queries: [GeminiQuery]

    /// - Parameters:
    ///   - session: defaults to an ephemeral session with `httpShouldSetCookies = false`
    ///     (cookies are passed explicitly via the Cookie header).
    ///   - queries: tried in order; a 404 (retired signature) or schema drift moves to the next.
    public init(session: URLSession? = nil, queries: [GeminiQuery] = GeminiQuery.defaults) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 20
            self.session = URLSession(configuration: config)
        }
        self.queries = queries
    }

    /// `https://gemini.google.com/u/<n>/usage`
    public static func usageURL(accountIndex: Int) -> URL {
        URL(string: "https://gemini.google.com/u/\(max(0, accountIndex))/usage")!
    }

    /// `https://gemini.google.com/u/<n>/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery?query_signature=…&variables=…`
    public static func graphQLURL(accountIndex: Int, query: GeminiQuery) -> URL {
        // TODO(core-gemini): percent-encode signature and variables strictly (`+`, `/`, `=` must be encoded).
        URL(string: "https://gemini.google.com/u/\(max(0, accountIndex))/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery")!
    }

    /// Fetch chain: each GraphQL query in order, then the HTML preload fallback.
    /// Throws `UsageError` (`.signedOut`, `.rateLimited`, `.http`, `.network`, `.schemaChanged`).
    public func fetchUsage(credentials: GeminiCredentials) async throws -> GeminiAppUsage {
        _ = session
        _ = queries
        throw UsageError.other("GeminiWebClient.fetchUsage not implemented")
    }

    /// GET /u/<n>/usage and parse the server-rendered preload block (also yields the account email).
    public func fetchUsageFromHTML(credentials: GeminiCredentials) async throws -> GeminiAppUsage {
        throw UsageError.other("GeminiWebClient.fetchUsageFromHTML not implemented")
    }
}
