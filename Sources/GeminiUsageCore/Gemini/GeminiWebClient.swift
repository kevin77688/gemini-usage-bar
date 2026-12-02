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
    ///     (cookies are passed explicitly via the Cookie header), a 20 s idle timeout and a 60 s
    ///     limit per request.
    ///   - queries: tried in order; a 404 (retired signature) or schema drift moves to the next.
    public init(session: URLSession? = nil, queries: [GeminiQuery] = GeminiQuery.defaults) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            // Idle timeout: restarts whenever bytes arrive.
            config.timeoutIntervalForRequest = 20
            // Whole-request limit, so a response that keeps trickling in cannot hold a refresh (and
            // the Refresh button) indefinitely; 60 s still lets the ≈950 KB /usage page load on a
            // slow link. Surfaces as URLError.timedOut → `.network`.
            config.timeoutIntervalForResource = 60
            self.session = URLSession(configuration: config)
        }
        self.queries = queries
    }

    /// The configuration of the session requests go through (a copy; e.g. to inspect timeouts).
    public var sessionConfiguration: URLSessionConfiguration {
        session.configuration
    }

    /// `https://gemini.google.com/u/<n>/usage`
    public static func usageURL(accountIndex: Int) -> URL {
        URL(string: "https://gemini.google.com/u/\(max(0, accountIndex))/usage")!
    }

    /// `https://gemini.google.com/u/<n>/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery?query_signature=…&variables=…`
    public static func graphQLURL(accountIndex: Int, query: GeminiQuery) -> URL {
        let base = "https://gemini.google.com/u/\(max(0, accountIndex))/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
        let queryString = "query_signature=\(strictlyEncoded(query.signature))&variables=\(strictlyEncoded(query.variablesJSON))"
        return URL(string: base + "?" + queryString)!
    }

    /// Fetch chain: each GraphQL query in order, then the HTML preload fallback.
    /// Throws `UsageError` (`.signedOut`, `.rateLimited`, `.http`, `.network`, `.schemaChanged`).
    public func fetchUsage(credentials: GeminiCredentials) async throws -> GeminiAppUsage {
        try Self.requireCookie(credentials)
        for query in queries {
            let url = Self.graphQLURL(accountIndex: credentials.accountIndex, query: query)
            let response = try await send(url: url, accept: Self.jsonAccept, credentials: credentials)
            if let usage = try Self.interpretGraphQL(response, query: query, now: Date()) {
                return usage
            }
            // nil: retired signature / schema drift -> next query
        }
        return try await fetchUsageFromHTML(credentials: credentials)
    }

    /// GET /u/<n>/usage and parse the server-rendered preload block (also yields the account email).
    public func fetchUsageFromHTML(credentials: GeminiCredentials) async throws -> GeminiAppUsage {
        try Self.requireCookie(credentials)
        let url = Self.usageURL(accountIndex: credentials.accountIndex)
        let response = try await send(url: url, accept: Self.htmlAccept, credentials: credentials)
        if let blocked = response.blockedRedirect { throw blocked }
        switch response.status {
        case 200..<300:
            let html = String(decoding: response.body, as: UTF8.self)
            return try GeminiUsageParser.parseUsagePageHTML(html, now: Date())
        case 300..<400:
            throw Self.redirectError(response)
        case 401, 403:
            throw UsageError.signedOut(GeminiUsageParser.signedOutMessage)
        case 404, 410:
            throw UsageError.schemaChanged("usage page not found (HTTP \(response.status))")
        case 429:
            throw UsageError.rateLimited
        default:
            throw UsageError.http(response.status)
        }
    }
}

// MARK: - Internals

