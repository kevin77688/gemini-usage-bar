import Foundation

/// Firefox profiles (`profiles.ini` + `Profiles/*`) and `cookies.sqlite` reading.
enum FirefoxCookieReader {
    struct Profile {
        var id: String
        var name: String
        var directory: URL
        var rank: Int
    }

    static func root(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Firefox", isDirectory: true)
    }

    static func profilesDirectory(home: URL) -> URL {
        root(home: home).appendingPathComponent("Profiles", isDirectory: true)
    }

    // MARK: Discovery (filesystem + profiles.ini only)

    /// Profile ID of "the profile Firefox opens by default", listed while macOS privacy protection
    /// hides which profiles exist and resolved to `discover(home:).first` whenever cookies are read,
    /// so a selection made before Full Disk Access keeps working once it is granted. Never resolved
    /// while discovery is protected (`isProtected`): without `profiles.ini` the first folder found
    /// may be another profile, so reading it fails with Full Disk Access advice instead.
    ///
    /// It can never name a real profile: real IDs are a folder name, a path relative to `Profiles/`
    /// taken from a standardized URL (never a "." component) or an absolute path. It is matched
    /// as a whole and never used as a path, and `directory(forProfileID:)` refuses every other ID
    /// with a "." or ".." component, so "./default/../x" can't reach anything.
    static let defaultProfileAlias = "./default"

    /// "Firefox — default profile"
    static let defaultProfileLabel = "\(BrowserKind.firefox.displayName) — default profile"

    /// The discovered profiles. While discovery is protected (`isProtected`) it can't be trusted
    /// and usually finds nothing: the `defaultProfileAlias` placeholder comes first and every
    /// profile is flagged `needsFullDiskAccess`.
    static func availableProfiles(home: URL) -> [BrowserProfile] {
        let profiles = discover(home: home)
        let protected = isProtected(home: home)
        var nameCounts: [String: Int] = [:]
        for profile in profiles { nameCounts[profile.name, default: 0] += 1 }
        let found = profiles.map { profile in
            let label = (nameCounts[profile.name] ?? 0) > 1 ? "\(profile.name) (\(profile.id))" : profile.name
            return BrowserProfile(
                browser: .firefox,
                profileID: profile.id,
                displayName: "\(BrowserKind.firefox.displayName) — \(label)",
                needsFullDiskAccess: protected
            )
        }
        guard protected else { return found }
        let placeholder = BrowserProfile(browser: .firefox, profileID: defaultProfileAlias, displayName: defaultProfileLabel, needsFullDiskAccess: true)
        return [placeholder] + found
    }

    /// True when Firefox is installed (its folder exists, or can't even be looked at) but
    /// `profiles.ini` or `Profiles/` can't be read (EPERM/EACCES): macOS 27 protecting other apps'
    /// data from an app without Full Disk Access, or file modes.
    static func isProtected(home: URL) -> Bool {
        guard CookieFileErrors.presence(of: root(home: home)) != .missing else { return false }
        return CookieFileErrors.readability(of: root(home: home).appendingPathComponent("profiles.ini")) == .protected
            || CookieFileErrors.readability(of: profilesDirectory(home: home)) == .protected
    }

