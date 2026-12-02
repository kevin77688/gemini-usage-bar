import Foundation

/// A Chromium-family browser on macOS (DESIGN.md §3.2).
struct ChromiumBrowser: Sendable {
    let kind: BrowserKind
    /// Profile root relative to `~/Library/Application Support`.
    let supportPath: String
    /// Generic-password item holding the cookie encryption password.
    let safeStorageService: String
    let safeStorageAccount: String

    static let all: [ChromiumBrowser] = [
        ChromiumBrowser(kind: .chrome, supportPath: "Google/Chrome", safeStorageService: "Chrome Safe Storage", safeStorageAccount: "Chrome"),
        ChromiumBrowser(kind: .arc, supportPath: "Arc/User Data", safeStorageService: "Arc Safe Storage", safeStorageAccount: "Arc"),
        ChromiumBrowser(kind: .brave, supportPath: "BraveSoftware/Brave-Browser", safeStorageService: "Brave Safe Storage", safeStorageAccount: "Brave"),
        ChromiumBrowser(kind: .edge, supportPath: "Microsoft Edge", safeStorageService: "Microsoft Edge Safe Storage", safeStorageAccount: "Microsoft Edge"),
        ChromiumBrowser(kind: .chromium, supportPath: "Chromium", safeStorageService: "Chromium Safe Storage", safeStorageAccount: "Chromium"),
        ChromiumBrowser(kind: .vivaldi, supportPath: "Vivaldi", safeStorageService: "Vivaldi Safe Storage", safeStorageAccount: "Vivaldi"),
        ChromiumBrowser(kind: .opera, supportPath: "com.operasoftware.Opera", safeStorageService: "Opera Safe Storage", safeStorageAccount: "Opera"),
    ]

    static func lookup(_ kind: BrowserKind) -> ChromiumBrowser? {
        all.first { $0.kind == kind }
    }

    func root(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(supportPath, isDirectory: true)
    }
}

/// Profile discovery: filesystem + `Local State` only, never the Keychain.
enum ChromiumProfiles {
    private static let excludedDirectories: Set<String> = ["System Profile", "Guest Profile"]

    static func discover(_ browser: ChromiumBrowser, home: URL) -> [BrowserProfile] {
        let root = browser.root(home: home)
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return [] }

