import AppKit
import GeminiUsageCore
import SwiftUI

// Shared look of the popover, modelled on ClaudeUsageBar: colours, small SwiftUI-drawn controls
// and the hover tooltip bubble.
//
// Controls here are drawn entirely in SwiftUI on purpose. Native bordered/borderless buttons,
// switches and segmented pickers only tint while their window is key (a popover often isn't),
// and ImageRenderer (used by `--render-preview`) draws AppKit-backed controls as placeholders.

/// `@State` is a macro in the macOS 27 SDK and its plugin (SwiftUIMacros) ships with Xcode only,
/// so Command Line Tools builds can't expand it. The property wrapper behind it still exists;
/// reach it through this namespace: `@ViewLocal.State private var isHovering = false`.
/// (Qualified, so it never collides with another module-level alias.)
enum ViewLocal {
    typealias State<Value> = SwiftUI.State<Value>
}

// MARK: - Colours

extension Color {
    /// System secondary label in dark; an opaque darker gray in light, where the vibrant ~50% gray
    /// over the popover's light backing reads as washed out (same as ClaudeUsageBar).
    static let secondaryText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .secondaryLabelColor
            : NSColor(white: 0.24, alpha: 1.0)
    })

    static let usageGreen = Color(red: 0.13, green: 0.77, blue: 0.37)
    static let usageYellow = Color(red: 1.0, green: 0.8, blue: 0.0)
    static let usageRed = Color(red: 1.0, green: 0.23, blue: 0.19)
    /// Bar fill for numbers from before a reset: neutral, since they no longer describe the window.
    static let usageStale = Color.primary.opacity(0.3)

    /// Gemini-style blue → violet, used for the plan badge and the setup card.
    static let geminiBlue = Color(red: 0.26, green: 0.52, blue: 0.96)
    static let geminiViolet = Color(red: 0.61, green: 0.42, blue: 0.87)

    static func usage(_ level: UsageLevel) -> Color {
        switch level {
        case .normal: return usageGreen
        case .warning: return usageYellow
        case .critical: return usageRed
        }
    }

    static func usage(fraction: Double?) -> Color {
        usage(UsageLevel.level(for: fraction))
    }

    /// Status dot colour.
    static func status(_ severity: StatusSeverity) -> Color {
        switch severity {
        case .operational: return usageGreen
        case .maintenance: return .blue
        case .minor: return usageYellow
        case .major: return .orange
        case .critical: return usageRed
        }
    }

    /// Fill behind white badge text (the status yellow is too light for white text).
    static func statusBadge(_ severity: StatusSeverity) -> Color {
        switch severity {
        case .operational: return Color(red: 0.1, green: 0.62, blue: 0.3)
        case .maintenance: return .blue
        case .minor: return Color(red: 0.85, green: 0.58, blue: 0.0)
        case .major: return .orange
        case .critical: return usageRed
        }
    }

    /// Scrim over the popover's native material. Dark: light tint between fully native (too
    /// transparent) and a heavy scrim; light: near-opaque so a dark desktop doesn't bleed through.
    static func popoverScrim(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.3)
            : Color.white.opacity(0.85)
    }
}

extension LinearGradient {
    static let gemini = LinearGradient(
        colors: [.geminiBlue, .geminiViolet],
        startPoint: .leading,
        endPoint: .trailing
    )
}

// MARK: - Buttons

/// Small rounded button: `.prominent` (accent fill), `.standard` (faint fill) or `.destructive`.
struct PillButtonStyle: ButtonStyle {
    enum Kind {
        case prominent, standard, destructive
    }

    var kind: Kind = .standard
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, kind: kind, fullWidth: fullWidth)
    }
}

private struct PillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PillButtonStyle.Kind
    let fullWidth: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ViewLocal.State private var isHovering = false

    var body: some View {
        configuration.label
            .font(.caption.weight(kind == .prominent ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovering = $0 && isEnabled }
    }

    private var foreground: Color {
        switch kind {
        case .prominent: return .white
        case .standard: return .primary
        case .destructive: return Color(red: 0.95, green: 0.27, blue: 0.23)
        }
    }

    private var fill: Color {
        switch kind {
        case .prominent:
            return Color.accentColor.opacity(configuration.isPressed ? 0.7 : (isHovering ? 0.88 : 1))
        case .standard, .destructive:
            return Color.primary.opacity(configuration.isPressed ? 0.18 : (isHovering ? 0.12 : 0.07))
        }
    }
}

/// Borderless icon button for the footer, with a hover highlight.
struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @ViewLocal.State private var isHovering = false

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isHovering ? Color.primary : Color.secondaryText)
            .frame(width: 26, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : (isHovering ? 0.09 : 0)))
            )
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovering = $0 && isEnabled }
    }
}

/// Text link: accent colour, underlined on hover.
struct LinkButtonStyle: ButtonStyle {
    var color: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        LinkButtonBody(configuration: configuration, color: color)
    }
}

