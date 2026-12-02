import Foundation

// CONTRACT (owned by the "core-cookies" agent): keep every public signature in this file
// unchanged; implement the bodies. Split into more files under Sources/GeminiUsageCore/Cookies/
// if useful (ChromiumCookieReader.swift, FirefoxCookieReader.swift, SafariBinaryCookies.swift).
// See docs/DESIGN.md §3.2. Cookie values are secrets: never log or persist them.

public struct BrowserCookie: Sendable, Equatable, Hashable {
    /// As stored by the browser, e.g. ".google.com" or "gemini.google.com".
    public var domain: String
    public var name: String
    public var value: String
    public var path: String
    public var expires: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool
    /// A partitioned (CHIPS) cookie. The Chromium reader keeps only those partitioned under their
    /// own site, and `CookieHeaderBuilder` never sends one in place of an unpartitioned cookie of
    /// the same name.
    var isPartitioned = false

    public init(domain: String, name: String, value: String, path: String = "/", expires: Date? = nil, isSecure: Bool = true, isHTTPOnly: Bool = false) {
        self.domain = domain
        self.name = name
        self.value = value
        self.path = path
        self.expires = expires
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }
}

public enum CookieHeaderBuilder {
    /// Cookie names that carry a signed-in Google session.
    static let googleSessionCookieNames: Set<String> = ["SID", "__Secure-1PSID", "__Secure-3PSID"]

    /// Cookies that apply to `url` (RFC 6265 domain-match + path-match, secure-only over https,
    /// not expired), longest path first, de-duplicated by name (most specific wins),
    /// joined as `name=value; name2=value2`.
    ///
    /// Details: a cookie domain's leading dot is ignored (".google.com" and "google.com" both cover
    /// gemini.google.com; "accounts.google.com" does not), `__Host-` cookies match their exact host
    /// only, the cookie path must be a prefix of the request path on a "/" boundary, and cookies whose
    /// name/value would corrupt the header (control characters, ";") are skipped. Among cookies with
    /// the same name an unpartitioned one beats a partitioned (CHIPS) one whatever their domains and
    /// paths, so partitioned cookies can only add names, never replace a value the unpartitioned
    /// ones supply; otherwise the longest domain wins, then the longest path, then the earliest in
    /// `cookies`. Output order: longest path first, then the order of `cookies`.
    public static func header(for url: URL, from cookies: [BrowserCookie], now: Date = Date()) -> String {
        guard let rawHost = URLComponents(url: url, resolvingAgainstBaseURL: true)?.host, !rawHost.isEmpty else { return "" }
        let host = CookieMatching.canonicalHost(rawHost)
        let scheme = (url.scheme ?? "").lowercased()
        let isSecureChannel = scheme == "https" || scheme == "wss"
        let requestPath = CookieMatching.requestPath(of: url)

        struct Candidate {
            var cookie: BrowserCookie
            var index: Int
            var domainLength: Int
            var pathLength: Int
        }

        var best: [String: Candidate] = [:]
        for (index, cookie) in cookies.enumerated() {
            guard CookieMatching.isSendable(name: cookie.name, value: cookie.value) else { continue }
            if let expires = cookie.expires, expires <= now { continue }
            if cookie.isSecure, !isSecureChannel { continue }
            guard let domain = CookieMatching.domainMatch(cookieDomain: cookie.domain, cookieName: cookie.name, host: host) else { continue }
            let path = CookieMatching.effectivePath(cookie.path)
            guard CookieMatching.pathMatches(cookiePath: path, requestPath: requestPath) else { continue }

            let candidate = Candidate(cookie: cookie, index: index, domainLength: domain.utf8.count, pathLength: path.utf8.count)
            if let current = best[cookie.name] {
                let wins: Bool
                if cookie.isPartitioned != current.cookie.isPartitioned {
                    wins = !cookie.isPartitioned
                } else {
                    wins = candidate.domainLength > current.domainLength
                        || (candidate.domainLength == current.domainLength && candidate.pathLength > current.pathLength)
                }
                if wins { best[cookie.name] = candidate }
            } else {
                best[cookie.name] = candidate
            }
        }

        return best.values
            .sorted { $0.pathLength != $1.pathLength ? $0.pathLength > $1.pathLength : $0.index < $1.index }
            .map { "\($0.cookie.name)=\($0.cookie.value)" }
            .joined(separator: "; ")
    }