    /// Profiles that have a `cookies.sqlite`, install defaults first, then `Default=1`, then the rest
    /// in `profiles.ini` order, then unlisted folders alphabetically.
    static func discover(home: URL) -> [Profile] {
        let fileManager = FileManager.default
        let firefoxRoot = root(home: home)
        let profilesDir = profilesDirectory(home: home)
        var found: [Profile] = []
        var seen = Set<String>()

        func add(id: String, name: String, directory: URL, rank: Int) {
            guard !seen.contains(id),
                  fileManager.fileExists(atPath: directory.appendingPathComponent("cookies.sqlite").path)
            else { return }
            seen.insert(id)
            found.append(Profile(id: id, name: name, directory: directory, rank: rank))
        }

        let sections = iniSections(at: firefoxRoot.appendingPathComponent("profiles.ini"))
        let installDefaults = Set(sections.filter { $0.name.hasPrefix("Install") }.compactMap { $0.values["Default"] })
        for section in sections where section.name.hasPrefix("Profile") {
            guard let path = section.values["Path"], !path.isEmpty else { continue }
            let isRelative = section.values["IsRelative"] != "0"
            let directory = isRelative
                ? firefoxRoot.appendingPathComponent(path, isDirectory: true)
                : URL(fileURLWithPath: path, isDirectory: true)
            let id = profileID(for: directory, profilesDir: profilesDir)
            let rank = installDefaults.contains(path) ? 0 : (section.values["Default"] == "1" ? 1 : 2)
            let name = section.values["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? folderDisplayName(directory.lastPathComponent)
            add(id: id, name: name, directory: directory, rank: rank)
        }
        let folders = ((try? fileManager.contentsOfDirectory(atPath: profilesDir.path)) ?? []).sorted()
        for folder in folders where !folder.hasPrefix(".") {
            let directory = profilesDir.appendingPathComponent(folder, isDirectory: true)
            add(id: folder, name: folderDisplayName(folder), directory: directory, rank: 3)
        }
        // Stable: equal ranks keep discovery order.
        return found.enumerated()
            .sorted { $0.element.rank != $1.element.rank ? $0.element.rank < $1.element.rank : $0.offset < $1.offset }
            .map(\.element)
    }

    /// Path relative to `Profiles/` when inside it, else the absolute path.
    static func profileID(for directory: URL, profilesDir: URL) -> String {
        let path = directory.standardizedFileURL.path
        let base = profilesDir.standardizedFileURL.path + "/"
        if path.hasPrefix(base), path.count > base.count {
            return String(path.dropFirst(base.count))
        }
        return path
    }

    /// "abcd1234.default-release" → "default-release".
    static func folderDisplayName(_ folder: String) -> String {
        guard let dot = folder.firstIndex(of: "."), folder.index(after: dot) < folder.endIndex else { return folder }
        return String(folder[folder.index(after: dot)...])
    }

    /// Resolves a stored profile ID. `defaultProfileAlias` is the first discovered profile; relative
    /// IDs may not escape `Profiles/`; absolute IDs must be listed in profiles.ini.
    static func directory(forProfileID id: String, home: URL) -> URL? {
        guard isWellFormedProfileID(id) else { return nil }
        if id == defaultProfileAlias {
            return discover(home: home).first?.directory
        }
        if id.hasPrefix("/") {
            return discover(home: home).first { $0.id == id }?.directory
        }
        return profilesDirectory(home: home).appendingPathComponent(id, isDirectory: true)
    }

    /// The alias, an absolute path, or a path relative to `Profiles/` without "." or ".."
    /// components (so it can't escape `Profiles/`).
    static func isWellFormedProfileID(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains("\0") else { return false }
        if id == defaultProfileAlias || id.hasPrefix("/") { return true }
        return !id.split(separator: "/").contains { $0 == ".." || $0 == "." }
    }

    struct INISection {
        var name: String
        var values: [String: String]
    }

    static func iniSections(at url: URL) -> [INISection] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parseINI(text)
    }

