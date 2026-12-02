import Foundation

/// RFC 6265 matching rules used by `CookieHeaderBuilder`.
enum CookieMatching {
    /// Lower-cased domain without leading dots, a trailing dot or surrounding whitespace.
    static func normalizedDomain(_ raw: String) -> String {
        var domain = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        while domain.hasPrefix(".") { domain = domain.dropFirst() }
        while domain.hasSuffix(".") { domain = domain.dropLast() }
        return String(domain)
    }

    /// The request host in canonical form (lower case, no trailing dot, no IPv6 brackets).
    static func canonicalHost(_ raw: String) -> String {
        var host = raw.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// RFC 6265 §5.1.3 domain-match, with the cookie's leading dot ignored (".google.com" and
    /// "google.com" both cover subdomains). `__Host-` cookies are host-only by definition (RFC 6265bis)
    /// and match their exact host only. Returns the normalized cookie domain on a match.
    static func domainMatch(cookieDomain: String, cookieName: String, host: String) -> String? {
        let domain = normalizedDomain(cookieDomain)
        guard !domain.isEmpty, !host.isEmpty else { return nil }
        if host == domain { return domain }
        if cookieName.hasPrefix("__Host-") || isIPAddress(host) { return nil }
        return host.hasSuffix("." + domain) ? domain : nil
    }

    /// RFC 6265 §5.1.4 path-match on raw bytes: identical, or the cookie path is a prefix that ends
    /// with "/" or is followed by "/" in the request path.
    static func pathMatches(cookiePath: String, requestPath: String) -> Bool {
        let cookieBytes = Array(cookiePath.utf8)
        let requestBytes = Array(requestPath.utf8)
        if cookieBytes == requestBytes { return true }
        guard requestBytes.count > cookieBytes.count, requestBytes.starts(with: cookieBytes) else { return false }
        if cookieBytes.last == UInt8(ascii: "/") { return true }
        return requestBytes[cookieBytes.count] == UInt8(ascii: "/")
    }

    /// Stored cookie path, or "/" when it is empty or malformed.
    static func effectivePath(_ raw: String) -> String {
        raw.hasPrefix("/") ? raw : "/"
    }

    /// The percent-encoded path of `url` ("/" when empty), as RFC 6265 compares it.
    static func requestPath(of url: URL) -> String {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? ""
        return path.hasPrefix("/") ? path : "/"
    }

    static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// True when a name/value pair can be put in a Cookie header without corrupting it.
    static func isSendable(name: String, value: String) -> Bool {
        guard !name.isEmpty else { return false }
        for scalar in name.unicodeScalars where isControl(scalar) || scalar == ";" || scalar == "=" || scalar == " " {
            return false
        }
        for scalar in value.unicodeScalars where isControl(scalar) || scalar == ";" {
            return false
        }
        return true
    }

    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F
    }
}