    /// Accepts what users paste: a raw header value, `Cookie: …`, a curl `-H 'Cookie: …'` line or
    /// a whole "Copy as cURL" command. Returns the bare `a=b; c=d` value (whitespace/newlines removed),
    /// or "" if nothing cookie-like was found.
    ///
    /// Also accepts `-b/--cookie '…'` and `--header "cookie: …"` curl forms (bash/zsh quoting incl.
    /// `$'…'` and backslash-newline continuations) and a pasted request-header block containing a
    /// `Cookie:` line. Pairs without "=" are dropped; pairs are re-joined with "; ".
    public static func normalizePastedHeader(_ raw: String) -> String {
        CookieText.normalize(raw)
    }

    /// True when the header contains a Google session (`SID`, `__Secure-1PSID` or `__Secure-3PSID`).
    public static func looksLikeGoogleSession(_ header: String) -> Bool {
        CookieText.pairs(in: normalizePastedHeader(header)).contains { pair in
            googleSessionCookieNames.contains(pair.name) && !CookieText.stripQuotes(pair.value).isEmpty
        }
    }

    /// Cookie names only (for diagnostics) — never values.
    public static func cookieNames(in header: String) -> [String] {
        CookieText.pairs(in: normalizePastedHeader(header)).map(\.name)
    }
}

public enum BrowserKind: String, Codable, CaseIterable, Sendable {
    case chrome, arc, brave, edge, chromium, vivaldi, opera, firefox, safari

    public var displayName: String {
        switch self {
        case .chrome: return "Google Chrome"
        case .arc: return "Arc"
        case .brave: return "Brave"
        case .edge: return "Microsoft Edge"
        case .chromium: return "Chromium"
        case .vivaldi: return "Vivaldi"
        case .opera: return "Opera"
        case .firefox: return "Firefox"
        case .safari: return "Safari"
        }
    }

    /// User-Agent to send with cookies imported from this browser.
    public var userAgent: String {
        switch self {
        case .firefox:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:145.0) Gecko/20100101 Firefox/145.0"
        case .safari:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        default:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36"
        }
    }
}

public struct BrowserProfile: Codable, Hashable, Sendable, Identifiable {
    public var browser: BrowserKind
    /// Chromium: profile directory name ("Default", "Profile 1"). Firefox: profile folder path
    /// relative to the Profiles dir. Safari: "default".
    public var profileID: String
    /// e.g. "Google Chrome — Kevin (Default)".
    public var displayName: String

    public init(browser: BrowserKind, profileID: String, displayName: String) {
        self.browser = browser
        self.profileID = profileID
        self.displayName = displayName
    }

    public var id: String { "\(browser.rawValue):\(profileID)" }
}

