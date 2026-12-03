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

    /// Profiles with a cookie database. While the browser's folder is protected (it exists but
    /// can't be listed, or `Local State` can't be read: macOS 27 without Full Disk Access) every
    /// profile found is flagged `needsFullDiskAccess`, and "Default" is listed even when its
    /// cookie file can't be looked at, so the browser doesn't silently vanish — unless `stat`
    /// reports Default missing outright (a folder an uninstalled browser left behind).
    static func discover(_ browser: ChromiumBrowser, home: URL) -> [BrowserProfile] {
        let root = browser.root(home: home)
        let fileManager = FileManager.default
        switch CookieFileErrors.presence(of: root) {
        case .missing:
            return []
        case .present:
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return [] }
        case .protected:
            break
        }
        let rootIsProtected = isProtected(root: root)

        let names = profileNames(root: root)
        var candidates = Set(names.keys)
        candidates.insert("Default")
        for entry in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] where isNumberedProfile(entry) {
            candidates.insert(entry)
        }
        candidates.subtract(excludedDirectories)

        var flagged = Set<String>()
        let profileIDs = candidates
            .filter { id in
                guard isSafeDirectoryName(id) else { return false }
                if cookieDatabase(root: root, profileID: id) != nil {
                    if rootIsProtected { flagged.insert(id) }
                    return true
                }
                // Hidden by privacy protection rather than absent.
                if (rootIsProtected && id == "Default" && defaultProfileMayExist(root: root))
                    || isProtectedProfileFolder(root: root, profileID: id) {
                    flagged.insert(id)
                    return true
                }
                return false
            }
            .sorted(by: profileOrder)
        return profileIDs.map { id in
            let name = names[id].flatMap { $0.isEmpty ? nil : $0 }
            let label = name.map { "\(browser.kind.displayName) — \($0) (\(id))" } ?? "\(browser.kind.displayName) — \(id)"
            return BrowserProfile(browser: browser.kind, profileID: id, displayName: label, needsFullDiskAccess: flagged.contains(id))
        }
    }

    /// The browser's folder exists but can't be listed, or its `Local State` exists but can't be
    /// read (EPERM/EACCES): profiles and their names can't be discovered.
    static func isProtected(root: URL) -> Bool {
        switch CookieFileErrors.presence(of: root) {
        case .missing: return false
        case .protected: return true
        case .present:
            return CookieFileErrors.readability(of: root) == .protected
                || CookieFileErrors.readability(of: root.appendingPathComponent("Local State")) == .protected
        }
    }

    /// In a protected `root`, a "Default" profile can't be ruled out: its folder or an Opera-style
    /// root-level cookie store exists, or `stat` is denied. macOS 27 still lets `stat` through for
    /// paths inside a protected folder, so only an outright ENOENT for all of them rules it out.
    static func defaultProfileMayExist(root: URL) -> Bool {
        [
            root.appendingPathComponent("Default", isDirectory: true),
            root.appendingPathComponent("Network/Cookies"),
            root.appendingPathComponent("Cookies"),
        ].contains { CookieFileErrors.presence(of: $0) != .missing }
    }

    /// A profile folder that exists (or can't be looked at) but can't be opened.
    static func isProtectedProfileFolder(root: URL, profileID: String) -> Bool {
        guard isSafeDirectoryName(profileID) else { return false }
        return CookieFileErrors.readability(of: root.appendingPathComponent(profileID, isDirectory: true)) == .protected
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

    /// Whether Chrome sends a partitioned (CHIPS) cookie with a top-level https request to the
    /// cookie's own domain, which is how imported cookies are used. Chrome sends a partitioned
    /// cookie only when the request's partition key equals the cookie's: the top-level site
    /// (`top_frame_site_key`) plus whether a cross-site frame sat in between. A top-level
    /// request's key is its own site with no cross-site ancestor, so a cookie partitioned under
    /// the site of its own host goes out with it: a google.com cookie keyed "https://google.com"
    /// that a google.com page (or a same-site frame in one) set is sent to gemini.google.com like
    /// an unpartitioned one. A cookie set while another site was the top-level page, or below a
    /// cross-site frame, never is.
    ///
    /// The key is a registrable domain (Chrome's schemeful site), so a cookie whose host lies under
    /// it shares that site with every host the cookie domain-matches. Databases from before the
    /// cross-site bit (partitions keyed by top-level site alone) read it as 0.
    static func isOwnSitePartition(_ partitionKey: String, hasCrossSiteAncestor: Bool, host: String) -> Bool {
        let scheme = "https://"
        let key = partitionKey.lowercased()
        guard !hasCrossSiteAncestor, key.hasPrefix(scheme) else { return false }
        let site = String(key.dropFirst(scheme.count))
        let domain = CookieMatching.normalizedDomain(host)
        return !site.isEmpty && (domain == site || domain.hasSuffix("." + site))
    }

    /// Protection (no Full Disk Access) fails with `permissionDenied` before the Keychain is asked:
    /// a database that can't be found because its folder is protected fails here, one that can't be
    /// copied fails in `withPrivateCopy`, and only `read` of a private copy requests the Safe
    /// Storage key.
    func cookies(home: URL, profileID: String, filter: CookieDomainFilter, temporaryRoot: URL) throws -> [BrowserCookie] {
        let root = browser.root(home: home)
        let name = browser.kind.displayName
        guard let database = ChromiumProfiles.cookieDatabase(root: root, profileID: profileID) else {
            if ChromiumProfiles.isSafeDirectoryName(profileID),
               ChromiumProfiles.isProtected(root: root) || ChromiumProfiles.isProtectedProfileFolder(root: root, profileID: profileID) {
                throw CookieFileErrors.fullDiskAccessDenied(reading: "\(name)'s profiles")
            }
            throw UsageError.other("No cookie database found for \(name) profile “\(profileID)”. Open the browser once, then try again.")
        }
        return try CookieDatabaseSnapshot.withPrivateCopy(of: database, temporaryRoot: temporaryRoot, browserName: name) { copy in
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
            // Absent while partitions were keyed by the top-level site alone.
            column(["has_cross_site_ancestor"], fallback: "0"),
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
            let partitionKey = row.text(9)
            let isPartitioned = !partitionKey.isEmpty
            if isPartitioned, !Self.isOwnSitePartition(partitionKey, hasCrossSiteAncestor: row.int64(10) != 0, host: host) {
                return
            }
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
            var cookie = BrowserCookie(
                domain: host,
                name: name,
                value: value,
                path: CookieMatching.effectivePath(row.text(4)),
                expires: hasExpiry ? Self.date(fromChromiumTime: row.int64(5)) : nil,
                isSecure: row.int64(6) != 0,
                isHTTPOnly: row.int64(7) != 0
            )
            cookie.isPartitioned = isPartitioned
            cookies.append(cookie)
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
