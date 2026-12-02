import GeminiUsageCore
import SwiftUI

/// Where usage "should" sit right now, given how far into the window we are, plus the sentence
/// explaining it. They travel together so a tick is never drawn without its tooltip.
struct PaceMarker: Equatable {
    /// 0...1
    var expected: Double
    var tooltip: String

    init(expected: Double, tooltip: String) {
        self.expected = expected
        self.tooltip = tooltip
    }

    init(_ pace: PaceInfo) {
        self.init(expected: pace.expectedFraction, tooltip: pace.tooltip)
    }

    /// nil whenever no honest marker can be drawn: the setting is off, or the window data can't
    /// support one (not started, reset time unknown or past).
    static func make(for window: UsageWindow, enabled: Bool, now: Date) -> PaceMarker? {
        guard enabled,
              let pace = PaceCalculator.pace(
                  usedFraction: window.usedFraction,
                  resetsAt: window.resetsAt,
                  duration: window.duration,
                  now: now
              )
        else { return nil }
        return PaceMarker(pace)
    }
}

extension UsageWindow {
    /// Right after the reset time "Resetting…" is fair: the next refresh brings the new numbers.
    static let resetGracePeriod: TimeInterval = 2 * 60

    /// True once `resetsAt` is more than `resetGracePeriod` in the past: the numbers are from before
    /// the reset and no refresh has replaced them yet (e.g. the session expired, or the Mac slept).
    func isAwaitingDataAfterReset(now: Date) -> Bool {
        guard let resetsAt else { return false }
        return now.timeIntervalSince(resetsAt) > Self.resetGracePeriod
    }
}

/// Deterministic capsule bar. Not a ProgressView: the native linear one ignores `.tint()` in light
/// and vibrant rendering and falls back to accent blue.
struct UsageBarView: View {
    let fraction: Double
    let color: Color
    var pace: PaceMarker? = nil
    var height: CGFloat = 6
    /// What VoiceOver calls the bar, e.g. "Weekly limit".
    var accessibilityTitle = "Usage"

    @ViewLocal.State private var isHovering = false

    private let tickWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(color)
                    .frame(width: Self.clamped(fraction) * geo.size.width)
                // Pace tick. Neutral rather than coloured so it stays legible over both the
                // saturated fill and the faint track, in either appearance.
                if let pace {
                    Rectangle()
                        .fill(Color.primary.opacity(0.7))
                        .frame(width: tickWidth)
                        .offset(x: Self.clamped(pace.expected) * geo.size.width - tickWidth / 2)
                }
            }
            // Trims a tick near either end against the rounded cap.
            .clipShape(Capsule())
        }
        .frame(height: height)
        // Drawn outside the clip and anchored to the bar's leading edge, so the bubble is neither
        // trimmed to the capsule nor pushed off the right side of the popover.
        .overlay(alignment: .topLeading) {
            if let pace, isHovering {
                TooltipBubble { Text(pace.tooltip) }
                    .fixedSize()
                    .alignmentGuide(.top) { $0[.bottom] + 4 }
            }
        }
        // Hover over the whole bar, since a 1.5pt tick is nothing to aim at.
        .onHover { isHovering = $0 }
        .accessibilityElement()
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue("\(Int((Self.clamped(fraction) * 100).rounded())) percent used")
    }

    private static func clamped(_ value: Double) -> CGFloat {
        CGFloat(min(max(value.isFinite ? value : 0, 0), 1))
    }
}

/// Full-size row of the Gemini app section: title + reset time, bar, "42% used" + credits left.
struct UsageWindowRow: View {
    let title: String
    let window: UsageWindow
    let resetStyle: ResetTimeStyle
    let showPace: Bool
    let showCredits: Bool
    let now: Date

    /// The numbers are from before a reset that has since happened: say so, and drop the usage colour.
    private var isPastReset: Bool {
        window.isAwaitingDataAfterReset(now: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isPastReset {
                    Text("Reset — waiting for new data")
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                } else if let reset = UsageFormatting.resetDescription(window.resetsAt, style: resetStyle, now: now) {
                    Text(reset)
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                        .help(UsageFormatting.resetDescription(window.resetsAt, style: RelativeTime.other(resetStyle), now: now) ?? "")
                }
            }

            UsageBarView(
                fraction: window.usedFraction ?? 0,
                color: isPastReset ? .usageStale : .usage(fraction: window.usedFraction),
                pace: PaceMarker.make(for: window, enabled: showPace, now: now),
                accessibilityTitle: isPastReset ? "\(title), before the reset" : title
            )

            HStack(spacing: 8) {
                Text("\(UsageFormatting.percentString(window.usedFraction)) used")
                Spacer(minLength: 8)
                if showCredits, let credits = UsageFormatting.creditsDescription(window.remainingCredits) {
                    Text(credits)
                }
            }
            .font(.caption)
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(Color.secondaryText)
        }
    }
}

/// One-line row for Antigravity groups: "5-hour  [bar]  27% · 3h 5m".
struct CompactWindowRow: View {
    let label: String
    let window: UsageWindow
    let resetStyle: ResetTimeStyle
    let showPace: Bool
    let now: Date

    /// A window that has never been used has no reset time yet.
    private var notStarted: Bool {
        window.resetsAt == nil && (window.usedFraction ?? 0) == 0
    }

    /// The numbers are from before a reset that has since happened.
    private var isPastReset: Bool {
        window.isAwaitingDataAfterReset(now: now)
    }

    private var trailingText: String {
        if notStarted { return "Not started" }
        // The full "Reset — waiting for new data" doesn't fit this column; it's in the help tag.
        if isPastReset { return "Reset — waiting" }
        let percent = UsageFormatting.percentString(window.usedFraction)
        guard let resetsAt = window.resetsAt else { return percent }
        return "\(percent) · \(RelativeTime.shortReset(resetsAt, style: resetStyle, now: now))"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color.secondaryText)
                .lineLimit(1)
                .frame(width: 44, alignment: .leading)

            UsageBarView(
                fraction: notStarted ? 0 : (window.usedFraction ?? 0),
                color: isPastReset ? .usageStale : .usage(fraction: window.usedFraction),
                pace: notStarted ? nil : PaceMarker.make(for: window, enabled: showPace, now: now),
                accessibilityTitle: isPastReset ? "\(label), before the reset" : label
            )

            Text(trailingText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Color.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 84, alignment: .trailing)
                .help(isPastReset
                      ? "Reset — waiting for new data"
                      : UsageFormatting.resetDescription(window.resetsAt, style: resetStyle, now: now) ?? "")
        }
    }
}