/// Thread-safe (all stored state is immutable; the Chromium key cache is lock-protected).
public final class BrowserCookieImporter: @unchecked Sendable {
    private let home: URL
    /// Parent of the private 0700 folders that hold short-lived database copies.
    private let temporaryRoot: URL
    private let keys: ChromiumKeyStore

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = homeDirectory
        self.temporaryRoot = FileManager.default.temporaryDirectory
        self.keys = ChromiumKeyStore.shared
    }

    /// Test seam: `safeStoragePassword` replaces the Keychain lookup of "<Browser> Safe Storage"
    /// (its `UsageError`s propagate unchanged) and `temporaryDirectory` replaces the system temp
    /// folder as parent of the private database copies. Keys derived here are cached per instance.
    @_spi(Testing)
    public init(
        homeDirectory: URL,
        temporaryDirectory: URL? = nil,
        safeStoragePassword: @escaping @Sendable (BrowserKind) throws -> String
    ) {
        self.home = homeDirectory
        self.temporaryRoot = temporaryDirectory ?? FileManager.default.temporaryDirectory
        self.keys = ChromiumKeyStore { browser in Data(try safeStoragePassword(browser.kind).utf8) }
    }

    /// Installed browser profiles that have a cookie store on disk. Never prompts.
    ///
    /// Uses only the filesystem plus `Local State` (Chromium) and `profiles.ini` (Firefox). Safari is
    /// listed when its cookie file exists or is present but protected (needs Full Disk Access).
    /// Order: Chrome, Arc, Brave, Edge, Chromium, Vivaldi, Opera, Firefox, Safari.
    public func availableProfiles() -> [BrowserProfile] {
        var profiles: [BrowserProfile] = []
        for browser in ChromiumBrowser.all {
            profiles += ChromiumProfiles.discover(browser, home: home)
        }
        profiles += FirefoxCookieReader.availableProfiles(home: home)
        if SafariBinaryCookies.hasCookieStore(home: home) {
            profiles.append(BrowserProfile(browser: .safari, profileID: "default", displayName: BrowserKind.safari.displayName))
        }
        return profiles
    }

    /// Reads cookies whose domain ends with one of `domainSuffixes` (e.g. ["google.com"]).
    /// Chromium-family: may trigger a one-time macOS Keychain prompt for "<Browser> Safe Storage".
    /// Safari: requires Full Disk Access (throws `UsageError.permissionDenied`).
    /// Blocking — call off the main thread.
    ///
    /// Databases are read from a private copy that is deleted before returning. Expired cookies are
    /// returned as stored (`CookieHeaderBuilder` drops them). Of the partitioned (CHIPS) cookies,
    /// Chromium-family browsers contribute those partitioned under their own site, which go out
    /// with a top-level request like unpartitioned ones; Firefox contributes none. Errors never
    /// contain cookie values.
    public func cookies(for profile: BrowserProfile, domainSuffixes: [String]) throws -> [BrowserCookie] {
        let filter = CookieDomainFilter(domainSuffixes)
        guard !filter.isEmpty else { return [] }
        switch profile.browser {
        case .safari:
            return try SafariBinaryCookies.cookies(home: home, filter: filter)
        case .firefox:
            return try retryingSQLiteErrors(browserName: BrowserKind.firefox.displayName) {
                try FirefoxCookieReader.cookies(home: home, profileID: profile.profileID, filter: filter, temporaryRoot: temporaryRoot)
            }
        default:
            guard let browser = ChromiumBrowser.lookup(profile.browser) else {
                throw UsageError.other("\(profile.browser.displayName) cookies are not supported.")
            }
            let reader = ChromiumCookieReader(browser: browser, keys: keys)
            return try retryingSQLiteErrors(browserName: browser.kind.displayName) {
                try reader.cookies(home: home, profileID: profile.profileID, filter: filter, temporaryRoot: temporaryRoot)
            }
        }
    }

    /// Test seam: the error reported when reading "<Browser> Safe Storage" fails with `status`
    /// (nil for browsers that don't use the Keychain).
    @_spi(Testing)
    public static func safeStorageError(status: OSStatus, browser: BrowserKind) -> UsageError? {
        ChromiumBrowser.lookup(browser).map { ChromiumSafeStorage.keychainError(status: status, browser: $0) }
    }

    /// A copy taken while the browser was writing can be inconsistent; one fresh copy usually fixes it.
    private func retryingSQLiteErrors<T>(browserName: String, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch is SQLiteError {
            do {
                return try body()
            } catch let error as SQLiteError {
                throw UsageError.other("Couldn't read \(browserName) cookies (\(error)). Try again in a moment.")
            }
        }
    }
}
