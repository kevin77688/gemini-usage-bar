import Darwin
import Foundation

/// Safari's `Cookies.binarycookies` (DESIGN.md §3.2).
///
/// File: magic "cook", page count (UInt32 BE), page sizes (UInt32 BE each), pages, then a checksum
/// and footer (ignored). Page: header 00 00 01 00, cookie count (UInt32 LE), cookie offsets from the
/// page start (UInt32 LE), 4-byte footer, cookies. Cookie (all LE): size, unknown, flags (1 secure,
/// 4 httpOnly), unknown, domain/name/path/value offsets from the cookie start, 8 bytes end marker,
/// expiry and creation (Float64, seconds since 2001-01-01), then NUL-terminated strings.
enum SafariBinaryCookies {
    static let permissionMessage =
        "Allow Full Disk Access for GeminiUsageBar in System Settings → Privacy & Security to read Safari cookies. "
            + CookieFileErrors.fullDiskAccessRegrantHint

    private static let cookieHeaderSize = 56
    private static let pageMagic: [UInt8] = [0x00, 0x00, 0x01, 0x00]
    private static let secureFlag: UInt32 = 0x1
    private static let httpOnlyFlag: UInt32 = 0x4

    // MARK: Files

    /// Sandboxed Safari first, then the legacy location.
    static func candidateFiles(home: URL) -> [URL] {
        [
            home.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
            home.appendingPathComponent("Library/Cookies/Cookies.binarycookies"),
        ]
    }

    /// True when a cookie file exists or is present but hidden behind Full Disk Access.
    /// Uses `stat` only — never opens the file.
    static func hasCookieStore(home: URL) -> Bool {
        candidateFiles(home: home).contains { CookieFileErrors.presence(of: $0) != .missing }
    }

    static func cookies(home: URL, filter: CookieDomainFilter) throws -> [BrowserCookie] {
        for url in candidateFiles(home: home) {
            guard let data = try readFile(url) else { continue }
            return try parse(data).filter { filter.matches($0.domain) }
        }
        throw UsageError.other("No Safari cookie file was found. Open Safari and sign in to Google first.")
    }

    /// File contents, nil when missing; `permissionDenied` when privacy settings block it.
    static func readFile(_ url: URL) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        if descriptor < 0 {
            let code = errno
            if code == EPERM || code == EACCES { throw UsageError.permissionDenied(permissionMessage) }
            if code == ENOENT || code == ENOTDIR { return nil }
            throw UsageError.other("Couldn't open Safari's cookie file (error \(code)).")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            return try handle.readToEnd() ?? Data()
        } catch {
            if CookieFileErrors.isPermissionError(error) { throw UsageError.permissionDenied(permissionMessage) }
            throw UsageError.other("Couldn't read Safari's cookie file.")
        }
    }

    // MARK: Parsing

    static func parse(_ data: Data) throws -> [BrowserCookie] {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, Array(bytes[0..<4]) == Array("cook".utf8) else {
            throw UsageError.other("Safari's cookie file has an unknown format.")
        }
        let pageCount = Int(readUInt32BE(bytes, 4))
        let tableEnd = 8 + pageCount * 4
        guard pageCount <= bytes.count / 4, tableEnd <= bytes.count else {
            throw UsageError.other("Safari's cookie file is damaged.")
        }
        var cookies: [BrowserCookie] = []
        var pageStart = tableEnd
        for index in 0..<pageCount {
            let size = Int(readUInt32BE(bytes, 8 + index * 4))
            guard size <= bytes.count - pageStart else {
                throw UsageError.other("Safari's cookie file is damaged.")
            }
            parsePage(bytes, start: pageStart, end: pageStart + size, into: &cookies)
            pageStart += size
        }
        return cookies
    }

    private static func parsePage(_ bytes: [UInt8], start: Int, end: Int, into cookies: inout [BrowserCookie]) {
        guard end - start >= 8, Array(bytes[start..<start + 4]) == pageMagic else { return }
        let count = Int(readUInt32LE(bytes, start + 4))
        guard count <= (end - start - 8) / 4 else { return }
        for index in 0..<count {
            let offset = Int(readUInt32LE(bytes, start + 8 + index * 4))
            guard offset < end - start, let cookie = parseCookie(bytes, start: start + offset, pageEnd: end) else { continue }
            cookies.append(cookie)
        }
    }

    private static func parseCookie(_ bytes: [UInt8], start: Int, pageEnd: Int) -> BrowserCookie? {
        guard pageEnd - start >= cookieHeaderSize else { return nil }
        let size = Int(readUInt32LE(bytes, start))
        guard size >= cookieHeaderSize, size <= pageEnd - start else { return nil }
        let end = start + size
        let flags = readUInt32LE(bytes, start + 8)

        func string(atFieldOffset field: Int) -> String? {
            let offset = Int(readUInt32LE(bytes, start + field))
            guard offset < size else { return nil }
            let from = start + offset
            guard let terminator = bytes[from..<end].firstIndex(of: 0) else { return nil }
            return String(decoding: bytes[from..<terminator], as: UTF8.self)
        }

        guard let domain = string(atFieldOffset: 16),
              let name = string(atFieldOffset: 20),
              let path = string(atFieldOffset: 24),
              let value = string(atFieldOffset: 28),
              !domain.isEmpty, !name.isEmpty
        else { return nil }

        let expiry = readFloat64LE(bytes, start + 40)
        return BrowserCookie(
            domain: domain,
            name: name,
            value: value,
            path: CookieMatching.effectivePath(path),
            expires: expiry.isFinite && expiry > 0 ? Date(timeIntervalSinceReferenceDate: expiry) : nil,
            isSecure: flags & secureFlag != 0,
            isHTTPOnly: flags & httpOnlyFlag != 0
        )
    }

    // MARK: Byte helpers (callers guarantee bounds)

    private static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func readFloat64LE(_ bytes: [UInt8], _ offset: Int) -> Double {
        let bits = bytes[offset..<offset + 8].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Double(bitPattern: bits)
    }
}
