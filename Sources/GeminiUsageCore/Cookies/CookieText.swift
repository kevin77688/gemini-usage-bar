import Foundation

/// Parsing of cookie text that users paste (raw header values, `Cookie:` lines, header blocks and
/// "Copy as cURL" commands). Values are secrets: nothing here logs or stores them.
enum CookieText {
    struct Pair: Equatable {
        var name: String
        var value: String
    }

    // MARK: Normalization

    static func normalize(_ raw: String) -> String {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // A curl command (or just its `-H 'Cookie: …'` / `-b '…'` options).
        if let fromCurl = cookieValueFromCurl(text) {
            return canonicalHeader(fromCurl)
        }

        // A pasted request-header block ("Host: …\nCookie: …\nAccept: …"). Lines after a Cookie line
        // that are not headers themselves are its hard-wrapped continuation.
        let lines = text.split(whereSeparator: \.isNewline).map { stripQuotes($0.trimmingCharacters(in: .whitespaces)) }
        if lines.count > 1 {
            var values: [String] = []
            var continuesCookie = false
            for line in lines {
                if let value = cookieHeaderValue(of: line) {
                    values.append(value)
                    continuesCookie = true
                } else if isHeaderLine(line) {
                    continuesCookie = false
                } else if continuesCookie, !values.isEmpty {
                    values[values.count - 1] += line
                }
            }
            if !values.isEmpty {
                return canonicalHeader(values.joined(separator: "; "))
            }
        }

        // A single header value, optionally quoted and/or prefixed with "Cookie:".
        return canonicalHeader(text.replacingOccurrences(of: "\\\n", with: ""))
    }

    /// Lenient `name=value` pairs from a header value; pairs without "=" or with an invalid name are dropped.
    static func pairs(in header: String) -> [Pair] {
        var text = removeLineBreaksAndTabs(header).trimmingCharacters(in: .whitespaces)
        text = stripQuotes(text)
        if let value = cookieHeaderValue(of: text) { text = stripQuotes(value) }
        return text.split(separator: ";").compactMap { piece -> Pair? in
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            guard let equals = trimmed.firstIndex(of: "=") else { return nil }
            let name = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard isPlausibleName(name) else { return nil }
            return Pair(name: name, value: value)
        }
    }

    /// `a=b; c=d` from any header-ish text.
    static func canonicalHeader(_ text: String) -> String {
        pairs(in: text).map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// The value after a case-insensitive "Cookie:" prefix, or nil when `line` is not a Cookie header.
    static func cookieHeaderValue(of line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 7, trimmed.prefix(7).lowercased() == "cookie:" else { return nil }
        return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    }

    /// "Name: value" (RFC 9110 token before the colon), an HTTP/2 pseudo-header (":authority: …"),
    /// or a request/status line.
    static func isHeaderLine(_ line: String) -> Bool {
        if line.hasPrefix(":") || line.hasPrefix("HTTP/") || line.contains(" HTTP/") { return true }
        guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { return false }
        let tokenCharacters = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~").union(.alphanumerics)
        return line[..<colon].unicodeScalars.allSatisfy { $0.isASCII && tokenCharacters.contains($0) }
    }

    static func isPlausibleName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let forbidden: Set<Unicode.Scalar> = [" ", "\"", "'", ",", ";", ":", "\\", "="]
        return !name.unicodeScalars.contains { CookieMatching.isControl($0) || forbidden.contains($0) }
    }

    static func removeLineBreaksAndTabs(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\n" && $0 != "\r" && $0 != "\t" }))
    }

    /// Removes matching surrounding single or double quotes (repeatedly).
    static func stripQuotes(_ text: String) -> String {
        var result = Substring(text.trimmingCharacters(in: .whitespaces))
        while result.count >= 2,
              let first = result.first, let last = result.last,
              first == last, first == "'" || first == "\"" {
            result = result.dropFirst().dropLast()
            result = Substring(result.trimmingCharacters(in: .whitespaces))
        }
        return String(result)
    }

    // MARK: curl

    /// curl options whose argument is never cookie text (skipped so a request body such as
    /// `--data-raw '-bx=y'` is not mistaken for an option).
    private static let curlOptionsWithArgument: Set<String> = [
        "-A", "--user-agent", "-c", "--cookie-jar", "--connect-timeout", "-d", "--data", "--data-ascii",
        "--data-binary", "--data-raw", "--data-urlencode", "-e", "--referer", "-F", "--form", "--form-string",
        "--json", "-m", "--max-time", "-o", "--output", "-T", "--upload-file", "-u", "--user", "--url",
        "-w", "--write-out", "-X", "--request", "-x", "--proxy",
    ]

