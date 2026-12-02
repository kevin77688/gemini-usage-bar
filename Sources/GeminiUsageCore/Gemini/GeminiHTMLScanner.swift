import Foundation

/// Byte-level helpers for the server-rendered /usage page (≈1 MB). Every marker is ASCII, so
/// scanning the UTF-8 bytes is safe and avoids regex backtracking over the whole document.
enum GeminiHTMLScanner {
    private static let scriptOpen = Array("<script".utf8)
    private static let scriptClose = Array("</script".utf8)
    private static let preloadAttribute = "data-bg3-relay-preload"
    private static let emailKey = Array("\"oPEP7c\"".utf8)

    // MARK: Relay preload blocks

    /// Bodies of every `<script …>` element carrying a `data-bg3-relay-preload` attribute, in
    /// document order. Attribute order, quoting style and case do not matter.
    static func relayPreloadBodies(in html: String) -> [Data] {
        let bytes = Array(html.utf8)
        var bodies: [Data] = []
        var cursor = 0
        while let open = find(scriptOpen, in: bytes, from: cursor, caseInsensitive: true) {
            let afterName = open + scriptOpen.count
            guard afterName < bytes.count else { break }
            let next = bytes[afterName]
            guard isSpace(next) || next == Byte.greaterThan || next == Byte.slash else {
                cursor = afterName // e.g. "<scripts"
                continue
            }
            guard let tag = scanStartTag(bytes, from: afterName),
                  let close = find(scriptClose, in: bytes, from: tag.end, caseInsensitive: true)
            else { break }
            if tag.attributeNames.contains(preloadAttribute) {
                bodies.append(Data(bytes[tag.end..<close]))
            }
            cursor = close + scriptClose.count
        }
        return bodies
    }

    private struct StartTag {
        var attributeNames: [String]
        /// Index just past the closing `>`.
        var end: Int
    }

