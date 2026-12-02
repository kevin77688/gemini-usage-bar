import Foundation

// CONTRACT (owned by the "core-logic" agent): keep every public signature unchanged; implement
// the bodies. See docs/DESIGN.md §3.5.

public enum ResetTimeStyle: String, Codable, CaseIterable, Sendable {
    /// "Resets in 2h 13m"
    case countdown
    /// "Resets at 6:02 PM" (today) / "Resets Dec 8 at 11:02 AM" (other days) — matches the web page.
    case absolute
}

/// Colour band for a usage fraction (same thresholds as ClaudeUsageBar: <70% green, <90% yellow, else red).
public enum UsageLevel: String, Sendable {
    case normal, warning, critical

    public static func level(for fraction: Double?) -> UsageLevel {
        guard let fraction else { return .normal }
        if fraction >= 0.9 { return .critical }
        if fraction >= 0.7 { return .warning }
        return .normal
    }
}

public enum UsageFormatting {
    /// "24%" (rounded like the web page), "—" for nil.
    public static func percentString(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "—" }
        let clamped = min(max(fraction, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    /// nil when `date` is nil. Past dates -> "Resetting…".
    public static func resetDescription(
        _ date: Date?,
        style: ResetTimeStyle,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        guard let date else { return nil }
        guard date > now else { return "Resetting…" }
        switch style {
        case .countdown:
            return "Resets in \(countdown(to: date, now: now))"
        case .absolute:
            let time = format(date, template: "jmm", calendar: calendar, locale: locale)
            if calendar.isDate(date, inSameDayAs: now) {
                return "Resets at \(time)"
            }
            let day = format(date, template: "MMMd", calendar: calendar, locale: locale)
            return "Resets \(day) at \(time)"
        }
    }

    /// Compact countdown "2h 13m", "3d 4h", "45m", "<1m".
    public static func countdown(to date: Date, now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval.isFinite, interval >= 60 else { return "<1m" }
        let totalMinutes = Int(min(interval, 1e12) / 60) // whole minutes left (rounded down)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// "Updated just now", "Updated 3 min ago", "Updated 2 hr ago", "Never updated".
    public static func updatedDescription(_ date: Date?, now: Date) -> String {
        guard let date else { return "Never updated" }
        let elapsed = now.timeIntervalSince(date)
        guard elapsed.isFinite, elapsed >= 60 else { return "Updated just now" }
        if elapsed < 60 * 60 {
            return "Updated \(Int(elapsed / 60)) min ago"
        }
        return "Updated \(Int(min(elapsed, 1e12) / 3600)) hr ago"
    }

    /// "2,400 credits left" (grouped digits, current locale); nil for nil.
    public static func creditsDescription(_ credits: Int?, locale: Locale = .current) -> String? {
        guard let credits else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true // en_US_POSIX does not group by default
        if formatter.groupingSize == 0 { formatter.groupingSize = 3 }
        let number = formatter.string(from: NSNumber(value: credits)) ?? String(credits)
        return "\(number) \(credits == 1 ? "credit" : "credits") left"
    }

    /// Locale-aware date text from a skeleton template ("jmm", "MMMd") in `calendar`'s time zone.
    private static func format(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        // ICU puts a narrow no-break space before AM/PM ("6:02\u{202F}PM"); use a plain space.
        return formatter.string(from: date).replacingOccurrences(of: "\u{202F}", with: " ")
    }
}

public struct PaceInfo: Equatable, Sendable {
    public enum State: String, Sendable {
        case under, onPace, over
    }

    /// Where usage "should" be now if spread evenly over the window, 0...1.
    public var expectedFraction: Double
    public var state: State
    /// e.g. "Under pace: 12% used, 40% expected by now"
    public var tooltip: String

    public init(expectedFraction: Double, state: State, tooltip: String) {
        self.expectedFraction = expectedFraction
        self.state = state
        self.tooltip = tooltip
    }
}

public enum PaceCalculator {
    /// nil when any input is missing, the window has not started, or `resetsAt` is in the past.
    /// expected = 1 - (resetsAt - now) / duration, clamped to 0...1.
    /// state: |used - expected| <= 0.05 -> onPace; used > expected -> over; else under.
    public static func pace(usedFraction: Double?, resetsAt: Date?, duration: TimeInterval?, now: Date) -> PaceInfo? {
        guard let usedFraction, usedFraction.isFinite,
              let resetsAt,
              let duration, duration.isFinite, duration > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        // Past reset, or a window that would only start in the future (1 min of clock-skew slack).
        guard remaining > 0, remaining <= duration + 60 else { return nil }

        let expected = min(max(1 - remaining / duration, 0), 1)
        let used = min(max(usedFraction, 0), 1)
        let state: PaceInfo.State
        if abs(used - expected) <= 0.05 + 1e-9 {
            state = .onPace
        } else if used > expected {
            state = .over
        } else {
            state = .under
        }
        let label: String
        switch state {
        case .under: label = "Under pace"
        case .onPace: label = "On pace"
        case .over: label = "Over pace"
        }
        let tooltip = "\(label): \(UsageFormatting.percentString(used)) used, \(UsageFormatting.percentString(expected)) expected by now"
        return PaceInfo(expectedFraction: expected, state: state, tooltip: tooltip)
    }
}
