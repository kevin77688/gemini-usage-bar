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
        "—"
    }

    /// nil when `date` is nil. Past dates -> "Resetting…".
    public static func resetDescription(
        _ date: Date?,
        style: ResetTimeStyle,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        nil
    }

    /// Compact countdown "2h 13m", "3d 4h", "45m", "<1m".
    public static func countdown(to date: Date, now: Date) -> String {
        ""
    }

    /// "Updated just now", "Updated 3 min ago", "Updated 2 hr ago", "Never updated".
    public static func updatedDescription(_ date: Date?, now: Date) -> String {
        ""
    }

    /// "2,400 credits left" (grouped digits, current locale); nil for nil.
    public static func creditsDescription(_ credits: Int?, locale: Locale = .current) -> String? {
        nil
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
        nil
    }
}
