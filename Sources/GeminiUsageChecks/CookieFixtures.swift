import CommonCrypto
import Foundation
import SQLite3

// Synthetic browser profiles for CookieChecks. Every value here is fake; nothing reads or writes
// the real home directory, browser data or Keychain.

/// A throwaway directory: `home/` is the fake home folder, `tmp/` the importer's temp root.
final class CookieScratch {
    let root: URL
    let home: URL
    let tmp: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GeminiUsageChecks-cookies-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        tmp = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    /// `home/<relative>` with its parent folders created.
    func homeFile(_ relative: String) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func write(_ data: Data, to relative: String) throws -> URL {
        let url = try homeFile(relative)
        try data.write(to: url)
        return url
    }

    func write(_ text: String, to relative: String) throws {
        try write(Data(text.utf8), to: relative)
    }

    /// Entries left in the importer's temp root (must be empty after every read).
    func leftoverTempEntries() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? ["<unreadable>"]
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Simulates macOS 27's privacy protection of browser data folders with file modes: a folder or
/// file at mode 000 fails to open with EACCES, which the importer treats like the EPERM macOS
/// returns without Full Disk Access. Without effect for root, so callers skip when `geteuid() == 0`.
enum ProtectedPaths {
    /// Sets `mode` on each of `urls` in order and returns the closure that restores the original
    /// modes in reverse order. Call it in a `defer`, so the scratch folder can always be removed.
    static func lock(_ urls: [URL], mode: mode_t = 0) -> () -> Void {
        let original = urls.map { url -> (URL, mode_t) in
            var info = stat()
            _ = stat(url.path, &info)
            return (url, info.st_mode & 0o7777)
        }
        for url in urls { _ = chmod(url.path, mode) }
        return {
            for (url, mode) in original.reversed() { _ = chmod(url.path, mode) }
        }
    }
}

/// Thread-safe log of what the injected Safe Storage closure saw (it runs inside `cookies(for:)`).
final class CookieLookupLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lookups: [String] = []
    private var notes: [String] = []

    func record(_ lookup: String, note: String? = nil) {
        lock.lock()
        lookups.append(lookup)
        if let note { notes.append(note) }
        lock.unlock()
    }

    var entries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lookups
    }

    var observations: [String] {
        lock.lock()
        defer { lock.unlock() }
        return notes
    }

    /// "<count> dir(s) <octal mode> [files]" for the importer temp root, taken mid-read.
    static func describeTempRoot(_ root: URL) -> String {
        let fileManager = FileManager.default
        let entries = ((try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        guard entries.count == 1, let only = entries.first else { return "\(entries.count) entries" }
        let directory = root.appendingPathComponent(only)
        let mode = ((try? fileManager.attributesOfItem(atPath: directory.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
        let files = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        let prefixOK = only.hasPrefix("GeminiUsageBar-cookies-")
        return "1 dir \(String(mode, radix: 8)) prefix:\(prefixOK) \(files)"
    }
}

// MARK: - Chromium "v10" encryption (independent of GeminiUsageCore's decryptor)

enum CookieCryptoFixture {
    static func pbkdf2Key(_ input: String) -> Data {
        let inputBytes = Array(input.utf8).map { CChar(bitPattern: $0) }
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: 16)
        let keyCount = key.count
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), inputBytes, inputBytes.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, keyCount
        )
        precondition(status == Int32(kCCSuccess))
        return Data(key)
    }

    static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            _ = CC_SHA256(raw.baseAddress, CC_LONG(raw.count), &digest)
        }
        return Data(digest)
    }

    static func aes128CBCEncrypt(_ plaintext: Data, key: Data) -> Data {
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        let capacity = plaintext.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var produced = 0
        let status = key.withUnsafeBytes { keyBytes in
            plaintext.withUnsafeBytes { plainBytes in
                CCCrypt(
                    CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    keyBytes.baseAddress, keyBytes.count, iv,
                    plainBytes.baseAddress, plainBytes.count,
                    &output, capacity, &produced
                )
            }
        }
        precondition(status == CCCryptorStatus(kCCSuccess))
        return Data(output.prefix(produced))
    }

    /// `encrypted_value` as Chromium on macOS writes it: "v10" + AES(SHA-256(host_key) [v24+] + value).
    static func chromiumEncryptedValue(_ value: String, hostKey: String, storageInput: String, databaseVersion: Int) -> Data {
        var plaintext = Data()
        if databaseVersion >= 24 { plaintext.append(sha256(Data(hostKey.utf8))) }
        plaintext.append(Data(value.utf8))
        return Data("v10".utf8) + aes128CBCEncrypt(plaintext, key: pbkdf2Key(storageInput))
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func data(hex: String) -> Data {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }
}