    static func parseINI(_ text: String) -> [INISection] {
        var sections: [INISection] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                sections.append(INISection(name: String(line.dropFirst().dropLast()), values: [:]))
                continue
            }
            guard !sections.isEmpty, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            sections[sections.count - 1].values[key] = value
        }
        return sections
    }

    // MARK: Reading

    /// Firefox has stored `expiry` in seconds; newer builds use milliseconds. Second-based values
    /// are far below 1e11 (year 5138), millisecond-based ones far above.
    static func date(fromFirefoxExpiry raw: Int64) -> Date? {
        guard raw > 0 else { return nil }
        let seconds = raw > 100_000_000_000 ? Double(raw) / 1000 : Double(raw)
        return Date(timeIntervalSince1970: seconds)
    }

    /// While privacy protection hides Firefox's profiles, every profile (the alias included) fails
    /// with Full Disk Access advice rather than "unknown profile" or "no cookie database".
    static func cookies(home: URL, profileID: String, filter: CookieDomainFilter, temporaryRoot: URL) throws -> [BrowserCookie] {
        let name = BrowserKind.firefox.displayName
        guard isWellFormedProfileID(profileID) else {
            throw UsageError.other("Unknown Firefox profile “\(profileID)”.")
        }
        // Which profile Firefox opens by default is only known from profiles.ini: never guess it.
        if profileID == defaultProfileAlias, isProtected(home: home) {
            throw CookieFileErrors.fullDiskAccessDenied(reading: "\(name)'s profiles")
        }
        guard let directory = directory(forProfileID: profileID, home: home) else {
            if isProtected(home: home) {
                throw CookieFileErrors.fullDiskAccessDenied(reading: "\(name)'s profiles")
            }
            if profileID == defaultProfileAlias {
                throw UsageError.other("No Firefox profile with cookies was found. Open Firefox once, then try again.")
            }
            throw UsageError.other("Unknown Firefox profile “\(profileID)”.")
        }
        let database = directory.appendingPathComponent("cookies.sqlite")
        switch CookieFileErrors.presence(of: database) {
        case .present:
            break
        case .protected:
            throw CookieFileErrors.fullDiskAccessDenied(reading: "\(name)'s cookie file")
        case .missing:
            if isProtected(home: home) {
                throw CookieFileErrors.fullDiskAccessDenied(reading: "\(name)'s profiles")
            }
            throw UsageError.other("No cookie database found for Firefox profile “\(profileID)”. Open Firefox once, then try again.")
        }
        return try CookieDatabaseSnapshot.withPrivateCopy(of: database, temporaryRoot: temporaryRoot, browserName: name) { copy in
            try read(copy: copy, filter: filter)
        }
    }

    static func read(copy: URL, filter: CookieDomainFilter) throws -> [BrowserCookie] {
        let db = try SQLiteReader.openCopy(at: copy)
        guard try db.tableNames().contains("moz_cookies") else {
            throw UsageError.other("Firefox's cookie database has an unknown format.")
        }
        let columns = try db.columns(of: "moz_cookies")
        guard columns.contains("host"), columns.contains("name") else {
            throw UsageError.other("Firefox's cookie database has an unknown format.")
        }
        func column(_ name: String, fallback: String) -> String {
            columns.contains(name) ? name : fallback
        }
        let select = [
            "host",
            "name",
            column("value", fallback: "''"),
            column("path", fallback: "'/'"),
            column("expiry", fallback: "0"),
            column("isSecure", fallback: "0"),
            column("isHttpOnly", fallback: "0"),
            column("originAttributes", fallback: "''"),
        ].joined(separator: ", ")
        let order = columns.contains("creationTime") ? " ORDER BY creationTime" : ""

        var defaultContext: [BrowserCookie] = []
        var containers: [BrowserCookie] = []
        try db.forEachRow("SELECT \(select) FROM moz_cookies\(order)") { row in
            let host = row.text(0)
            guard filter.matches(host) else { return }
            let attributes = row.text(7)
            // Private-window cookies never apply. Partitioned ones (Total Cookie Protection, CHIPS)
            // are dropped too, although a CHIPS cookie partitioned under its own site would go out
            // with a top-level request: unlike the Chromium reader, this one doesn't parse the
            // partition key.
            if attributes.contains("partitionKey=") || attributes.contains("privateBrowsingId=") { return }
            let cookie = BrowserCookie(
                domain: host,
                name: row.text(1),
                value: row.text(2),
                path: CookieMatching.effectivePath(row.text(3)),
                expires: date(fromFirefoxExpiry: row.int64(4)),
                isSecure: row.int64(5) != 0,
                isHTTPOnly: row.int64(6) != 0
            )
            if attributes.isEmpty { defaultContext.append(cookie) } else { containers.append(cookie) }
        }
        // Default-container cookies first so they win de-duplication in CookieHeaderBuilder.
        return defaultContext + containers
    }
}