extension GeminiWebClient {
    static let geminiHost = "gemini.google.com"
    static let jsonAccept = "application/json"
    static let htmlAccept = "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8"
    static let acceptLanguage = "en-US,en;q=0.9"
    static let referer = "https://gemini.google.com/"
    /// Used only when the caller has no browser user agent to pass on.
    static let fallbackUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// RFC 3986 unreserved characters; everything else (`+ / = { } " : ,` …) is percent-encoded.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func strictlyEncoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func isGeminiURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == geminiHost
    }

    /// Header values must be single-line; also keeps a pasted multi-line cookie usable.
    static func headerValue(_ raw: String) -> String {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func requireCookie(_ credentials: GeminiCredentials) throws {
        if headerValue(credentials.cookieHeader).isEmpty {
            throw UsageError.signedOut(GeminiUsageParser.signedOutMessage)
        }
    }

    static func makeRequest(url: URL, accept: String, credentials: GeminiCredentials) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let userAgent = headerValue(credentials.userAgent)
        request.setValue(headerValue(credentials.cookieHeader), forHTTPHeaderField: "Cookie")
        request.setValue(userAgent.isEmpty ? fallbackUserAgent : userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        return request
    }

    struct HTTPResult {
        var status: Int
        var contentType: String?
        var location: String?
        var body: Data
        /// Set when the redirect guard refused to follow a redirect.
        var blockedRedirect: UsageError?
    }

    /// One GET. Transport failures become `.network`; a refused redirect is reported in the result.
    private func send(url: URL, accept: String, credentials: GeminiCredentials) async throws -> HTTPResult {
        let request = Self.makeRequest(url: url, accept: accept, credentials: credentials)
        let redirectGuard = GeminiRedirectGuard(accountIndex: credentials.accountIndex)
        do {
            let (data, response) = try await session.data(for: request, delegate: redirectGuard)
            guard let http = response as? HTTPURLResponse else {
                throw UsageError.network("Unexpected non-HTTP response.")
            }
            return HTTPResult(
                status: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                location: http.value(forHTTPHeaderField: "Location"),
                body: data,
                blockedRedirect: redirectGuard.blockedRedirect
            )
        } catch let error as UsageError {
            throw error
        } catch let error as URLError {
            if let blocked = redirectGuard.blockedRedirect { throw blocked }
            if error.code == .cancelled, Task.isCancelled { throw CancellationError() }
            // URLError descriptions never include request headers (no cookie values).
            throw UsageError.network(error.localizedDescription)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw UsageError.network(error.localizedDescription)
        }
    }

    /// Classifies a GraphQL response per DESIGN §1.1. Returns usage, `nil` for "try the next
    /// query" (404 / drift), or throws a terminal error.
    private static func interpretGraphQL(_ response: HTTPResult, query: GeminiQuery, now: Date) throws -> GeminiAppUsage? {
        if let blocked = response.blockedRedirect { throw blocked }
        switch response.status {
        case 200..<300:
            if looksLikeHTML(response) {
                let html = String(decoding: response.body, as: UTF8.self)
                if GeminiUsageParser.looksLikeSignInPage(html) {
                    throw UsageError.signedOut(GeminiUsageParser.signedOutMessage)
                }
                return nil
            }
            do {
                return try GeminiUsageParser.parseGraphQL(response.body, path: query.path, now: now)
            } catch UsageError.schemaChanged {
                return nil
            }
        case 300..<400:
            throw redirectError(response)
        case 400, 404, 410:
            return nil
        case 401, 403:
            throw UsageError.signedOut(GeminiUsageParser.signedOutMessage)
        case 429:
            throw UsageError.rateLimited
        default:
            throw UsageError.http(response.status)
        }
    }

    /// A redirect that reached us unfollowed: off-site (sign-in) means the cookies were rejected.
    private static func redirectError(_ response: HTTPResult) -> UsageError {
        if let location = response.location,
           let target = URL(string: location, relativeTo: origin)?.absoluteURL,
           !isGeminiURL(target) {
            return .signedOut(GeminiUsageParser.signedOutMessage)
        }
        return .http(response.status)
    }

    /// Sniffs the body first (JSON / XSSI-guarded JSON vs markup), then falls back to Content-Type.
    private static func looksLikeHTML(_ response: HTTPResult) -> Bool {
        let head = response.body.prefix(64).drop { byte in
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0xEF || byte == 0xBB || byte == 0xBF
        }
        switch head.first {
        case UInt8(ascii: "<"):
            return true
        case UInt8(ascii: "["), UInt8(ascii: "{"), UInt8(ascii: ")"):
            return false
        default:
            return response.contentType?.lowercased().contains("text/html") == true
        }
    }
}

/// Task delegate that only follows redirects that stay on https://gemini.google.com for the same
/// `/u/<n>/` account. Anything else (accounts.google.com sign-in, consent pages, another account
/// index) is refused, so the 3xx response is delivered and the client reports `.signedOut`.
final class GeminiRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let accountIndex: Int
    private let lock = NSLock()
    private var blocked: UsageError?

    init(accountIndex: Int) {
        self.accountIndex = max(0, accountIndex)
    }

    var blockedRedirect: UsageError? {
        lock.withLock { blocked }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let target = request.url, GeminiWebClient.isGeminiURL(target) else {
            block(.signedOut(GeminiUsageParser.signedOutMessage))
            completionHandler(nil)
            return
        }
        guard GeminiWebClient.accountIndex(in: target) == accountIndex else {
            block(.signedOut("Google account \(accountIndex) is not signed in to Gemini — sign in again or choose another account."))
            completionHandler(nil)
            return
        }
        // Same site and account: follow, keeping our explicit headers (Cookie, User-Agent, …).
        var followed = request
        for (name, value) in task.originalRequest?.allHTTPHeaderFields ?? [:]
        where followed.value(forHTTPHeaderField: name) == nil {
            followed.setValue(value, forHTTPHeaderField: name)
        }
        followed.httpShouldHandleCookies = false
        completionHandler(followed)
    }

    private func block(_ error: UsageError) {
        lock.withLock {
            if blocked == nil { blocked = error }
        }
    }
}
