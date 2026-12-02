import Foundation

/// Lenient accessors for `JSONSerialization` output, shared by `AntigravityParser` and
/// `GoogleStatusParser` (owned by the "core-logic" agent). Numbers may arrive as Int, Double or
/// String; keys may be missing or `null`.
enum CoreLogicJSON {
    static func object(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    /// First non-null value stored under any of `keys`.
    static func value(_ dict: [String: Any]?, _ keys: [String]) -> Any? {
        guard let dict else { return nil }
        for key in keys {
            if let value = dict[key], !(value is NSNull) { return value }
        }
        return nil
    }

    /// Strings as-is; numbers as their decimal text. Booleans and containers -> nil.
    static func string(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber, !isBool(number) { return number.stringValue }
        return nil
    }

    /// Trimmed, non-empty string or nil.
    static func text(_ value: Any?) -> String? {
        guard let string = string(value)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
            return nil
        }
        return string
    }

    /// Int / Double / numeric String -> Double (non-finite values are rejected).
    static func double(_ value: Any?) -> Double? {
        guard let value else { return nil }
        var result: Double?
        if let number = value as? NSNumber {
            result = isBool(number) ? nil : number.doubleValue
        } else if let string = value as? String {
            result = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let result, result.isFinite else { return nil }
        return result
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    // MARK: Dates

    /// ISO-8601 strings ("2026-12-09T08:18:31Z", "2026-09-11T13:00:00+00:00", any number of
    /// fractional digits) or epoch numbers (seconds, or milliseconds when very large).
    static func date(_ value: Any?) -> Date? {
        if let number = value as? NSNumber, !isBool(number) {
            let raw = number.doubleValue
            guard raw.isFinite else { return nil }
            return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
        }
        guard let string = text(value) else { return nil }
        return parseISO8601(string)
    }

    static func parseISO8601(_ string: String) -> Date? {
        if let date = internetDateTime.date(from: string) { return date }
        if let date = internetDateTimeFractional.date(from: string) { return date }
        // Fractional seconds with an unusual number of digits: drop them and retry.
        var candidate = string
        if let range = candidate.range(of: #"\.[0-9]+"#, options: .regularExpression) {
            candidate.replaceSubrange(range, with: "")
            if let date = internetDateTime.date(from: candidate) { return date }
        }
        for formatter in offsetFormatters {
            if let date = formatter.date(from: candidate) { return date }
        }
        return nil
    }

    // ISO8601DateFormatter and DateFormatter are thread-safe for parsing once configured.
    private static let internetDateTime: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let internetDateTimeFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// "+0000" offsets (no colon) and space-separated date/time.
    private static let offsetFormatters: [DateFormatter] = [
        "yyyy-MM-dd'T'HH:mm:ssXX",
        "yyyy-MM-dd'T'HH:mm:ssXXX",
        "yyyy-MM-dd HH:mm:ssXXX",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }
}