// MARK: - SQLite writer

enum CookieSQLValue {
    case int(Int64)
    case text(String)
    case blob(Data)
}

final class CookieSQLiteWriter {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: URL) throws {
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            throw Failure(description: "open \(path.lastPathComponent)")
        }
    }

    deinit { close() }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure(description: "exec failed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    func insert(_ sql: String, _ values: [CookieSQLValue]) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure(description: "prepare failed: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .int(let number):
                sqlite3_bind_int64(statement, index, number)
            case .text(let text):
                sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .blob(let data):
                _ = data.withUnsafeBytes { raw in
                    sqlite3_bind_blob(statement, index, raw.baseAddress, Int32(raw.count), Self.transient)
                }
            }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw Failure(description: "insert failed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }
}

// MARK: - Chromium / Firefox databases

enum CookieDatabaseFixture {
    struct ChromiumRow {
        var host: String
        var name: String
        var value: String = ""
        var encrypted: Data = Data()
        var path: String = "/"
        var expires: Date?
        var secure = true
        var httpOnly = false
        var created: Int64
        /// Partition key of a partitioned (CHIPS) cookie, e.g. "https://example.com"; "" = unpartitioned.
        var topFrameSiteKey = ""
        /// Set below a frame that is cross-site to the top-level page (partitioned cookies only).
        var hasCrossSiteAncestor = false
    }

    enum ChromiumLayout {
        /// `chromiumSchema`.
        case current
        /// `chromiumSchemaWithoutCrossSiteBit`.
        case withoutCrossSiteBit
        /// `legacyChromiumSchema`.
        case legacy
    }

    /// Chromium time: microseconds since 1601-01-01.
    static func chromiumTime(_ date: Date) -> Int64 {
        Int64(((date.timeIntervalSince1970 + 11_644_473_600) * 1_000_000).rounded())
    }

    /// Chromium's cookies schema as of DB version 24 (Chrome 130+).
    static let chromiumSchema = """
        CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
        CREATE TABLE cookies(creation_utc INTEGER NOT NULL,host_key TEXT NOT NULL,top_frame_site_key TEXT NOT NULL,\
        name TEXT NOT NULL,value TEXT NOT NULL,encrypted_value BLOB NOT NULL,path TEXT NOT NULL,expires_utc INTEGER NOT NULL,\
        is_secure INTEGER NOT NULL,is_httponly INTEGER NOT NULL,last_access_utc INTEGER NOT NULL,has_expires INTEGER NOT NULL,\
        is_persistent INTEGER NOT NULL,priority INTEGER NOT NULL,samesite INTEGER NOT NULL,source_scheme INTEGER NOT NULL,\
        source_port INTEGER NOT NULL,last_update_utc INTEGER NOT NULL,source_type INTEGER NOT NULL,\
        has_cross_site_ancestor INTEGER NOT NULL);
        CREATE UNIQUE INDEX cookies_unique_index ON cookies(host_key, top_frame_site_key, has_cross_site_ancestor, name, path, source_scheme, source_port);
        """