    /// Cookie text carried by a curl command line: `-H/--header 'Cookie: …'` and `-b/--cookie '…'`
    /// (a `-b` argument without "=" is a cookie *file* and is ignored). Returns nil when `text`
    /// does not look like curl at all, and "" when it is curl without cookies.
    static func cookieValueFromCurl(_ text: String) -> String? {
        let words = shellWords(text)
        guard !words.isEmpty else { return nil }
        let first = words[0].lowercased()
        var isCurl = first == "curl" || first.hasSuffix("/curl") || first == "curl.exe"
        var found: [String] = []

        func addHeader(_ header: String) {
            if let value = cookieHeaderValue(of: header) { found.append(value) }
        }
        func addCookieArgument(_ argument: String) {
            if argument.contains("=") { found.append(argument) }
        }

        var index = 0
        while index < words.count {
            let word = words[index]
            let next: String? = index + 1 < words.count ? words[index + 1] : nil
            switch word {
            case "-H", "--header":
                isCurl = true
                if let next { addHeader(next) }
                index += 2
                continue
            case "-b", "--cookie":
                isCurl = true
                if let next { addCookieArgument(next) }
                index += 2
                continue
            default:
                if curlOptionsWithArgument.contains(word) {
                    index += 2
                    continue
                }
                if word.hasPrefix("--header=") {
                    isCurl = true
                    addHeader(String(word.dropFirst("--header=".count)))
                } else if word.hasPrefix("--cookie=") {
                    isCurl = true
                    addCookieArgument(String(word.dropFirst("--cookie=".count)))
                } else if word.hasPrefix("-H"), word.count > 2 {
                    isCurl = true
                    addHeader(String(word.dropFirst(2)))
                } else if word.hasPrefix("-b"), word.count > 2 {
                    isCurl = true
                    addCookieArgument(String(word.dropFirst(2)))
                }
            }
            index += 1
        }
        guard isCurl else { return nil }
        return found.joined(separator: "; ")
    }

    /// POSIX-shell word splitting as used by "Copy as cURL" (bash/zsh): whitespace separates words,
    /// '…' is literal, "…" honours \\ \" \$ \` escapes, $'…' is ANSI-C quoting (\n, \t, \xHH, \uHHHH, …),
    /// a backslash escapes the next character and backslash-newline continues the line.
    /// Unterminated quotes run to the end of the text.
    static func shellWords(_ text: String) -> [String] {
        let chars = Array(text)
        var words: [String] = []
        var current = ""
        var inWord = false
        var index = 0

        func finishWord() {
            if inWord { words.append(current) }
            current = ""
            inWord = false
        }

        while index < chars.count {
            let char = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil

            if char == "\\", next == "\n" {
                index += 2  // line continuation
                continue
            }
            if char == " " || char == "\t" || char == "\n" {
                finishWord()
                index += 1
                continue
            }
            inWord = true
            switch char {
            case "\\":
                if let next { current.append(next) }
                index += 2
            case "'":
                index += 1
                while index < chars.count, chars[index] != "'" {
                    current.append(chars[index])
                    index += 1
                }
                index += 1
            case "\"":
                index += 1
                while index < chars.count, chars[index] != "\"" {
                    if chars[index] == "\\", index + 1 < chars.count, "\\\"$`\n".contains(chars[index + 1]) {
                        if chars[index + 1] != "\n" { current.append(chars[index + 1]) }
                        index += 2
                    } else {
                        current.append(chars[index])
                        index += 1
                    }
                }
                index += 1
            case "$" where next == "'":
                index = appendANSIC(chars, from: index + 2, to: &current)
            default:
                current.append(char)
                index += 1
            }
        }
        finishWord()
        return words
    }

    /// Decodes a $'…' body starting at `start`; returns the index after the closing quote.
    private static func appendANSIC(_ chars: [Character], from start: Int, to output: inout String) -> Int {
        var bytes: [UInt8] = []
        var index = start

        func appendScalar(_ value: UInt32) {
            if let scalar = Unicode.Scalar(value) { bytes.append(contentsOf: Array(String(Character(scalar)).utf8)) }
        }
        func readDigits(radix: Int, maxCount: Int) -> UInt32? {
            var value: UInt32 = 0
            var count = 0
            while count < maxCount, index < chars.count, let digit = chars[index].hexDigitValue, digit < radix {
                value = value * UInt32(radix) + UInt32(digit)
                index += 1
                count += 1
            }
            return count > 0 ? value : nil
        }

        while index < chars.count, chars[index] != "'" {
            let char = chars[index]
            guard char == "\\", index + 1 < chars.count else {
                bytes.append(contentsOf: Array(String(char).utf8))
                index += 1
                continue
            }
            let escape = chars[index + 1]
            index += 2
            switch escape {
            case "n": bytes.append(0x0A)
            case "t": bytes.append(0x09)
            case "r": bytes.append(0x0D)
            case "a": bytes.append(0x07)
            case "b": bytes.append(0x08)
            case "e", "E": bytes.append(0x1B)
            case "f": bytes.append(0x0C)
            case "v": bytes.append(0x0B)
            case "\\", "'", "\"", "?": bytes.append(contentsOf: Array(String(escape).utf8))
            case "x":
                if let value = readDigits(radix: 16, maxCount: 2) { bytes.append(UInt8(value)) } else { bytes.append(contentsOf: Array("\\x".utf8)) }
            case "u":
                if let value = readDigits(radix: 16, maxCount: 4) { appendScalar(value) } else { bytes.append(contentsOf: Array("\\u".utf8)) }
            case "U":
                if let value = readDigits(radix: 16, maxCount: 8) { appendScalar(value) } else { bytes.append(contentsOf: Array("\\U".utf8)) }
            case "0", "1", "2", "3", "4", "5", "6", "7":
                index -= 1
                if let value = readDigits(radix: 8, maxCount: 3) { bytes.append(UInt8(truncatingIfNeeded: value)) }
            default:
                bytes.append(UInt8(ascii: "\\"))
                bytes.append(contentsOf: Array(String(escape).utf8))
            }
        }
        output.append(String(decoding: bytes, as: UTF8.self))
        return index + 1
    }
}