        let names = profileNames(root: root)
        var candidates = Set(names.keys)
        candidates.insert("Default")
        for entry in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] where isNumberedProfile(entry) {
            candidates.insert(entry)
        }
        candidates.subtract(excludedDirectories)

        let profileIDs = candidates
            .filter { isSafeDirectoryName($0) && cookieDatabase(root: root, profileID: $0) != nil }
            .sorted(by: profileOrder)
        return profileIDs.map { id in
            let name = names[id].flatMap { $0.isEmpty ? nil : $0 }
            let label = name.map { "\(browser.kind.displayName) — \($0) (\(id))" } ?? "\(browser.kind.displayName) — \(id)"
            return BrowserProfile(browser: browser.kind, profileID: id, displayName: label)
        }
    }

    /// The live cookie database of a profile: `<profile>/Cookies` or `<profile>/Network/Cookies`
    /// (newest wins when both exist). Opera-style single-profile installs keep `Cookies` in the root,
    /// which is exposed as "Default".
    static func cookieDatabase(root: URL, profileID: String) -> URL? {
        guard isSafeDirectoryName(profileID) else { return nil }
        let profile = root.appendingPathComponent(profileID, isDirectory: true)
        if let database = newestExisting([
            profile.appendingPathComponent("Network/Cookies"),
            profile.appendingPathComponent("Cookies"),
        ]) {
            return database
        }
        guard profileID == "Default" else { return nil }
        return newestExisting([
            root.appendingPathComponent("Network/Cookies"),
            root.appendingPathComponent("Cookies"),
        ])
    }

    /// `profile.info_cache.<dir>.name` from `Local State`.
    static func profileNames(root: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = json["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any]
        else { return [:] }
        var names: [String: String] = [:]
        for (directory, info) in cache {
            let name = (info as? [String: Any])?["name"] as? String
            names[directory] = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return names
    }

    static func isNumberedProfile(_ name: String) -> Bool {
        guard name.hasPrefix("Profile ") else { return false }
        let number = name.dropFirst("Profile ".count)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A single path component (profile IDs come from settings; never allow traversal).
    static func isSafeDirectoryName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// "Default" first, then "Profile N" numerically, then everything else alphabetically.
    static func profileOrder(_ lhs: String, _ rhs: String) -> Bool {
        func rank(_ name: String) -> (Int, Int) {
            if name == "Default" { return (0, 0) }
            if isNumberedProfile(name) { return (1, Int(name.dropFirst("Profile ".count)) ?? Int.max) }
            return (2, 0)
        }
        let left = rank(lhs)
        let right = rank(rhs)
        if left != right { return left < right }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static func newestExisting(_ urls: [URL]) -> URL? {
        let fileManager = FileManager.default
        let existing = urls.filter { fileManager.fileExists(atPath: $0.path) }
        return existing.max { lhs, rhs in
            modificationDate(lhs) < modificationDate(rhs)
        }
    }

    private static func modificationDate(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }
}

/// Reads one Chromium profile's cookie database (from a private copy).
struct ChromiumCookieReader {
    let browser: ChromiumBrowser
    let keys: ChromiumKeyStore

    /// Seconds between 1601-01-01 (Chromium time origin) and 1970-01-01.
    static let windowsToUnixEpochSeconds: Double = 11_644_473_600

    static func date(fromChromiumTime microseconds: Int64) -> Date? {
        guard microseconds > 0 else { return nil }
        // Split before converting: current timestamps exceed 2^53 µs, Double's exact integer range.
        let seconds = Double(microseconds / 1_000_000) - windowsToUnixEpochSeconds
        return Date(timeIntervalSince1970: seconds + Double(microseconds % 1_000_000) / 1_000_000)
    }

    func cookies(home: URL, profileID: String, filter: CookieDomainFilter, temporaryRoot: URL) throws -> [BrowserCookie] {
        let root = browser.root(home: home)
        guard let database = ChromiumProfiles.cookieDatabase(root: root, profileID: profileID) else {
            throw UsageError.other("No cookie database found for \(browser.kind.displayName) profile “\(profileID)”. Open the browser once, then try again.")
        }
        return try CookieDatabaseSnapshot.withPrivateCopy(of: database, temporaryRoot: temporaryRoot, browserName: browser.kind.displayName) { copy in
            try read(copy: copy, filter: filter)
        }
    }

    func read(copy: URL, filter: CookieDomainFilter) throws -> [BrowserCookie] {
        let db = try SQLiteReader.openCopy(at: copy)
        let tables = try db.tableNames()
        guard tables.contains("cookies") else {
            throw UsageError.other("\(browser.kind.displayName)'s cookie database has an unknown format.")
        }
        var version = 0
        if tables.contains("meta") {
            try db.forEachRow("SELECT value FROM meta WHERE key = 'version'") { version = Int($0.int64(0)) }
        }

        let columns = try db.columns(of: "cookies")
        guard columns.contains("host_key"), columns.contains("name") else {
            throw UsageError.other("\(browser.kind.displayName)'s cookie database has an unknown format.")
        }
        func column(_ names: [String], fallback: String) -> String {
            names.first(where: columns.contains) ?? fallback
        }
        let select = [
            "host_key",
            "name",
            column(["value"], fallback: "''"),
            column(["encrypted_value"], fallback: "X''"),
            column(["path"], fallback: "'/'"),
            column(["expires_utc"], fallback: "0"),
            column(["is_secure", "secure"], fallback: "0"),
            column(["is_httponly", "httponly"], fallback: "0"),
            column(["has_expires"], fallback: "1"),
            column(["top_frame_site_key"], fallback: "''"), // absent before partitioned cookies (CHIPS)
        ].joined(separator: ", ")
        let order = columns.contains("creation_utc") ? " ORDER BY creation_utc" : ""
        let sql = "SELECT \(select) FROM cookies\(order)"

        var cookies: [BrowserCookie] = []
        var encryptedCount = 0
        var decryptedCount = 0
        var key: Data?
        try db.forEachRow(sql) { row in
            let host = row.text(0)
            guard filter.matches(host) else { return }
            // Partitioned (CHIPS) cookies were set inside another top-level site; they never apply
            // to a first-party request (the Firefox reader skips them the same way).
            guard row.text(9).isEmpty else { return }
            let name = row.text(1)
            var value = row.text(2)
            if value.isEmpty {
                let blob = row.blob(3)
                if !blob.isEmpty {
                    encryptedCount += 1
                    let aesKey: Data
                    if let key {
                        aesKey = key
                    } else {
                        aesKey = try keys.key(for: browser)
                        key = aesKey
                    }
                    guard let plain = ChromiumCookieCrypto.decryptCookieValue(blob, key: aesKey, databaseVersion: version) else {
                        return
                    }
                    decryptedCount += 1
                    value = plain
                }
            }
            let hasExpiry = row.int64(8) != 0
            cookies.append(BrowserCookie(
                domain: host,
                name: name,
                value: value,
                path: CookieMatching.effectivePath(row.text(4)),
                expires: hasExpiry ? Self.date(fromChromiumTime: row.int64(5)) : nil,
                isSecure: row.int64(6) != 0,
                isHTTPOnly: row.int64(7) != 0
            ))
        }

        if encryptedCount > 0, decryptedCount == 0 {
            keys.invalidate(browser.kind)
            throw UsageError.keychain(
                "Couldn't decrypt \(browser.kind.displayName) cookies with the “\(browser.safeStorageService)” Keychain item. Quit and reopen \(browser.kind.displayName), then try again."
            )
        }
        return cookies
    }
}