    /// Scans attributes from just after the tag name to the `>` that closes the start tag,
    /// honouring quoted values (which may contain `>`).
    private static func scanStartTag(_ bytes: [UInt8], from start: Int) -> StartTag? {
        var names: [String] = []
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            if isSpace(byte) || byte == Byte.slash {
                index += 1
                continue
            }
            if byte == Byte.greaterThan {
                return StartTag(attributeNames: names, end: index + 1)
            }
            let nameStart = index
            while index < bytes.count,
                  !isSpace(bytes[index]),
                  bytes[index] != Byte.equals,
                  bytes[index] != Byte.greaterThan,
                  bytes[index] != Byte.slash {
                index += 1
            }
            if index == nameStart { // stray "="
                index += 1
                continue
            }
            names.append(String(decoding: bytes[nameStart..<index], as: UTF8.self).lowercased())

            var valueIndex = index
            while valueIndex < bytes.count, isSpace(bytes[valueIndex]) { valueIndex += 1 }
            guard valueIndex < bytes.count, bytes[valueIndex] == Byte.equals else { continue } // boolean attribute
            valueIndex += 1
            while valueIndex < bytes.count, isSpace(bytes[valueIndex]) { valueIndex += 1 }
            guard valueIndex < bytes.count else { return nil }
            let first = bytes[valueIndex]
            if first == Byte.doubleQuote || first == Byte.singleQuote {
                valueIndex += 1
                while valueIndex < bytes.count, bytes[valueIndex] != first { valueIndex += 1 }
                guard valueIndex < bytes.count else { return nil }
                index = valueIndex + 1
            } else {
                while valueIndex < bytes.count, !isSpace(bytes[valueIndex]), bytes[valueIndex] != Byte.greaterThan {
                    valueIndex += 1
                }
                index = valueIndex
            }
        }
        return nil
    }

    // MARK: Account email

    /// The value of `"oPEP7c":"…"` (WIZ_global_data) decoded from its JS string literal form
    /// (`@`, `\x40`, …). Returns the first value that looks like an email address.
    static func accountEmail(in html: String) -> String? {
        let bytes = Array(html.utf8)
        var cursor = 0
        while let keyIndex = find(emailKey, in: bytes, from: cursor, caseInsensitive: false) {
            var index = keyIndex + emailKey.count
            cursor = index
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            guard index < bytes.count, bytes[index] == Byte.colon else { continue }
            index += 1
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            guard index < bytes.count, bytes[index] == Byte.doubleQuote else { continue }
            index += 1
            let start = index
            while index < bytes.count, bytes[index] != Byte.doubleQuote {
                index += bytes[index] == Byte.backslash ? 2 : 1
            }
            guard index < bytes.count else { break }
            let literal = String(decoding: bytes[start..<index], as: UTF8.self)
            if let decoded = decodeJSStringLiteral(literal), isPlausibleEmail(decoded) {
                return decoded
            }
        }
        return nil
    }

    /// Decodes the body of a double-quoted JS string literal. JS-only escapes (`\xHH`, `\'`, `\v`,
    /// `\0`) are rewritten to JSON escapes, then `JSONSerialization` handles the rest (including
    /// surrogate pairs).
    static func decodeJSStringLiteral(_ literal: String) -> String? {
        guard literal.contains("\\") else { return literal }
        let scalars = Array(literal.unicodeScalars)
        var json = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "\\", index + 1 < scalars.count else {
                json.append(scalar)
                index += 1
                continue
            }
            let escaped = scalars[index + 1]
            index += 2
            switch escaped {
            case "x":
                guard index + 2 <= scalars.count else { return nil }
                json.append(contentsOf: "\\u00".unicodeScalars)
                json.append(contentsOf: scalars[index..<index + 2])
                index += 2
            case "'":
                json.append("'")
            case "v":
                json.append(contentsOf: "\\u000b".unicodeScalars)
            case "0":
                json.append(contentsOf: "\\u0000".unicodeScalars)
            case "\"", "\\", "/", "b", "f", "n", "r", "t", "u":
                json.append("\\")
                json.append(escaped)
            default:
                json.append(escaped) // JS: an unknown escape is the character itself
            }
        }
        let quoted = "\"" + String(json) + "\""
        return GeminiJSON.parse(Data(quoted.utf8)) as? String
    }

    private static func isPlausibleEmail(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 320 else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains(".") else { return false }
        let forbidden = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "<>\"'(),;:[]\\"))
        return value.unicodeScalars.allSatisfy { !forbidden.contains($0) }
    }

    // MARK: Page classification

    /// Sign-in heuristics: Google sign-in URLs (links or form actions), the identifier input of
    /// the sign-in form, or a sign-in / account-chooser `<title>`.
    static func looksLikeSignInPage(_ html: String) -> Bool {
        let text = html.lowercased()
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u002f", with: "/")
        let urlMarkers = [
            "/servicelogin",
            "accounts.google.com/signin",
            "accounts.google.com/v3/signin",
            "accounts.google.com/accountchooser",
        ]
        if urlMarkers.contains(where: { text.contains($0) }) { return true }
        if text.contains("name=\"identifier\"") || text.contains("id=\"identifierid\"") { return true }
        if let title = titleText(lowercasedHTML: text) {
            let titleMarkers = ["sign in", "sign-in", "signin", "google accounts", "choose an account"]
            if titleMarkers.contains(where: { title.contains($0) }) { return true }
        }
        return false
    }

    private static func titleText(lowercasedHTML text: String) -> String? {
        guard let open = text.range(of: "<title"),
              let openEnd = text.range(of: ">", range: open.upperBound..<text.endIndex),
              let close = text.range(of: "</title", range: openEnd.upperBound..<text.endIndex)
        else { return nil }
        return String(text[openEnd.upperBound..<close.lowerBound])
    }

    /// True when the page mentions fields of the usage payload anywhere (outside a preload block
    /// this means the data moved, i.e. the format changed).
    static func containsUsageData(_ html: String) -> Bool {
        ["percentageUsed", "windowRefreshesAt", "GXU_FIVE_HOURLY", "GXU_WEEKLY"].contains { html.contains($0) }
    }

    // MARK: Byte search

    private enum Byte {
        static let greaterThan = UInt8(ascii: ">")
        static let slash = UInt8(ascii: "/")
        static let backslash = UInt8(ascii: "\\")
        static let equals = UInt8(ascii: "=")
        static let colon = UInt8(ascii: ":")
        static let doubleQuote = UInt8(ascii: "\"")
        static let singleQuote = UInt8(ascii: "'")
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? byte | 0x20 : byte
    }

    /// First index of `needle` in `haystack` at or after `start`. With `caseInsensitive`, ASCII
    /// letters in the haystack are folded; the needle must already be lowercase.
    private static func find(_ needle: [UInt8], in haystack: [UInt8], from start: Int, caseInsensitive: Bool) -> Int? {
        guard !needle.isEmpty, start >= 0 else { return nil }
        let last = haystack.count - needle.count
        guard start <= last else { return nil }
        return haystack.withUnsafeBufferPointer { hay -> Int? in
            needle.withUnsafeBufferPointer { pin -> Int? in
                let first = pin[0]
                var index = start
                while index <= last {
                    let byte = caseInsensitive ? lowercased(hay[index]) : hay[index]
                    if byte == first {
                        var offset = 1
                        while offset < pin.count {
                            let candidate = caseInsensitive ? lowercased(hay[index + offset]) : hay[index + offset]
                            guard candidate == pin[offset] else { break }
                            offset += 1
                        }
                        if offset == pin.count { return index }
                    }
                    index += 1
                }
                return nil
            }
        }
    }
}