private struct LinkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let color: Color

    @ViewLocal.State private var isHovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(color)
            .underline(isHovering, color: color)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
    }
}

// MARK: - Tooltip bubble

/// Hover bubble used instead of `.help()`: AppKit tooltips only fire in a key window, and the
/// popover isn't reliably key. Solid backing rather than a material, which reads as muddy over
/// the popover's own translucent backing.
struct TooltipBubble<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.caption2)
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .allowsHitTesting(false)
    }
}

private struct HoverTooltipModifier<Bubble: View>: ViewModifier {
    let isEnabled: Bool
    let bubble: Bubble

    @ViewLocal.State private var isHovering = false

    func body(content: Content) -> some View {
        content
            // Anchored to the leading edge and drawn above the view (bottom of the bubble 4pt
            // above its top): a bubble that tracks the pointer runs off a 360pt popover.
            .overlay(alignment: .topLeading) {
                if isEnabled && isHovering {
                    bubble
                        .fixedSize()
                        .alignmentGuide(.top) { $0[.bottom] + 4 }
                }
            }
            .onHover { isHovering = $0 }
    }
}

extension View {
    /// Shows `bubble` above this view while the pointer is over it.
    func hoverTooltip<Bubble: View>(isEnabled: Bool = true, @ViewBuilder _ bubble: () -> Bubble) -> some View {
        modifier(HoverTooltipModifier(isEnabled: isEnabled, bubble: bubble()))
    }
}

// MARK: - Small shared pieces

/// Orange error line with an optional action button (e.g. "Sign in again"): beside the message,
/// or under it (`buttonBelow`) for a longer message with a wide button, which would otherwise
/// squeeze the message into a narrow column.
struct ErrorLine: View {
    let message: String
    var buttonTitle: String? = nil
    var action: (() -> Void)? = nil
    var buttonBelow = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
            if buttonBelow {
                VStack(alignment: .leading, spacing: 6) {
                    messageText
                    button
                }
            } else {
                messageText
                button
            }
        }
        .foregroundStyle(Color.orange)
    }

    private var messageText: some View {
        Text(message)
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var button: some View {
        if let buttonTitle, let action {
            Button(buttonTitle, action: action)
                .buttonStyle(PillButtonStyle())
                .fixedSize()
        }
    }
}

/// Secondary "Checking …" line shown before the first result arrives.
struct LoadingLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Color.secondaryText)
    }
}

/// "PRO" pill next to the title.
struct PlanBadge: View {
    let plan: GeminiPlan

    var body: some View {
        Text(plan.badge)
            .font(.system(size: 9, weight: .bold))
            .tracking(0.5)
            .lineLimit(1)
            .foregroundStyle(isPaid ? Color.white : Color.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background {
                if isPaid {
                    Capsule().fill(LinearGradient.gemini)
                } else {
                    Capsule().fill(Color.primary.opacity(0.1))
                }
            }
            .fixedSize()
            .help(plan.displayName)
            .accessibilityLabel("Plan: \(plan.displayName)")
    }

    private var isPaid: Bool {
        switch plan {
        case .free: return false
        case .pro, .ultra, .workspace, .other: return true
        }
    }
}

/// "SERVICE DISRUPTION" badge for an incident.
struct SeverityBadge: View {
    let severity: StatusSeverity

    var body: some View {
        Text(severity.label.uppercased())
            .font(.system(size: 9, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(Color.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.statusBadge(severity)))
            .fixedSize()
    }
}

// MARK: - Time

enum RelativeTime {
    /// "just now", "3 min ago", "2 hr ago", "3 days ago".
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60) min ago" }
        if seconds < 86_400 { return "\(seconds / 3600) hr ago" }
        let days = seconds / 86_400
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    private static let timeFormatter = makeFormatter(template: "jmm")
    private static let dayFormatter = makeFormatter(template: "MMMd")
    private static let dayTimeFormatter = makeFormatter(template: "MMMdjmm")

    /// "9:02 AM" today, "Dec 1, 9:02 PM" on another day (e.g. "as of …" for old numbers).
    static func timestamp(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? timeFormatter.string(from: date)
            : dayTimeFormatter.string(from: date)
    }

    private static func makeFormatter(template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    /// Short reset text for compact rows: "2h 13m" (countdown), or "6:02 PM" within the next 24 h
    /// and "Dec 8" beyond (absolute).
    static func shortReset(_ date: Date, style: ResetTimeStyle, now: Date) -> String {
        switch style {
        case .countdown:
            return date <= now ? "now" : UsageFormatting.countdown(to: date, now: now)
        case .absolute:
            return date.timeIntervalSince(now) < 24 * 60 * 60
                ? timeFormatter.string(from: date)
                : dayFormatter.string(from: date)
        }
    }

    static func other(_ style: ResetTimeStyle) -> ResetTimeStyle {
        style == .countdown ? .absolute : .countdown
    }
}
