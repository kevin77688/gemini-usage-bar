import Foundation
@_spi(Testing) import GeminiUsageCore
import Security

// Owned by the "core-cookies" agent: add fixture-based checks here.
// All cookie values below are fake; browser profiles are synthetic and live in a temp folder.
enum CookieChecks {
    static func run(_ t: CheckRunner) {
        headerBuilding(t)
        pastedHeaders(t)
        sessionDetection(t)
        chromiumImport(t)
        chromiumPartitionedCookies(t)
        firefoxImport(t)
        safariImport(t)
        firefoxFullDiskAccess(t)
        chromiumFullDiskAccess(t)
        profileLookupAndCoding(t)
    }

    static let usageURL = URL(string: "https://gemini.google.com/u/0/usage")!
    static let now = iso("2026-12-02T12:00:00Z")
    static let future = iso("2027-06-01T08:30:00Z")
    static let past = iso("2026-01-01T00:00:00Z")

    // MARK: - CookieHeaderBuilder.header

    static func headerBuilding(_ t: CheckRunner) {
        t.suite("Cookies: header building") {
            let header = { (url: URL, cookies: [BrowserCookie]) in CookieHeaderBuilder.header(for: url, from: cookies, now: now) }

            let mixed = [
                BrowserCookie(domain: ".google.com", name: "SID", value: "sid", expires: future),
                BrowserCookie(domain: "google.com", name: "HSID", value: "hsid", isSecure: false),
                BrowserCookie(domain: "accounts.google.com", name: "LSID", value: "lsid"),
                BrowserCookie(domain: "gemini.google.com", name: "HOSTONLY", value: "h"),
                BrowserCookie(domain: ".example.com", name: "OTHER", value: "x"),
                BrowserCookie(domain: ".google.com", name: "OLD", value: "old", expires: past),
                BrowserCookie(domain: "notgoogle.com", name: "EVIL", value: "e"),
                BrowserCookie(domain: ".ogle.com", name: "SUFFIX", value: "s"),
                BrowserCookie(domain: ".google.com", name: "EDGE", value: "e", expires: now),
                BrowserCookie(domain: ".Google.COM", name: "CASE", value: "c"),
            ]
            t.expectEqual(header(usageURL, mixed), "SID=sid; HSID=hsid; HOSTONLY=h; CASE=c",
                          "leading dot ignored, sibling hosts/other domains/expired excluded")
            t.expectEqual(header(URL(string: "http://gemini.google.com/u/0/usage")!, mixed), "HSID=hsid", "secure cookies need https")
            t.expectEqual(header(URL(string: "https://google.com/")!, mixed), "SID=sid; HSID=hsid; CASE=c", "bare domain matches itself")
            t.expectEqual(header(usageURL, []), "")
            t.expectEqual(header(URL(string: "file:///tmp/cookies")!, mixed), "", "no host, no cookies")

            let paths = [
                BrowserCookie(domain: ".google.com", name: "ROOT", value: "r", path: "/"),
                BrowserCookie(domain: ".google.com", name: "U", value: "u", path: "/u"),
                BrowserCookie(domain: ".google.com", name: "US", value: "us", path: "/us"),
                BrowserCookie(domain: ".google.com", name: "U0", value: "u0", path: "/u/0/"),
                BrowserCookie(domain: ".google.com", name: "EXACT", value: "e", path: "/u/0/usage"),
                BrowserCookie(domain: ".google.com", name: "DEEPER", value: "d", path: "/u/0/usage/x"),
                BrowserCookie(domain: ".google.com", name: "SLASHED", value: "s", path: "/u/0/usage/"),
                BrowserCookie(domain: ".google.com", name: "EMPTY", value: "p", path: ""),
            ]
            t.expectEqual(header(usageURL, paths), "EXACT=e; U0=u0; U=u; ROOT=r; EMPTY=p",
                          "path-match on '/' boundaries, longest path first, then input order")
            t.expectEqual(header(URL(string: "https://gemini.google.com/usage")!, paths), "ROOT=r; EMPTY=p",
                          "'/u' and '/us' are not path prefixes of '/usage'")
            t.expectEqual(header(URL(string: "https://gemini.google.com")!, paths), "ROOT=r; EMPTY=p", "empty URL path is '/'")
            t.expectEqual(header(URL(string: "https://gemini.google.com/u/0/usage/")!, paths),
                          "SLASHED=s; EXACT=e; U0=u0; U=u; ROOT=r; EMPTY=p", "trailing slash kept in the request path")

            let duplicates = [
                BrowserCookie(domain: ".google.com", name: "NID", value: "broad"),
                BrowserCookie(domain: "gemini.google.com", name: "NID", value: "host"),
                BrowserCookie(domain: ".google.com", name: "PREF", value: "root", path: "/"),
                BrowserCookie(domain: ".google.com", name: "PREF", value: "deep", path: "/u/0"),
                BrowserCookie(domain: ".google.com", name: "TIE", value: "first"),
                BrowserCookie(domain: "google.com", name: "TIE", value: "second"),
            ]
            t.expectEqual(header(usageURL, duplicates), "PREF=deep; NID=host; TIE=first",
                          "dedupe: longest domain, then longest path, then earliest")

            let special = [
                BrowserCookie(domain: "google.com", name: "__Host-A", value: "a"),
                BrowserCookie(domain: "gemini.google.com", name: "__Host-B", value: "b"),
                BrowserCookie(domain: ".google.com", name: "SEMI", value: "a;b"),
                BrowserCookie(domain: ".google.com", name: "NEWLINE", value: "a\r\nX-Injected: 1"),
                BrowserCookie(domain: ".google.com", name: "BAD=NAME", value: "v"),
                BrowserCookie(domain: ".google.com", name: "", value: "nameless"),
                BrowserCookie(domain: "", name: "NODOMAIN", value: "v"),
                BrowserCookie(domain: ".google.com", name: "QUOTED", value: "\"q\""),
            ]
            t.expectEqual(header(usageURL, special), "__Host-B=b; QUOTED=\"q\"",
                          "__Host- cookies are host-only; header-breaking pairs skipped")

            let ip = [
                BrowserCookie(domain: "0.0.1", name: "PARTIAL", value: "p", isSecure: false),
                BrowserCookie(domain: "127.0.0.1", name: "EXACTIP", value: "e", isSecure: false),
            ]
            t.expectEqual(header(URL(string: "http://127.0.0.1:8080/")!, ip), "EXACTIP=e", "IP hosts match exactly only")
        }
    }

    // MARK: - normalizePastedHeader