    /// The layout from before `has_cross_site_ancestor` (and `source_type`): partitioned cookies
    /// keyed by the top-level site alone.
    static let chromiumSchemaWithoutCrossSiteBit = """
        CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
        CREATE TABLE cookies(creation_utc INTEGER NOT NULL,host_key TEXT NOT NULL,top_frame_site_key TEXT NOT NULL,\
        name TEXT NOT NULL,value TEXT NOT NULL,encrypted_value BLOB NOT NULL,path TEXT NOT NULL,expires_utc INTEGER NOT NULL,\
        is_secure INTEGER NOT NULL,is_httponly INTEGER NOT NULL,last_access_utc INTEGER NOT NULL,has_expires INTEGER NOT NULL,\
        is_persistent INTEGER NOT NULL,priority INTEGER NOT NULL,samesite INTEGER NOT NULL,source_scheme INTEGER NOT NULL,\
        source_port INTEGER NOT NULL,last_update_utc INTEGER NOT NULL);
        CREATE UNIQUE INDEX cookies_unique_index ON cookies(host_key, top_frame_site_key, name, path, source_scheme, source_port);
        """

    /// Pre-2018 layout (`secure`/`httponly`, no `has_expires`) to exercise column fallbacks.
    static let legacyChromiumSchema = """
        CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
        CREATE TABLE cookies(creation_utc INTEGER NOT NULL UNIQUE PRIMARY KEY,host_key TEXT NOT NULL,name TEXT NOT NULL,\
        value TEXT NOT NULL,path TEXT NOT NULL,expires_utc INTEGER NOT NULL,secure INTEGER NOT NULL,httponly INTEGER NOT NULL,\
        last_access_utc INTEGER NOT NULL,priority INTEGER NOT NULL DEFAULT 1,encrypted_value BLOB DEFAULT '');
        """

    static func insertChromium(_ row: ChromiumRow, into writer: CookieSQLiteWriter, layout: ChromiumLayout = .current) throws {
        let expires = row.expires.map(chromiumTime) ?? 0
        if layout == .legacy {
            try writer.insert(
                "INSERT INTO cookies(creation_utc,host_key,name,value,path,expires_utc,secure,httponly,last_access_utc,encrypted_value) VALUES(?,?,?,?,?,?,?,?,?,?)",
                [.int(row.created), .text(row.host), .text(row.name), .text(row.value), .text(row.path), .int(expires),
                 .int(row.secure ? 1 : 0), .int(row.httpOnly ? 1 : 0), .int(row.created), .blob(row.encrypted)]
            )
            return
        }
        var columns = """
            creation_utc,host_key,top_frame_site_key,name,value,encrypted_value,path,expires_utc,is_secure,\
            is_httponly,last_access_utc,has_expires,is_persistent,priority,samesite,source_scheme,source_port,last_update_utc
            """
        var values = "?,?,?,?,?,?,?,?,?,?,?,?,?,1,-1,2,443,?"
        var bindings: [CookieSQLValue] = [
            .int(row.created), .text(row.host), .text(row.topFrameSiteKey), .text(row.name), .text(row.value), .blob(row.encrypted), .text(row.path),
            .int(expires), .int(row.secure ? 1 : 0), .int(row.httpOnly ? 1 : 0), .int(row.created),
            .int(row.expires == nil ? 0 : 1), .int(row.expires == nil ? 0 : 1), .int(row.created),
        ]
        if layout == .current {
            columns += ",source_type,has_cross_site_ancestor"
            values += ",0,?"
            bindings.append(.int(row.hasCrossSiteAncestor ? 1 : 0))
        }
        try writer.insert("INSERT INTO cookies(\(columns)) VALUES(\(values))", bindings)
    }

    /// Firefox's moz_cookies schema (v14+).
    static let firefoxSchema = """
        CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,\
        host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,\
        inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, rawSameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,\
        isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
        """

    struct FirefoxRow {
        var host: String
        var name: String
        var value: String
        var path: String = "/"
        var expiry: Int64
        var secure = true
        var httpOnly = false
        var originAttributes = ""
        var created: Int64
    }

