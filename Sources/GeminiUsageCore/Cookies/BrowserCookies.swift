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
    /// Cookies that apply to `url` (RFC 6265 domain-match + path-match, secure-only over https,
    /// not expired), longest path first, de-duplicated by name (most specific wins),
    /// joined as `name=value; name2=value2`.
    public static func header(for url: URL, from cookies: [BrowserCookie], now: Date = Date()) -> String {
        ""
    }

    /// Accepts what users paste: a raw header value, `Cookie: …`, a curl `-H 'Cookie: …'` line or
    /// a whole "Copy as cURL" command. Returns the bare `a=b; c=d` value (whitespace/newlines removed),
    /// or "" if nothing cookie-like was found.
    public static func normalizePastedHeader(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the header contains a Google session (`SID`, `__Secure-1PSID` or `__Secure-3PSID`).
    public static func looksLikeGoogleSession(_ header: String) -> Bool {
        false
    }

    /// Cookie names only (for diagnostics) — never values.
    public static func cookieNames(in header: String) -> [String] {
        []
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

public final class BrowserCookieImporter: @unchecked Sendable {
    private let home: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = homeDirectory
    }

    /// Installed browser profiles that have a cookie store on disk. Never prompts.
    public func availableProfiles() -> [BrowserProfile] {
        _ = home
        return []
    }

    /// Reads cookies whose domain ends with one of `domainSuffixes` (e.g. ["google.com"]).
    /// Chromium-family: may trigger a one-time macOS Keychain prompt for "<Browser> Safe Storage".
    /// Safari: requires Full Disk Access (throws `UsageError.permissionDenied`).
    /// Blocking — call off the main thread.
    public func cookies(for profile: BrowserProfile, domainSuffixes: [String]) throws -> [BrowserCookie] {
        throw UsageError.other("BrowserCookieImporter.cookies not implemented")
    }
}