    static func pastedHeaders(_ t: CheckRunner) {
        t.suite("Cookies: pasted headers") {
            let normalize = CookieHeaderBuilder.normalizePastedHeader

            t.expectEqual(normalize("SID=fake-sid;HSID=fake-hsid;   SSID=fake-ssid"), "SID=fake-sid; HSID=fake-hsid; SSID=fake-ssid")
            t.expectEqual(normalize("Cookie: SID=fake-sid; NID=fake-nid"), "SID=fake-sid; NID=fake-nid")
            t.expectEqual(normalize("cookie:SID=fake-sid"), "SID=fake-sid")
            t.expectEqual(normalize("COOKIE:   SID=fake-sid ;  NID=n  "), "SID=fake-sid; NID=n")
            t.expectEqual(normalize("'SID=fake-sid; NID=fake-nid'"), "SID=fake-sid; NID=fake-nid", "single-quoted")
            t.expectEqual(normalize("\"Cookie: SID=fake-sid\""), "SID=fake-sid", "double-quoted with prefix")
            t.expectEqual(normalize("  SID=fake-sid;\n\tHSID=fake-hsid;\r\n NID=fake-nid\n"), "SID=fake-sid; HSID=fake-hsid; NID=fake-nid",
                          "newlines and tabs removed")
            t.expectEqual(normalize("SID=fake-sid; garbage; =novalue; HSID=fake-hsid;"), "SID=fake-sid; HSID=fake-hsid",
                          "pairs without '=' or a name dropped")
            t.expectEqual(normalize("SIDCC=fake-sidcc==; NID=525=fake-nid"), "SIDCC=fake-sidcc==; NID=525=fake-nid",
                          "'=' inside values kept")
            t.expectEqual(normalize(""), "")
            t.expectEqual(normalize("   \n "), "")
            t.expectEqual(normalize("hello there"), "", "nothing cookie-like")
            t.expectEqual(normalize("my cookie is SID=abc"), "", "prose is not a cookie name")

            // Firefox 145 "Copy as cURL" (one line, -H 'Cookie: …').
            let firefoxCurl = """
            curl 'https://gemini.google.com/u/0/usage' --compressed -H 'User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:145.0) Gecko/20100101 Firefox/145.0' -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' -H 'Accept-Language: en-US,en;q=0.5' -H 'Accept-Encoding: gzip, deflate, br, zstd' -H 'Connection: keep-alive' -H 'Cookie: SID=fake-sid; __Secure-1PSID=fake-1psid; __Secure-3PSID=fake-3psid; HSID=fake-hsid; SSID=fake-ssid; APISID=fake-apisid/abc; SAPISID=fake-sapisid/def; NID=525=fake-nid-value; __Secure-1PSIDTS=sidts-fake; SIDCC=fake-sidcc==' -H 'Upgrade-Insecure-Requests: 1' -H 'Sec-Fetch-Dest: document' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Site: none' -H 'Sec-Fetch-User: ?1' -H 'Priority: u=0, i' -H 'TE: trailers'
            """
            t.expectEqual(
                normalize(firefoxCurl),
                "SID=fake-sid; __Secure-1PSID=fake-1psid; __Secure-3PSID=fake-3psid; HSID=fake-hsid; SSID=fake-ssid; APISID=fake-apisid/abc; SAPISID=fake-sapisid/def; NID=525=fake-nid-value; __Secure-1PSIDTS=sidts-fake; SIDCC=fake-sidcc==",
                "Firefox Copy as cURL"
            )

            // Chrome "Copy as cURL (bash)": continuations and -b.
            let chromeCurl = """
            curl 'https://gemini.google.com/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery?query_signature=x' \\
              -H 'accept: */*' \\
              -H 'accept-language: en-US,en;q=0.9' \\
              -b 'SID=fake-sid; __Secure-3PSID=fake-3psid; NID=fake-nid' \\
              -H 'priority: u=1, i' \\
              -H 'referer: https://gemini.google.com/' \\
              -H 'user-agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36'
            """
            t.expectEqual(normalize(chromeCurl), "SID=fake-sid; __Secure-3PSID=fake-3psid; NID=fake-nid", "Chrome Copy as cURL (-b)")

            // Safari "Copy as cURL".
            let safariCurl = """
            curl 'https://gemini.google.com/u/0/usage' \\
            -X 'GET' \\
            -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' \\
            -H 'Cookie: SID=fake-sid; HSID=fake-hsid' \\
            -H 'User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15'
            """
            t.expectEqual(normalize(safariCurl), "SID=fake-sid; HSID=fake-hsid", "Safari Copy as cURL")

            t.expectEqual(normalize("curl \"https://gemini.google.com/\" --header \"cookie: SID=fake-sid; NID=n\" --header \"Accept: */*\""),
                          "SID=fake-sid; NID=n", "--header with double quotes")
            t.expectEqual(normalize("-H 'Cookie: SID=fake-sid; NID=n'"), "SID=fake-sid; NID=n", "bare -H fragment")
            t.expectEqual(normalize("curl https://x.test --cookie 'SID=fake-sid'"), "SID=fake-sid", "--cookie")
            t.expectEqual(normalize("curl https://x.test -H 'Cookie: A=1' -b 'B=2'"), "A=1; B=2", "header and -b combined")
            t.expectEqual(normalize(#"curl 'https://x.test' -b $'SID=fake!sid; NID=it\'s'"#), "SID=fake!sid; NID=it's", "ANSI-C $'…' quoting")
            t.expectEqual(normalize(#"curl https://x.test -H "Cookie: SID=\"quoted\"; NID=n""#), "SID=\"quoted\"; NID=n", "escaped quotes in \"…\"")
            t.expectEqual(normalize("curl -b cookies.txt https://x.test"), "", "-b <file> is not cookie text")
            t.expectEqual(normalize("curl 'https://x.test' -H 'Accept: */*'"), "", "curl without cookies")
            t.expectEqual(normalize("curl 'https://x.test' --data-raw '-bA=1' -H 'Cookie: SID=fake-sid'"), "SID=fake-sid",
                          "request body is not parsed as options")

            let headerBlock = """
            GET /u/0/usage HTTP/2
            Host: gemini.google.com
            User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:145.0) Gecko/20100101 Firefox/145.0
            Cookie: SID=fake-sid; NID=fake-nid
            Accept: text/html
            """
            t.expectEqual(normalize(headerBlock), "SID=fake-sid; NID=fake-nid", "Copy Request Headers block")
            let wrappedBlock = ":authority: gemini.google.com\ncookie: SID=fake-sid; __Secure-1PSID=fake-1p\nsid-tail; NID=n:1\naccept: */*"
            t.expectEqual(normalize(wrappedBlock), "SID=fake-sid; __Secure-1PSID=fake-1psid-tail; NID=n:1",
                          "hard-wrapped Cookie line rejoined, next header ends it")
            t.expectEqual(normalize("Cookie: SID=fake-sid;\nHSID=fake-hsid"), "SID=fake-sid; HSID=fake-hsid")

            for sample in [firefoxCurl, chromeCurl, safariCurl, headerBlock, wrappedBlock, "Cookie: SID=a;b=c"] {
                let once = normalize(sample)
                t.expectEqual(normalize(once), once, "idempotent")
            }
        }
    }

    // MARK: - looksLikeGoogleSession / cookieNames

    static func sessionDetection(_ t: CheckRunner) {
        t.suite("Cookies: session detection") {
            let looks = CookieHeaderBuilder.looksLikeGoogleSession
            t.expect(looks("SID=fake-sid"))
            t.expect(looks("NID=1; __Secure-1PSID=fake-1psid"))
            t.expect(looks("__Secure-3PSID=fake-3psid"))
            t.expect(looks("Cookie: SID=fake-sid"), "prefix tolerated")
            t.expect(!looks("SID=; NID=1"), "empty SID")
            t.expect(!looks("SID=\"\""), "quoted empty SID")
            t.expect(!looks("NID=1; SIDCC=2; __Secure-1PSIDTS=3; __Secure-1PSIDCC=4"), "no session cookie")
            t.expect(!looks("sid=fake"), "names are case-sensitive")
            t.expect(!looks(""))

            let names = CookieHeaderBuilder.cookieNames(in: "SID=fake-secret; __Secure-1PSID=fake-secret2; NID=3")
            t.expectEqual(names, ["SID", "__Secure-1PSID", "NID"])
            t.expect(!names.joined().contains("secret"), "names only, never values")
            t.expectEqual(CookieHeaderBuilder.cookieNames(in: ""), [])
        }
    }

    // MARK: - Chromium family

    static let katStorageInput = "kat-password-not-real"
    /// openssl enc -aes-128-cbc -K <PBKDF2(katStorageInput)> -iv 2020…20 of SHA-256(".google.com") + "kat-cookie-value".
    static let katV24Ciphertext = "17657278c9a28fc4b1be7004b8de9c33f7c595fc889e4c94276b31d17d4d694608cd3149c489c2293f5b3ed8b94d21b2f6cfe24603f1156bba429370b7043b78"
    /// Same key, plaintext "kat-v23-value" (no domain hash before DB version 24).
    static let katV23Ciphertext = "9f16b3d0f73a0ad4edc20a31d6316e45"

    static func chromiumImport(_ t: CheckRunner) {
        t.suite("Cookies: Chromium import") {
            // Known-answer vectors computed with Python hashlib + openssl, independent of this code.
            t.expectEqual(CookieCryptoFixture.hex(CookieCryptoFixture.pbkdf2Key(katStorageInput)), "588b48c12e099a8ad0a0d9778bcee1c9",
                          "PBKDF2-HMAC-SHA1 known answer")
            t.expectEqual(
                CookieCryptoFixture.chromiumEncryptedValue("kat-cookie-value", hostKey: ".google.com", storageInput: katStorageInput, databaseVersion: 24),
                Data("v10".utf8) + CookieCryptoFixture.data(hex: katV24Ciphertext),
                "fixture encryption matches openssl"
            )

            let scratch = try CookieScratch()
            defer { scratch.remove() }
            let chromeRoot = "Library/Application Support/Google/Chrome"
            func encrypted(_ value: String, _ host: String, version: Int = 24, storageInput: String = katStorageInput) -> Data {
                CookieCryptoFixture.chromiumEncryptedValue(value, hostKey: host, storageInput: storageInput, databaseVersion: version)
            }
            typealias Row = CookieDatabaseFixture.ChromiumRow

            try scratch.write("""
                {"profile":{"info_cache":{"Default":{"name":"Work"},"Profile 2":{"name":"Personal"},"Profile 10":{"name":"Side project"},\
                "Guest Profile":{"name":"Guest"},"Profile 7":{"name":"Deleted"}}},"browser":{"enabled_labs_experiments":[]}}
                """, to: "\(chromeRoot)/Local State")

            // Chrome/Default: DB version 24, WAL mode with the writer still open (data only in -wal).
            let defaultDB = try scratch.homeFile("\(chromeRoot)/Default/Cookies")
            let writer = try CookieSQLiteWriter(path: defaultDB)
            defer { writer.close() }
            try writer.exec("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
            try writer.exec(CookieDatabaseFixture.chromiumSchema)
            try writer.exec("INSERT INTO meta VALUES('mmap_status','-1'),('version','24'),('last_compatible_version','24');")
            let defaultRows = [
                Row(host: ".google.com", name: "SID", encrypted: encrypted("fake-sid-value", ".google.com"), expires: future, httpOnly: true, created: 13_380_000_000_000_001),
                Row(host: ".google.com", name: "__Secure-1PSID", encrypted: encrypted("fake-1psid-value", ".google.com"), expires: future, httpOnly: true, created: 13_380_000_000_000_002),
                Row(host: ".google.com", name: "NID", value: "plain-nid", expires: future, secure: false, httpOnly: true, created: 13_380_000_000_000_003),
                Row(host: "gemini.google.com", name: "GEMINI_HOST", encrypted: encrypted("host-only-value", "gemini.google.com"), expires: future, created: 13_380_000_000_000_004),
                Row(host: ".google.com", name: "OLD", encrypted: encrypted("expired-value", ".google.com"), expires: past, created: 13_380_000_000_000_005),
                Row(host: ".example.com", name: "OTHER", encrypted: Data("v10".utf8) + Data(repeating: 7, count: 5), expires: future, created: 13_380_000_000_000_006),
                Row(host: "accounts.google.com", name: "LSID", encrypted: encrypted("lsid-value", "accounts.google.com"), expires: future, created: 13_380_000_000_000_007),
                Row(host: ".google.com", name: "SESSION", encrypted: encrypted("session-value", ".google.com"), expires: nil, created: 13_380_000_000_000_008),
                Row(host: ".google.com", name: "KAT", encrypted: Data("v10".utf8) + CookieCryptoFixture.data(hex: katV24Ciphertext), expires: future, created: 13_380_000_000_000_009),
                Row(host: "notgoogle.com", name: "EVIL", value: "nope", expires: future, created: 13_380_000_000_000_010),
                Row(host: ".google.com", name: "PREF", value: "deep", path: "/u/0", expires: future, secure: false, created: 13_380_000_000_000_011),
            ]
            // Insert out of creation order to check ORDER BY creation_utc.
            for row in defaultRows.reversed() { try CookieDatabaseFixture.insertChromium(row, into: writer) }

            // Chrome/Profile 2: plaintext-only, rollback journal, closed.
            let profile2 = try CookieSQLiteWriter(path: scratch.homeFile("\(chromeRoot)/Profile 2/Cookies"))
            try profile2.exec(CookieDatabaseFixture.chromiumSchema)
            try profile2.exec("INSERT INTO meta VALUES('version','24');")
            try CookieDatabaseFixture.insertChromium(Row(host: ".google.com", name: "SID", value: "plain-profile2-sid", expires: future, created: 1), into: profile2)
            profile2.close()

            // Listed only when a cookie store exists; Guest/System profiles never listed.
            try scratch.write(Data(), to: "\(chromeRoot)/Profile 10/Cookies")
            try scratch.write(Data(), to: "\(chromeRoot)/Guest Profile/Cookies")
            try scratch.write(Data(), to: "\(chromeRoot)/System Profile/Cookies")
            try FileManager.default.createDirectory(at: scratch.home.appendingPathComponent("\(chromeRoot)/Profile 3"), withIntermediateDirectories: true)

            // Brave/Default: DB version 23 (no domain hash), WAL file whose -wal/-shm are gone (browser quit).
            let braveDB = try scratch.homeFile("Library/Application Support/BraveSoftware/Brave-Browser/Default/Cookies")
            let brave = try CookieSQLiteWriter(path: braveDB)
            try brave.exec("PRAGMA journal_mode=WAL;")
            try brave.exec(CookieDatabaseFixture.chromiumSchema)
            try brave.exec("INSERT INTO meta VALUES('version','23');")
            try CookieDatabaseFixture.insertChromium(Row(host: ".google.com", name: "__Secure-3PSID", encrypted: encrypted("brave-3psid", ".google.com", version: 23), expires: future, created: 1), into: brave)
            try CookieDatabaseFixture.insertChromium(Row(host: ".google.com", name: "KAT23", encrypted: Data("v10".utf8) + CookieCryptoFixture.data(hex: katV23Ciphertext), expires: future, created: 2), into: brave)
            brave.close()
            CookieDatabaseFixture.removeSidecars(of: braveDB)

            // Opera: single profile in the root folder, legacy column names, DB version 9.
            let opera = try CookieSQLiteWriter(path: scratch.homeFile("Library/Application Support/com.operasoftware.Opera/Cookies"))
            try opera.exec(CookieDatabaseFixture.legacyChromiumSchema)
            try opera.exec("INSERT INTO meta VALUES('version','9');")
            try CookieDatabaseFixture.insertChromium(Row(host: ".google.com", name: "SID", encrypted: encrypted("opera-sid", ".google.com", version: 9, storageInput: "opera-storage-fixture"), expires: future, httpOnly: true, created: 1), into: opera, layout: .legacy)
            try CookieDatabaseFixture.insertChromium(Row(host: "google.com", name: "NID", value: "opera-nid", expires: future, secure: false, created: 2), into: opera, layout: .legacy)
            opera.close()

            let log = CookieLookupLog()
            let tempRoot = scratch.tmp
            let importer = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: tempRoot) { kind in
                log.record(kind.rawValue, note: CookieLookupLog.describeTempRoot(tempRoot))
                switch kind {
                case .chrome, .brave: return katStorageInput
                case .opera: return "opera-storage-fixture"
                default: throw UsageError.keychain("unexpected lookup")
                }
            }

            // Discovery: names from Local State, ordering, root-level Opera, no Keychain access.
            let profiles = importer.availableProfiles()
            t.expectEqual(profiles, [
                BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Work (Default)"),
                BrowserProfile(browser: .chrome, profileID: "Profile 2", displayName: "Google Chrome — Personal (Profile 2)"),
                BrowserProfile(browser: .chrome, profileID: "Profile 10", displayName: "Google Chrome — Side project (Profile 10)"),
                BrowserProfile(browser: .brave, profileID: "Default", displayName: "Brave — Default"),
                BrowserProfile(browser: .opera, profileID: "Default", displayName: "Opera — Default"),
            ])
            t.expectEqual(log.entries, [], "availableProfiles never touches the Keychain")
            let chromeDefault = profiles[0]

            // Chrome/Default end to end.
            let cookies = try importer.cookies(for: chromeDefault, domainSuffixes: ["google.com"])
            t.expectEqual(cookies.map(\.name), ["SID", "__Secure-1PSID", "NID", "GEMINI_HOST", "OLD", "LSID", "SESSION", "KAT", "PREF"],
                          "google.com cookies in creation order; other domains filtered")
            let byName = Dictionary(cookies.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            t.expectEqual(byName["SID"]?.value, "fake-sid-value", "v10 + domain hash decrypted")
            t.expectEqual(byName["GEMINI_HOST"]?.value, "host-only-value")
            t.expectEqual(byName["KAT"]?.value, "kat-cookie-value", "openssl-encrypted value decrypts")
            t.expectEqual(byName["NID"]?.value, "plain-nid", "plaintext value column")
            t.expectEqual(byName["SID"]?.domain, ".google.com")
            t.expectEqual(byName["GEMINI_HOST"]?.domain, "gemini.google.com")
            t.expectClose(byName["SID"]?.expires?.timeIntervalSince1970, future.timeIntervalSince1970, tolerance: 0.001, "expires_utc (µs since 1601)")
            t.expect(byName["SESSION"].map { $0.expires == nil } ?? false, "expires_utc 0 = session cookie")
            t.expectEqual(byName["SID"].map { [$0.isSecure, $0.isHTTPOnly] }, [true, true])
            t.expectEqual(byName["NID"].map { [$0.isSecure, $0.isHTTPOnly] }, [false, true])
            t.expectEqual(byName["PREF"]?.path, "/u/0")
            t.expectEqual(log.entries, ["chrome"], "one Keychain lookup")
            t.expectEqual(log.observations.first ?? "", "1 dir 700 prefix:true [\"Cookies\", \"Cookies-shm\", \"Cookies-wal\"]",
                          "private 0700 copy with WAL sidecars exists during the read")
            t.expectEqual(scratch.leftoverTempEntries(), [], "temporary copy deleted")

            let header = CookieHeaderBuilder.header(for: usageURL, from: cookies, now: now)
            t.expectEqual(header, "PREF=deep; SID=fake-sid-value; __Secure-1PSID=fake-1psid-value; NID=plain-nid; GEMINI_HOST=host-only-value; SESSION=session-value; KAT=kat-cookie-value")
            t.expect(CookieHeaderBuilder.looksLikeGoogleSession(header))

            _ = try importer.cookies(for: chromeDefault, domainSuffixes: ["google.com"])
            t.expectEqual(log.entries, ["chrome"], "derived key cached per importer")
            t.expectEqual(try importer.cookies(for: chromeDefault, domainSuffixes: [".google.com"]).count, cookies.count, "leading dot in suffix")
            t.expectEqual(try importer.cookies(for: chromeDefault, domainSuffixes: ["gemini.google.com"]).map(\.name), ["GEMINI_HOST"])
            t.expectEqual(try importer.cookies(for: chromeDefault, domainSuffixes: []), [])

            // Plaintext-only profile never asks for the Keychain.
            let lazyLog = CookieLookupLog()
            let lazy = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: tempRoot) { kind in
                lazyLog.record(kind.rawValue)
                return katStorageInput
            }
            let profile2Cookies = try lazy.cookies(for: profiles[1], domainSuffixes: ["google.com"])
            t.expectEqual(profile2Cookies.map(\.value), ["plain-profile2-sid"])
            t.expectEqual(lazyLog.entries, [], "no Keychain lookup without encrypted values")

            // Brave: version 23 (no hash prefix), WAL file without -wal (immutable open).
            let braveCookies = try importer.cookies(for: profiles[3], domainSuffixes: ["google.com"])
            t.expectEqual(braveCookies.map(\.name), ["__Secure-3PSID", "KAT23"])
            t.expectEqual(braveCookies.map(\.value), ["brave-3psid", "kat-v23-value"])
            t.expectEqual(log.entries, ["chrome", "brave"], "Safe Storage looked up per browser")

            // Opera: root-level store, legacy columns.
            let operaCookies = try importer.cookies(for: profiles[4], domainSuffixes: ["google.com"])
            t.expectEqual(operaCookies.map(\.value), ["opera-sid", "opera-nid"])
            t.expectEqual(operaCookies.map(\.isSecure), [true, false], "legacy 'secure' column")
            t.expectEqual(operaCookies.map(\.isHTTPOnly), [true, false], "legacy 'httponly' column")
            t.expectEqual(CookieHeaderBuilder.header(for: usageURL, from: operaCookies, now: now), "SID=opera-sid; NID=opera-nid")

            // Failures.
            let wrong = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: tempRoot) { _ in "wrong-storage-input" }
            t.expectThrows("wrong Safe Storage password", {
                _ = try wrong.cookies(for: chromeDefault, domainSuffixes: ["google.com"])
            }, where: { error in
                guard case UsageError.keychain(let message)? = error as? UsageError else { return false }
                return message.contains("“Chrome Safe Storage”") && !message.contains("fake")
            })
            let denied = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: tempRoot) { _ in
                throw UsageError.keychain("Allow GeminiUsageBar to access “Chrome Safe Storage” in the Keychain prompt.")
            }
            t.expectThrows("Keychain denied", {
                _ = try denied.cookies(for: chromeDefault, domainSuffixes: ["google.com"])
            }, where: { ($0 as? UsageError) == .keychain("Allow GeminiUsageBar to access “Chrome Safe Storage” in the Keychain prompt.") })
            t.expectThrows("unknown profile", {
                _ = try importer.cookies(for: BrowserProfile(browser: .chrome, profileID: "Profile 99", displayName: "x"), domainSuffixes: ["google.com"])
            }, where: { if case UsageError.other? = $0 as? UsageError { return true } else { return false } })
            t.expectThrows("path traversal", {
                _ = try importer.cookies(for: BrowserProfile(browser: .chrome, profileID: "../Chrome/Default", displayName: "x"), domainSuffixes: ["google.com"])
            }, where: { $0 is UsageError })
            t.expectEqual(scratch.leftoverTempEntries(), [], "temporary copies deleted after errors too")

            // Keychain failure texts (mapping only; the real Keychain is never queried here).
            t.expectEqual(BrowserCookieImporter.safeStorageError(status: errSecMissingEntitlement, browser: .chrome),
                          .keychain("Allow GeminiUsageBar to access “Chrome Safe Storage” in the Keychain prompt to read Google Chrome cookies (Keychain error -34018)."))
            for status in [errSecUserCanceled, errSecAuthFailed] {
                let message = BrowserCookieImporter.safeStorageError(status: status, browser: .edge)?.errorDescription ?? ""
                t.expect(message.contains("was denied") && message.contains("Allow GeminiUsageBar to access “Microsoft Edge Safe Storage” in the Keychain prompt"),
                         "denied text for \(status): \(message)")
            }
            t.expect(BrowserCookieImporter.safeStorageError(status: errSecItemNotFound, browser: .brave)?.errorDescription?
                .contains("No “Brave Safe Storage” item") ?? false)
            t.expectEqual(BrowserCookieImporter.safeStorageError(status: errSecUserCanceled, browser: .firefox), nil)
        }
    }

    // MARK: - Chromium partitioned (CHIPS) cookies

    static func chromiumPartitionedCookies(_ t: CheckRunner) {
        t.suite("Cookies: Chromium partitioned cookies") {
            let scratch = try CookieScratch()
            defer { scratch.remove() }
            typealias Row = CookieDatabaseFixture.ChromiumRow

            // Chrome sends a partitioned cookie with a top-level gemini.google.com request only when
            // it is partitioned under google.com itself with no cross-site frame in between.
            let chrome = try CookieSQLiteWriter(path: scratch.homeFile("Library/Application Support/Google/Chrome/Default/Cookies"))
            try chrome.exec(CookieDatabaseFixture.chromiumSchema)
            try chrome.exec("INSERT INTO meta VALUES('version','24');")
            for row in [
                // Set while Google content was embedded on another site.
                Row(host: ".google.com", name: "NID", value: "partitioned-3p-value", expires: future, created: 1,
                    topFrameSiteKey: "https://example.com", hasCrossSiteAncestor: true),
                // google.com's own partition and older than the unpartitioned NID: read, but an
                // unpartitioned cookie of the same name always wins.
                Row(host: ".google.com", name: "NID", value: "partitioned-1p-nid", expires: future, created: 2, topFrameSiteKey: "https://google.com"),
                Row(host: ".google.com", name: "NID", value: "first-party-nid", expires: future, created: 3),
                Row(host: ".google.com", name: "SID", value: "fake-sid", expires: future, created: 4),
                // google.com's own partition, no unpartitioned twin: Chrome sends it, so it is kept.
                Row(host: "gemini.google.com", name: "PARTITIONED_ONLY", value: "p", expires: future, created: 5, topFrameSiteKey: "https://google.com"),
                // A more specific domain and path than the unpartitioned NID, and it still loses.
                Row(host: "gemini.google.com", name: "NID", value: "partitioned-host-nid", path: "/u/0", expires: future, created: 6,
                    topFrameSiteKey: "https://google.com"),
                // google.com on top, but set below a cross-site frame: another partition.
                Row(host: ".google.com", name: "CROSS_SITE_ANCESTOR", value: "x", expires: future, created: 7,
                    topFrameSiteKey: "https://google.com", hasCrossSiteAncestor: true),
                // Another top-level site, even without the cross-site bit.
                Row(host: ".google.com", name: "OTHER_SITE", value: "o", expires: future, created: 8, topFrameSiteKey: "https://youtube.com"),
                // An http page's partition never matches an https request.
                Row(host: ".google.com", name: "HTTP_SITE", value: "h", expires: future, created: 9, topFrameSiteKey: "http://google.com"),
            ] {
                try CookieDatabaseFixture.insertChromium(row, into: chrome)
            }
            chrome.close()

            // Partitioned cookies but no has_cross_site_ancestor column (partitions were keyed by
            // the top-level site alone): google.com's partition still counts, others don't.
            let older = try CookieSQLiteWriter(path: scratch.homeFile("Library/Application Support/Microsoft Edge/Default/Cookies"))
            try older.exec(CookieDatabaseFixture.chromiumSchemaWithoutCrossSiteBit)
            try older.exec("INSERT INTO meta VALUES('version','21');")
            for row in [
                Row(host: ".google.com", name: "SID", value: "older-sid", expires: future, created: 1),
                Row(host: ".google.com", name: "OLDER_1P", value: "older-1p", expires: future, created: 2, topFrameSiteKey: "https://google.com"),
                Row(host: ".google.com", name: "OLDER_3P", value: "older-3p", expires: future, created: 3, topFrameSiteKey: "https://example.com"),
            ] {
                try CookieDatabaseFixture.insertChromium(row, into: older, layout: .withoutCrossSiteBit)
            }
            older.close()

            // A database from before partitioned cookies has no top_frame_site_key column.
            let legacy = try CookieSQLiteWriter(path: scratch.homeFile("Library/Application Support/Chromium/Default/Cookies"))
            try legacy.exec(CookieDatabaseFixture.legacyChromiumSchema)
            try legacy.exec("INSERT INTO meta VALUES('version','9');")
            try CookieDatabaseFixture.insertChromium(Row(host: ".google.com", name: "SID", value: "legacy-sid", expires: future, created: 1), into: legacy, layout: .legacy)
            legacy.close()

            let importer = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: scratch.tmp) { _ in
                throw UsageError.keychain("plaintext values need no Keychain")
            }
            func profile(_ browser: BrowserKind) -> BrowserProfile {
                BrowserProfile(browser: browser, profileID: "Default", displayName: "x")
            }
            let cookies = try importer.cookies(for: profile(.chrome), domainSuffixes: ["google.com"])
            t.expectEqual(cookies.map(\.value), ["partitioned-1p-nid", "first-party-nid", "fake-sid", "p", "partitioned-host-nid"],
                          "google.com's own partition kept; other sites, cross-site ancestors and http dropped")
            t.expectEqual(CookieHeaderBuilder.header(for: usageURL, from: cookies, now: now), "NID=first-party-nid; SID=fake-sid; PARTITIONED_ONLY=p",
                          "the unpartitioned NID is sent, not an older or more specific partitioned one")
            t.expectEqual(CookieHeaderBuilder.header(for: usageURL, from: cookies.filter { $0.value != "first-party-nid" }, now: now),
                          "NID=partitioned-host-nid; SID=fake-sid; PARTITIONED_ONLY=p",
                          "without an unpartitioned NID the most specific partitioned one is sent")
            let olderCookies = try importer.cookies(for: profile(.edge), domainSuffixes: ["google.com"])
            t.expectEqual(olderCookies.map(\.value), ["older-sid", "older-1p"], "database without has_cross_site_ancestor")
            let legacyCookies = try importer.cookies(for: profile(.chromium), domainSuffixes: ["google.com"])
            t.expectEqual(legacyCookies.map(\.value), ["legacy-sid"], "database without top_frame_site_key")
            t.expectEqual(scratch.leftoverTempEntries(), [], "temporary copies deleted")
        }
    }

    // MARK: - Firefox

    static func firefoxImport(_ t: CheckRunner) {
        t.suite("Cookies: Firefox import") {
            let scratch = try CookieScratch()
            defer { scratch.remove() }
            let firefoxRoot = "Library/Application Support/Firefox"
            try scratch.write("""
                [Install4F96D1932A9F858E]
                Default=Profiles/abcd1234.default-release
                Locked=1

                [Profile1]
                Name=dev-edition-default
                IsRelative=1
                Path=Profiles/efgh5678.dev-edition-default

                [Profile0]
                Name=default-release
                IsRelative=1
                Path=Profiles/abcd1234.default-release
                Default=1

                [General]
                StartWithLastProfile=1
                Version=2
                """, to: "\(firefoxRoot)/profiles.ini")
            try FileManager.default.createDirectory(
                at: scratch.home.appendingPathComponent("\(firefoxRoot)/Profiles/efgh5678.dev-edition-default"),
                withIntermediateDirectories: true
            )
            try scratch.write(Data(), to: "\(firefoxRoot)/Profiles/zz99.unlisted/cookies.sqlite")

            let futureSeconds = Int64(future.timeIntervalSince1970)
            typealias Row = CookieDatabaseFixture.FirefoxRow
            let writer = try CookieSQLiteWriter(path: scratch.homeFile("\(firefoxRoot)/Profiles/abcd1234.default-release/cookies.sqlite"))
            try writer.exec("PRAGMA journal_mode=WAL;")
            try writer.exec(CookieDatabaseFixture.firefoxSchema)
            for row in [
                Row(host: ".google.com", name: "SID", value: "ff-sid", expiry: futureSeconds, httpOnly: true, created: 1),
                Row(host: "gemini.google.com", name: "GEMINI_HOST", value: "ff-host", expiry: futureSeconds * 1000, created: 2),
                Row(host: ".google.com", name: "OLD", value: "old", expiry: Int64(past.timeIntervalSince1970), created: 3),
                Row(host: ".example.com", name: "OTHER", value: "x", expiry: futureSeconds, created: 4),
                Row(host: ".google.com", name: "SID", value: "container-sid", expiry: futureSeconds, originAttributes: "^userContextId=2", created: 5),
                Row(host: ".google.com", name: "NID", value: "partitioned", expiry: futureSeconds, originAttributes: "^partitionKey=%28https%2Cyoutube.com%29", created: 6),
                Row(host: ".google.com", name: "__Secure-1PSID", value: "ff-1psid", expiry: futureSeconds, created: 0),
                Row(host: ".google.com", name: "PRIVATE", value: "p", expiry: futureSeconds, originAttributes: "^privateBrowsingId=1", created: 7),
                Row(host: ".google.com", name: "PLAIN", value: "http-ok", expiry: futureSeconds, secure: false, created: 8),
            ] {
                try CookieDatabaseFixture.insertFirefox(row, into: writer)
            }
            writer.close()

            let log = CookieLookupLog()
            let importer = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: scratch.tmp) { kind in
                log.record(kind.rawValue)
                throw UsageError.keychain("Firefox needs no Keychain")
            }
            let profiles = importer.availableProfiles()
            t.expectEqual(profiles, [
                BrowserProfile(browser: .firefox, profileID: "abcd1234.default-release", displayName: "Firefox — default-release"),
                BrowserProfile(browser: .firefox, profileID: "zz99.unlisted", displayName: "Firefox — unlisted"),
            ], "profiles.ini names, install default first, folders without cookies.sqlite skipped")

            let cookies = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
            t.expectEqual(cookies.map(\.name), ["__Secure-1PSID", "SID", "GEMINI_HOST", "OLD", "PLAIN", "SID"],
                          "creation order, default container first, partitioned/private cookies dropped")
            t.expectEqual(cookies.last?.value, "container-sid")
            t.expectClose(cookies.first(where: { $0.name == "SID" })?.expires?.timeIntervalSince1970, Double(futureSeconds), "expiry in seconds")
            t.expectClose(cookies.first(where: { $0.name == "GEMINI_HOST" })?.expires?.timeIntervalSince1970, Double(futureSeconds), "expiry in milliseconds")
            t.expectEqual(cookies.first(where: { $0.name == "SID" }).map { [$0.isSecure, $0.isHTTPOnly] }, [true, true])
            t.expectEqual(CookieHeaderBuilder.header(for: usageURL, from: cookies, now: now),
                          "__Secure-1PSID=ff-1psid; SID=ff-sid; GEMINI_HOST=ff-host; PLAIN=http-ok",
                          "default-container SID wins over the container copy")
            t.expectEqual(CookieHeaderBuilder.header(for: URL(string: "http://gemini.google.com/u/0/usage")!, from: cookies, now: now), "PLAIN=http-ok")
            t.expectEqual(log.entries, [], "Firefox never uses the Keychain")
            t.expectEqual(scratch.leftoverTempEntries(), [], "temporary copy deleted")

            t.expectThrows("unknown profile", {
                _ = try importer.cookies(for: BrowserProfile(browser: .firefox, profileID: "missing.default", displayName: "x"), domainSuffixes: ["google.com"])
            }, where: { $0 is UsageError })
            t.expectThrows("path traversal", {
                _ = try importer.cookies(for: BrowserProfile(browser: .firefox, profileID: "../../Google/Chrome/Default", displayName: "x"), domainSuffixes: ["google.com"])
            }, where: { $0 is UsageError })

            // Copies left by a crashed read are swept once they are old; fresh ones (a concurrent read)
            // and unrelated folders are left alone.
            let fileManager = FileManager.default
            for name in ["GeminiUsageBar-cookies-stale", "GeminiUsageBar-cookies-fresh", "unrelated"] {
                try fileManager.createDirectory(at: scratch.tmp.appendingPathComponent(name), withIntermediateDirectories: true)
            }
            try fileManager.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)],
                                          ofItemAtPath: scratch.tmp.appendingPathComponent("GeminiUsageBar-cookies-stale").path)
            _ = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
            t.expectEqual(scratch.leftoverTempEntries().sorted(), ["GeminiUsageBar-cookies-fresh", "unrelated"], "stale copy swept")

            // Unreadable database (what missing Full Disk Access looks like) → permissionDenied.
            if geteuid() != 0 {
                let database = scratch.home.appendingPathComponent("\(firefoxRoot)/Profiles/abcd1234.default-release/cookies.sqlite")
                _ = chmod(database.path, 0)
                t.expectThrows("unreadable Firefox database", {
                    _ = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
                }, where: { ($0 as? UsageError) == .permissionDenied(
                    "GeminiUsageBar can't read Firefox's cookie file. Switch GeminiUsageBar on in System Settings → Privacy & Security → Full Disk Access. "
                        + "If it's already on (for example after updating the app), remove GeminiUsageBar from the list and add it again."
                ) })
                _ = chmod(database.path, 0o644)
            }
        }
    }

    // MARK: - Safari

    static func safariImport(_ t: CheckRunner) {
        t.suite("Cookies: Safari import") {
            typealias Entry = CookieBinaryCookiesFixture.Entry
            let created = iso("2026-11-01T10:00:00Z")
            let pages: [[Entry]] = [
                [
                    Entry(domain: ".google.com", name: "SID", value: "safari-sid", flags: 5, expiry: future, created: created),
                    Entry(domain: "gemini.google.com", name: "GEMINI_HOST", value: "safari-host", flags: 1, expiry: future, created: created),
                ],
                [
                    Entry(domain: ".example.com", name: "OTHER", value: "x", flags: 0, expiry: future, created: created),
                    Entry(domain: ".google.com", name: "__Secure-1PSID", value: "safari-1psid", flags: 1, expiry: future, created: created),
                    Entry(domain: ".google.com", name: "OLD", path: "/", value: "old", flags: 1, expiry: past, created: created),
                    Entry(domain: ".google.com", name: "PREF", path: "/u/0", value: "deep", flags: 0, expiry: future, created: created),
                ],
            ]
            let file = CookieBinaryCookiesFixture.file(pages: pages)
            let containerPath = "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"

            let scratch = try CookieScratch()
            defer { scratch.remove() }
            let importer = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: scratch.tmp) { _ in
                throw UsageError.keychain("Safari needs no Keychain")
            }
            t.expectEqual(importer.availableProfiles(), [], "no Safari cookie file, no profile")
            t.expectThrows("missing Safari file", {
                _ = try importer.cookies(for: BrowserProfile(browser: .safari, profileID: "default", displayName: "Safari"), domainSuffixes: ["google.com"])
            }, where: { $0 is UsageError })

            let fileURL = try scratch.write(file, to: containerPath)
            let profiles = importer.availableProfiles()
            t.expectEqual(profiles, [BrowserProfile(browser: .safari, profileID: "default", displayName: "Safari", needsFullDiskAccess: true)],
                          "Safari is always flagged")
            t.expectEqual(profiles.first?.menuTitle, "Safari (needs Full Disk Access)")

            let cookies = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
            t.expectEqual(cookies.map(\.name), ["SID", "GEMINI_HOST", "__Secure-1PSID", "OLD", "PREF"], "both pages parsed, other domains filtered")
            t.expectEqual(cookies.map(\.domain), [".google.com", "gemini.google.com", ".google.com", ".google.com", ".google.com"])
            t.expectEqual(cookies.map(\.isSecure), [true, true, true, true, false], "flag 1 = secure")
            t.expectEqual(cookies.map(\.isHTTPOnly), [true, false, false, false, false], "flag 4 = httpOnly")
            t.expectEqual(cookies.first?.expires, future, "expiry: seconds since 2001")
            t.expectEqual(cookies.last?.path, "/u/0")
            t.expectEqual(CookieHeaderBuilder.header(for: usageURL, from: cookies, now: now),
                          "PREF=deep; SID=safari-sid; GEMINI_HOST=safari-host; __Secure-1PSID=safari-1psid")

            // Unreadable file (what missing Full Disk Access looks like) → permissionDenied.
            if geteuid() != 0 {
                _ = chmod(fileURL.path, 0)
                t.expectThrows("unreadable Safari file", {
                    _ = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
                }, where: { isFullDiskAccessError($0, about: "Safari's cookie file") })
                _ = chmod(fileURL.path, 0o600)
            }

            // Damaged files.
            try scratch.write(Data("nope, not cookies".utf8), to: containerPath)
            t.expectThrows("bad magic", {
                _ = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
            }, where: { if case UsageError.other? = $0 as? UsageError { return true } else { return false } })
            try scratch.write(file.prefix(40), to: containerPath)
            t.expectThrows("truncated", {
                _ = try importer.cookies(for: profiles[0], domainSuffixes: ["google.com"])
            }, where: { $0 is UsageError })

            // Legacy location when the sandboxed file is absent.
            let legacy = try CookieScratch()
            defer { legacy.remove() }
            try legacy.write(CookieBinaryCookiesFixture.file(pages: [pages[1]]), to: "Library/Cookies/Cookies.binarycookies")
            let legacyImporter = BrowserCookieImporter(homeDirectory: legacy.home, temporaryDirectory: legacy.tmp) { _ in "unused" }
            t.expectEqual(legacyImporter.availableProfiles().map(\.id), ["safari:default"])
            t.expectEqual(try legacyImporter.cookies(for: profiles[0], domainSuffixes: ["google.com"]).map(\.name), ["__Secure-1PSID", "OLD", "PREF"])
        }
    }

    // MARK: - Full Disk Access (macOS 27 protects every browser's data folder)

    static let regrantHint = "If it's already on (for example after updating the app), remove GeminiUsageBar from the list and add it again."

    /// `permissionDenied` with the Full Disk Access advice about `subject` ("Firefox's profiles"),
    /// worded the same for every browser.
    static func isFullDiskAccessError(_ error: Error, about subject: String) -> Bool {
        (error as? UsageError) == .permissionDenied(
            "GeminiUsageBar can't read \(subject). Switch GeminiUsageBar on in System Settings → Privacy & Security → Full Disk Access. "
                + regrantHint
        )
    }

    static func isOtherError(_ error: Error, containing text: String) -> Bool {
        guard case UsageError.other(let message)? = error as? UsageError else { return false }
        return message.contains(text)
    }

    static func firefoxFullDiskAccess(_ t: CheckRunner) {
        t.suite("Cookies: Firefox without Full Disk Access") {
            // File modes can't stop root; the protection can't be simulated then.
            guard geteuid() != 0 else { return }
            let scratch = try CookieScratch()
            defer { scratch.remove() }
            let firefoxRoot = "Library/Application Support/Firefox"
            // The install default is listed second, so resolving the placeholder must use the
            // install section, not the order of the profile sections.
            try scratch.write("""
                [Profile1]
                Name=dev-edition-default
                IsRelative=1
                Path=Profiles/efgh5678.dev-edition-default

                [Profile0]
                Name=default-release
                IsRelative=1
                Path=Profiles/abcd1234.default-release
                Default=1

                [Install4F96D1932A9F858E]
                Default=Profiles/abcd1234.default-release
                Locked=1
                """, to: "\(firefoxRoot)/profiles.ini")
            let futureSeconds = Int64(future.timeIntervalSince1970)
            func writeDatabase(_ relative: String, sid: String) throws {
                let writer = try CookieSQLiteWriter(path: scratch.homeFile("\(firefoxRoot)/\(relative)/cookies.sqlite"))
                try writer.exec(CookieDatabaseFixture.firefoxSchema)
                try CookieDatabaseFixture.insertFirefox(.init(host: ".google.com", name: "SID", value: sid, expiry: futureSeconds, created: 1), into: writer)
                writer.close()
            }
            try writeDatabase("Profiles/abcd1234.default-release", sid: "ff-default-sid")
            try writeDatabase("Profiles/efgh5678.dev-edition-default", sid: "ff-dev-sid")
            // A Firefox database outside Profiles/ that only a path traversal could reach.
            try writeDatabase("Outside", sid: "outside-sid")

            let log = CookieLookupLog()
            let importer = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: scratch.tmp) { kind in
                log.record(kind.rawValue)
                throw UsageError.keychain("Firefox needs no Keychain")
            }
            let alias = BrowserProfile.firefoxDefaultProfileID
            let placeholder = BrowserProfile(browser: .firefox, profileID: alias, displayName: "Firefox — default profile", needsFullDiskAccess: true)
            let ini = scratch.home.appendingPathComponent("\(firefoxRoot)/profiles.ini")
            let profilesDir = scratch.home.appendingPathComponent("\(firefoxRoot)/Profiles", isDirectory: true)
            func read(_ profileID: String) throws -> [String] {
                try importer.cookies(for: BrowserProfile(browser: .firefox, profileID: profileID, displayName: "x"), domainSuffixes: ["google.com"]).map(\.value)
            }

            t.expect(alias.split(separator: "/").contains("."), "the alias has a \".\" component, which no real profile ID has")
            t.expectEqual(placeholder.id, "firefox:./default")
            t.expect(placeholder.isFirefoxDefaultProfile)

            // profiles.ini and Profiles/ both unreadable: what macOS 27 shows the app.
            do {
                let restore = ProtectedPaths.lock([ini, profilesDir])
                defer { restore() }
                let listed = importer.availableProfiles()
                t.expectEqual(listed, [placeholder], "Firefox stays listed, as a flagged placeholder")
                t.expectEqual(listed.first?.menuTitle, "Firefox — default profile (needs Full Disk Access)")
                t.expectThrows("placeholder while protected", { _ = try read(alias) },
                               where: { isFullDiskAccessError($0, about: "Firefox's profiles") })
                t.expectThrows("real profile while protected", { _ = try read("abcd1234.default-release") },
                               where: { isFullDiskAccessError($0, about: "Firefox's cookie file") })
                t.expectThrows("unlisted profile while protected: not \"no cookie database\"", { _ = try read("missing.default") },
                               where: { isFullDiskAccessError($0, about: "Firefox's cookie file") })
                t.expectThrows("absolute profile while protected: not \"unknown profile\"", { _ = try read("/Elsewhere/abcd.default") },
                               where: { isFullDiskAccessError($0, about: "Firefox's profiles") })
                t.expectThrows("traversal while protected", { _ = try read("./default/../../Outside") },
                               where: { isOtherError($0, containing: "Unknown Firefox profile") })
                t.expectEqual(BrowserProfile.lookup(placeholder.id, in: listed), placeholder, "listed placeholder found as is")
                t.expectEqual(BrowserProfile.listedID(forSelection: placeholder.id, in: listed), placeholder.id)

                // A real profile saved before protection hid it (e.g. after an app update): still
                // resolved, flagged, so reading it asks for Full Disk Access, not "not configured".
                let hidden = BrowserProfile.lookup("firefox:efgh5678.dev-edition-default", in: listed)
                t.expectEqual(hidden, BrowserProfile(browser: .firefox, profileID: "efgh5678.dev-edition-default",
                                                     displayName: "Firefox — dev-edition-default", needsFullDiskAccess: true))
                if let hidden {
                    t.expectThrows("hidden saved profile", { _ = try importer.cookies(for: hidden, domainSuffixes: ["google.com"]) },
                                   where: { isFullDiskAccessError($0, about: "Firefox's cookie file") })
                }
                t.expectEqual(BrowserProfile.availableSelection("firefox:efgh5678.dev-edition-default", in: listed), hidden, "Settings shows it")
                t.expectEqual(BrowserProfile.listedID(forSelection: "firefox:efgh5678.dev-edition-default", in: listed), nil,
                              "no listed row stands for it (the placeholder may be another profile)")
                t.expectEqual(BrowserProfile.lookup("firefox:/Elsewhere/abcd.work", in: listed)?.displayName, "Firefox — work",
                              "absolute profile path named like its folder")
                for id in ["firefox:./default/../../Outside", "firefox:../Outside", "firefox:", "firefox:a/./b", "chrome:Default", "safari:default", "opera"] {
                    t.expectEqual(BrowserProfile.lookup(id, in: listed), nil, "\(id.debugDescription) isn't resolved")
                }
            }

            // Only profiles.ini unreadable: folders are still found, but which one Firefox opens isn't known.
            do {
                let restore = ProtectedPaths.lock([ini])
                defer { restore() }
                t.expectEqual(importer.availableProfiles(), [
                    placeholder,
                    BrowserProfile(browser: .firefox, profileID: "abcd1234.default-release", displayName: "Firefox — default-release", needsFullDiskAccess: true),
                    BrowserProfile(browser: .firefox, profileID: "efgh5678.dev-edition-default", displayName: "Firefox — dev-edition-default", needsFullDiskAccess: true),
                ], "placeholder first, every profile found flagged")
                // Without profiles.ini the first folder may be another profile: no guessing.
                t.expectThrows("placeholder while only profiles.ini is unreadable", { _ = try read(alias) },
                               where: { isFullDiskAccessError($0, about: "Firefox's profiles") })
                t.expectEqual(try read("efgh5678.dev-edition-default"), ["ff-dev-sid"], "a named profile still reads")
            }

            // Only Profiles/ unreadable.
            do {
                let restore = ProtectedPaths.lock([profilesDir])
                defer { restore() }
                t.expectEqual(importer.availableProfiles(), [placeholder])
                t.expectThrows("profile folder hidden", { _ = try read("efgh5678.dev-edition-default") },
                               where: { isFullDiskAccessError($0, about: "Firefox's cookie file") })
            }

            // Access granted: the real profiles, unflagged, and no placeholder.
            let listed = importer.availableProfiles()
            t.expectEqual(listed, [
                BrowserProfile(browser: .firefox, profileID: "abcd1234.default-release", displayName: "Firefox — default-release"),
                BrowserProfile(browser: .firefox, profileID: "efgh5678.dev-edition-default", displayName: "Firefox — dev-edition-default"),
            ])
            // A placeholder saved before the grant keeps working: it reads the install default.
            let resolved = BrowserProfile.lookup(placeholder.id, in: listed)
            t.expectEqual(resolved, BrowserProfile(browser: .firefox, profileID: alias, displayName: "Firefox — default profile (default-release)"),
                          "saved placeholder resolved with the default profile's name")
            t.expectEqual(BrowserProfile.listedID(forSelection: placeholder.id, in: listed), "firefox:abcd1234.default-release",
                          "the row it reads is the one marked selected")
            if let resolved {
                t.expectEqual(try importer.cookies(for: resolved, domainSuffixes: ["google.com"]).map(\.value), ["ff-default-sid"],
                              "placeholder reads the install's default profile")
            }
            t.expectEqual(try read(alias), ["ff-default-sid"], "the flag on a stale placeholder doesn't matter")
            t.expectEqual(try read("efgh5678.dev-edition-default"), ["ff-dev-sid"])

            // The alias is matched whole and never used as a path.
            for id in ["./default/../../Outside", "./default/..", "./default/../abcd1234.default-release", "./default/", ".//default",
                       "./Default", "./abcd1234.default-release", "../Outside", "./../Outside", "./default/./x", "./default\0"] {
                t.expectThrows("traversal attempt \(id.debugDescription)", { _ = try read(id) },
                               where: { isOtherError($0, containing: "Unknown Firefox profile") })
            }
            t.expectEqual(BrowserProfile.lookup("firefox:./default/../../Outside", in: listed), nil, "lookup matches the alias exactly")
            t.expectEqual(BrowserProfile.lookup("chrome:./default", in: listed), nil, "only Firefox has the alias")
            t.expectEqual(log.entries, [], "Firefox never uses the Keychain")
            t.expectEqual(scratch.leftoverTempEntries(), [], "temporary copies deleted")

            // Firefox installed without any profile yet: the placeholder fails with a clear error.
            let bare = try CookieScratch()
            defer { bare.remove() }
            try FileManager.default.createDirectory(at: bare.home.appendingPathComponent("\(firefoxRoot)/Profiles"), withIntermediateDirectories: true)
            let bareImporter = BrowserCookieImporter(homeDirectory: bare.home, temporaryDirectory: bare.tmp) { _ in "unused" }
            t.expectEqual(bareImporter.availableProfiles(), [], "nothing to list, nothing protected")
            t.expectThrows("placeholder without profiles", {
                _ = try bareImporter.cookies(for: placeholder, domainSuffixes: ["google.com"])
            }, where: { isOtherError($0, containing: "No Firefox profile with cookies was found") })
            t.expectEqual(BrowserProfile.lookup(placeholder.id, in: []),
                          BrowserProfile(browser: .firefox, profileID: alias, displayName: "Firefox — default profile"),
                          "a saved placeholder resolves even with no Firefox listed (the read says what's wrong)")
            t.expectEqual(BrowserProfile.listedID(forSelection: placeholder.id, in: []), nil)
        }
    }

    static func chromiumFullDiskAccess(_ t: CheckRunner) {
        t.suite("Cookies: Chromium without Full Disk Access") {
            guard geteuid() != 0 else { return }
            let scratch = try CookieScratch()
            defer { scratch.remove() }
            let chromeRoot = "Library/Application Support/Google/Chrome"
            typealias Row = CookieDatabaseFixture.ChromiumRow
            try scratch.write(#"{"profile":{"info_cache":{"Default":{"name":"Work"},"Profile 1":{"name":"Personal"}}}}"#, to: "\(chromeRoot)/Local State")
            for (profileID, value) in [("Default", "work-sid"), ("Profile 1", "personal-sid")] {
                let writer = try CookieSQLiteWriter(path: scratch.homeFile("\(chromeRoot)/\(profileID)/Cookies"))
                try writer.exec(CookieDatabaseFixture.chromiumSchema)
                try writer.exec("INSERT INTO meta VALUES('version','24');")
                let encrypted = CookieCryptoFixture.chromiumEncryptedValue(value, hostKey: ".google.com", storageInput: katStorageInput, databaseVersion: 24)
                try CookieDatabaseFixture.insertChromium(Row(host: ".google.com", name: "SID", encrypted: encrypted, expires: future, created: 1), into: writer)
                writer.close()
            }

            let log = CookieLookupLog()
            let importer = BrowserCookieImporter(homeDirectory: scratch.home, temporaryDirectory: scratch.tmp) { kind in
                log.record(kind.rawValue)
                return katStorageInput
            }
            let root = scratch.home.appendingPathComponent(chromeRoot, isDirectory: true)
            let flaggedDefault = BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Default", needsFullDiskAccess: true)
            func read(_ profileID: String) throws -> [String] {
                try importer.cookies(for: BrowserProfile(browser: .chrome, profileID: profileID, displayName: "x"), domainSuffixes: ["google.com"]).map(\.value)
            }

            // The whole folder unreadable: nothing inside can even be looked at.
            do {
                let restore = ProtectedPaths.lock([root])
                defer { restore() }
                let listed = importer.availableProfiles()
                t.expectEqual(listed, [flaggedDefault], "Default listed and flagged although its cookie file can't be looked at")
                t.expectEqual(listed.first?.menuTitle, "Google Chrome — Default (needs Full Disk Access)")
                t.expectThrows("Default while protected", { _ = try read("Default") },
                               where: { isFullDiskAccessError($0, about: "Google Chrome's profiles") })
                t.expectThrows("another profile while protected: not \"no cookie database\"", { _ = try read("Profile 1") },
                               where: { isFullDiskAccessError($0, about: "Google Chrome's profiles") })
                t.expectThrows("traversal while protected", { _ = try read("../Chrome/Default") },
                               where: { isOtherError($0, containing: "No cookie database found") })

                // "Profile 1", saved before protection hid it: resolved, flagged, and reading it
                // asks for Full Disk Access before any Keychain access.
                let hidden = BrowserProfile.lookup("chrome:Profile 1", in: listed)
                t.expectEqual(hidden, BrowserProfile(browser: .chrome, profileID: "Profile 1", displayName: "Google Chrome — Profile 1", needsFullDiskAccess: true))
                if let hidden {
                    t.expectThrows("hidden saved profile", { _ = try importer.cookies(for: hidden, domainSuffixes: ["google.com"]) },
                                   where: { isFullDiskAccessError($0, about: "Google Chrome's profiles") })
                }
                t.expectEqual(BrowserProfile.listedID(forSelection: "chrome:Profile 1", in: listed), nil, "Default doesn't stand for it")
                for id in ["chrome:../Chrome/Default", "chrome:", "chrome:a/b", "brave:Default", "safari:default", "firefox:abcd1234.default-release"] {
                    t.expectEqual(BrowserProfile.lookup(id, in: listed), nil, "\(id.debugDescription) isn't resolved")
                }
            }

            // What macOS 27 does: the folder can't be listed and Local State can't be read, while
            // stat of Default/Cookies still works but opening it doesn't.
            do {
                let restoreFiles = ProtectedPaths.lock([root.appendingPathComponent("Local State"), root.appendingPathComponent("Default/Cookies")])
                defer { restoreFiles() }
                let restoreRoot = ProtectedPaths.lock([root], mode: 0o100)
                defer { restoreRoot() }
                t.expectEqual(importer.availableProfiles(), [flaggedDefault], "found through stat, flagged; Profile 1 can't be discovered")
                t.expectThrows("Default's cookie file can't be opened", { _ = try read("Default") },
                               where: { isFullDiskAccessError($0, about: "Google Chrome's cookie file") })
            }
            // A browser folder that can't be listed, where stat still works (as on macOS 27).
            let braveRoot = scratch.home.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser", isDirectory: true)
            try scratch.write(Data(), to: "Library/Application Support/BraveSoftware/Brave-Browser/Profile 3/Cookies")
            try scratch.write("{}", to: "Library/Application Support/BraveSoftware/Brave-Browser/Local State")
            func braveWhileProtected() -> [BrowserProfile] {
                let restoreFiles = ProtectedPaths.lock([braveRoot.appendingPathComponent("Local State")])
                defer { restoreFiles() }
                let restoreRoot = ProtectedPaths.lock([braveRoot], mode: 0o100)
                defer { restoreRoot() }
                return importer.availableProfiles().filter { $0.browser == .brave }
            }
            // No Default folder (stat says ENOENT), like the folder an uninstalled browser leaves:
            // nothing to offer, rather than a phantom "Brave — Default".
            t.expectEqual(braveWhileProtected(), [], "stat rules Default out")
            // A Default folder whose cookie file isn't there (yet): listed, so Brave doesn't vanish.
            try scratch.write("{}", to: "Library/Application Support/BraveSoftware/Brave-Browser/Default/Preferences")
            t.expectEqual(braveWhileProtected(), [BrowserProfile(browser: .brave, profileID: "Default", displayName: "Brave — Default", needsFullDiskAccess: true)])
            do {
                let restoreRoot = ProtectedPaths.lock([braveRoot])
                defer { restoreRoot() }
                t.expectThrows("Brave Default while protected", {
                    _ = try importer.cookies(for: BrowserProfile(browser: .brave, profileID: "Default", displayName: "x"), domainSuffixes: ["google.com"])
                }, where: { isFullDiskAccessError($0, about: "Brave's profiles") })
            }
            try FileManager.default.removeItem(at: braveRoot.deletingLastPathComponent())
            t.expectEqual(log.entries, [], "the Safe Storage key is never requested while the database can't be read")
            t.expectEqual(scratch.leftoverTempEntries(), [], "temporary copies deleted")

            // Access granted: names from Local State, unflagged, and the Keychain is asked once.
            t.expectEqual(importer.availableProfiles(), [
                BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Work (Default)"),
                BrowserProfile(browser: .chrome, profileID: "Profile 1", displayName: "Google Chrome — Personal (Profile 1)"),
            ])
            t.expectEqual(try read("Default"), ["work-sid"])
            t.expectEqual(try read("Profile 1"), ["personal-sid"])
            t.expectEqual(log.entries, ["chrome"])
            t.expectThrows("unknown profile with access", { _ = try read("Profile 9") },
                           where: { isOtherError($0, containing: "No cookie database found") })
        }
    }

    // MARK: - Profile lookup and saved data

    static func profileLookupAndCoding(_ t: CheckRunner) {
        t.suite("Cookies: profile lookup and coding") {
            let chrome = BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Work (Default)")
            let firefox = BrowserProfile(browser: .firefox, profileID: "abcd1234.default-release", displayName: "Firefox — default-release")
            let safari = BrowserProfile(browser: .safari, profileID: "default", displayName: "Safari", needsFullDiskAccess: true)
            let listed = [chrome, firefox, safari]
            t.expectEqual(BrowserProfile.lookup("chrome:Default", in: listed), chrome)
            t.expectEqual(BrowserProfile.lookup("safari:default", in: listed), safari)
            t.expectEqual(BrowserProfile.lookup("chrome:Profile 9", in: listed), nil, "unknown profiles aren't invented")
            t.expectEqual(BrowserProfile.lookup("", in: listed), nil)
            t.expectEqual(BrowserProfile.lookup("firefox:./default", in: listed)?.displayName, "Firefox — default profile (default-release)")
            t.expectEqual(BrowserProfile.lookup("firefox:./default", in: [chrome, safari])?.displayName, "Firefox — default profile")
            t.expectEqual(BrowserProfile.listedID(forSelection: "chrome:Default", in: listed), "chrome:Default")
            t.expectEqual(BrowserProfile.listedID(forSelection: "chrome:Profile 9", in: listed), nil)
            t.expectEqual(chrome.menuTitle, chrome.displayName, "unflagged profiles have no note")

            // What Settings shows: a placeholder only while some Firefox profile is listed.
            t.expectEqual(BrowserProfile.availableSelection("chrome:Default", in: listed), chrome)
            t.expectEqual(BrowserProfile.availableSelection("firefox:./default", in: listed)?.displayName, "Firefox — default profile (default-release)")
            t.expectEqual(BrowserProfile.availableSelection("firefox:./default", in: [chrome, safari]), nil,
                          "Firefox gone: not shown as connected (the store's read says what's wrong)")
            t.expectEqual(BrowserProfile.availableSelection("chrome:Profile 9", in: listed), nil)

            // Saved before the flag existed: decodes unflagged. The flag never changes the id, which
            // is what settings, snapshot.json and the notification memory store.
            let legacy = Data(#"{"browser":"firefox","profileID":"abcd1234.default-release","displayName":"Firefox — default-release"}"#.utf8)
            let decoded = try JSONDecoder().decode(BrowserProfile.self, from: legacy)
            t.expectEqual(decoded, firefox, "JSON without needsFullDiskAccess decodes")
            t.expect(!decoded.needsFullDiskAccess)
            let flagged = BrowserProfile(browser: .chrome, profileID: "Default", displayName: "Google Chrome — Default", needsFullDiskAccess: true)
            let roundTrip = try JSONDecoder().decode([BrowserProfile].self, from: JSONEncoder().encode([flagged, decoded]))
            t.expectEqual(roundTrip, [flagged, decoded], "round trip keeps the flag")
            t.expectEqual(flagged.id, "chrome:Default", "id without the flag")
            t.expectThrows("missing required key", {
                _ = try JSONDecoder().decode(BrowserProfile.self, from: Data(#"{"browser":"chrome","displayName":"x"}"#.utf8))
            })
            let identity = StoreRules.geminiCredentialIdentity(source: "browser", accountIndex: 1, browserProfileID: "firefox:./default")
            t.expectEqual(identity, "browser|1|firefox:./default")
            t.expectEqual(StoreRules.credential(ofIdentity: identity), "browser|firefox:./default", "alias survives identity parsing")
        }
    }
}