    static func insertFirefox(_ row: FirefoxRow, into writer: CookieSQLiteWriter) throws {
        try writer.insert(
            "INSERT INTO moz_cookies(originAttributes,name,value,host,path,expiry,lastAccessed,creationTime,isSecure,isHttpOnly) VALUES(?,?,?,?,?,?,?,?,?,?)",
            [.text(row.originAttributes), .text(row.name), .text(row.value), .text(row.host), .text(row.path),
             .int(row.expiry), .int(row.created), .int(row.created), .int(row.secure ? 1 : 0), .int(row.httpOnly ? 1 : 0)]
        )
    }

    /// Removes `-wal`/`-shm` siblings, leaving a WAL-mode file like one a browser closed cleanly.
    static func removeSidecars(of database: URL) {
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: database.path + suffix)
        }
    }
}

// MARK: - Safari Cookies.binarycookies

enum CookieBinaryCookiesFixture {
    struct Entry {
        var domain: String
        var name: String
        var path: String = "/"
        var value: String
        /// 1 = secure, 4 = httpOnly.
        var flags: UInt32
        var expiry: Date
        var created: Date
    }

    static func le32(_ value: Int) -> [UInt8] { le32(UInt32(value)) }

    static func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)]
    }

    static func be32(_ value: Int) -> [UInt8] { Array(le32(value).reversed()) }

    static func leDouble(_ value: Double) -> [UInt8] {
        let bits = value.bitPattern
        return (0..<8).map { UInt8((bits >> (8 * UInt64($0))) & 0xFF) }
    }

    /// One cookie record: 56-byte header then NUL-terminated domain, name, path, value.
    static func record(_ entry: Entry) -> [UInt8] {
        let domain = Array(entry.domain.utf8) + [0]
        let name = Array(entry.name.utf8) + [0]
        let path = Array(entry.path.utf8) + [0]
        let value = Array(entry.value.utf8) + [0]
        let domainOffset = 56
        let nameOffset = domainOffset + domain.count
        let pathOffset = nameOffset + name.count
        let valueOffset = pathOffset + path.count
        let size = valueOffset + value.count

        var bytes: [UInt8] = []
        bytes += le32(size)
        bytes += le32(0)              // unknown / version
        bytes += le32(entry.flags)
        bytes += le32(0)              // unknown / has port
        bytes += le32(domainOffset)
        bytes += le32(nameOffset)
        bytes += le32(pathOffset)
        bytes += le32(valueOffset)
        bytes += [UInt8](repeating: 0, count: 8)  // end of header (comment offsets)
        bytes += leDouble(entry.expiry.timeIntervalSinceReferenceDate)
        bytes += leDouble(entry.created.timeIntervalSinceReferenceDate)
        precondition(bytes.count == 56)
        return bytes + domain + name + path + value
    }

    /// Page: 00 00 01 00, count (LE), offsets (LE, from page start), 00 00 00 00, records.
    static func page(_ entries: [Entry]) -> [UInt8] {
        let records = entries.map(record)
        var bytes: [UInt8] = [0x00, 0x00, 0x01, 0x00] + le32(records.count)
        var offset = 4 + 4 + 4 * records.count + 4
        for record in records {
            bytes += le32(offset)
            offset += record.count
        }
        bytes += [0, 0, 0, 0]
        for record in records { bytes += record }
        return bytes
    }

    /// File: "cook", page count (BE), page sizes (BE), pages, checksum, footer.
    static func file(pages: [[Entry]]) -> Data {
        let pageBytes = pages.map(page)
        var bytes = Array("cook".utf8) + be32(pageBytes.count)
        for page in pageBytes { bytes += be32(page.count) }
        for page in pageBytes { bytes += page }
        bytes += [0, 0, 0, 0, 0, 0, 0, 0]                          // checksum (not validated)
        bytes += [0x07, 0x17, 0x20, 0x05, 0x00, 0x00, 0x00, 0x4B]  // footer
        return Data(bytes)
    }
}
