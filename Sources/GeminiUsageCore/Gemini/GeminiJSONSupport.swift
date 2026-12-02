import Foundation

/// Tolerant accessors for `JSONSerialization` output.
///
/// Google's responses are read loosely: numbers may arrive as integers, doubles, `NSDecimalNumber`
/// (high-precision literals) or strings, and keys can be missing or `null`. Numbers are always read
/// through `NSNumber.doubleValue`, because `as? Double` fails for values that are not exactly
/// representable (e.g. some `NSDecimalNumber`s).
enum GeminiJSON {
    static func object(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func isNull(_ value: Any?) -> Bool {
        value is NSNull
    }

    /// Follows dictionary keys; `nil` when any step is missing, `null` or not an object.
    static func value(_ root: Any?, _ keys: String...) -> Any? {
        var current = root
        for key in keys {
            guard let object = current as? [String: Any] else { return nil }
            current = object[key]
        }
        return current
    }

    static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber, !isBoolean(number) { return number.stringValue }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            guard !isBoolean(number) else { return nil }
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let double = Double(trimmed), double.isFinite else { return nil }
            return double
        }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let int = Int(trimmed) { return int }
        }
        guard let double = double(value), abs(double) < 9.0e15 else { return nil }
        return Int(double.rounded(.towardZero))
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// Parses JSON text, allowing a top-level fragment. `nil` when the text is not JSON.
    static func parse(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}

/// RFC 3339 / ISO-8601 timestamps as Google emits them (`2026-12-08T03:02:56.993843Z`).
///
/// `ISO8601DateFormatter` only reliably handles exactly three fractional digits, so this parses
/// the fields by hand and accepts any number of fractional digits (0…n), `Z` or numeric offsets.
enum GeminiTimestamp {
    /// Accepts an ISO-8601 string, epoch seconds/milliseconds (number or digit string) or a
    /// protobuf `Timestamp` object (`{"seconds": …, "nanos": …}`).
    static func date(from value: Any?) -> Date? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
                return epoch(GeminiJSON.double(trimmed))
            }
            return parse(trimmed)
        }
        if let object = GeminiJSON.object(value) {
            guard let seconds = GeminiJSON.double(object["seconds"]) else { return nil }
            let nanos = GeminiJSON.double(object["nanos"]) ?? 0
            return Date(timeIntervalSince1970: seconds + nanos / 1_000_000_000)
        }
        return epoch(GeminiJSON.double(value))
    }

    private static func epoch(_ value: Double?) -> Date? {
        guard let value, value > 0 else { return nil }
        // Values this large are milliseconds (1e11 s is the year 5138).
        return Date(timeIntervalSince1970: value > 1e11 ? value / 1000 : value)
    }

    /// `YYYY-MM-DDThh:mm[:ss[.fff…]][Z|±hh[:mm]]`. A missing zone means UTC.
    static func parse(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        var index = 0

        func number(_ count: Int) -> Int? {
            guard index + count <= bytes.count else { return nil }
            var value = 0
            for _ in 0..<count {
                let byte = bytes[index]
                guard byte >= 0x30, byte <= 0x39 else { return nil }
                value = value * 10 + Int(byte - 0x30)
                index += 1
            }
            return value
        }

        func consume(_ character: Character) -> Bool {
            guard index < bytes.count, let ascii = character.asciiValue, bytes[index] == ascii else { return false }
            index += 1
            return true
        }

        guard let year = number(4), consume("-"),
              let month = number(2), consume("-"),
              let day = number(2)
        else { return nil }
        guard consume("T") || consume("t") || consume(" ") else { return nil }
        guard let hour = number(2), consume(":"), let minute = number(2) else { return nil }

        var second = 0
        if consume(":") {
            guard let value = number(2) else { return nil }
            second = value
        }

        var fraction = 0.0
        if consume(".") || consume(",") {
            let start = index
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1 }
            guard index > start else { return nil }
            // Double carries ~15 significant digits; anything beyond nanoseconds is noise.
            let digits = String(decoding: bytes[start..<min(index, start + 9)], as: UTF8.self)
            fraction = Double("0." + digits) ?? 0
        }

        var offsetSeconds = 0
        if consume("Z") || consume("z") {
            // UTC
        } else if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
            let sign = bytes[index] == UInt8(ascii: "-") ? -1 : 1
            index += 1
            guard let offsetHours = number(2) else { return nil }
            var offsetMinutes = 0
            _ = consume(":")
            if index < bytes.count {
                guard let value = number(2) else { return nil }
                offsetMinutes = value
            }
            guard offsetHours <= 23, offsetMinutes <= 59 else { return nil }
            offsetSeconds = sign * (offsetHours * 3600 + offsetMinutes * 60)
        }
        guard index == bytes.count else { return nil }

        guard (1...12).contains(month),
              (1...daysInMonth(month, year: year)).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...60).contains(second)
        else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = Double(days) * 86_400
            + Double(hour * 3600 + minute * 60 + second - offsetSeconds)
            + fraction
        return Date(timeIntervalSince1970: seconds)
    }

    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// Days since 1970-01-01 in the proleptic Gregorian calendar (H. Hinnant's algorithm).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
