import AppKit
import GeminiUsageCore

// CONTRACT (owned by the "app-shell" agent): keep signatures; implement. See docs/DESIGN.md §5.1.

enum MenuBarIconRenderer {
    /// Canvas of the menu bar icon, in points.
    static let iconSize = NSSize(width: 18, height: 18)

    /// 18pt-tall image: a four-point sparkle (green/yellow/red by `level` when `colorize`,
    /// otherwise a template image), with a small orange/red status dot in the corner when
    /// `severity >= .minor`.
    static func image(level: UsageLevel, severity: StatusSeverity, colorize: Bool) -> NSImage {
        let dotColor = statusDotColor(for: severity)
        // A template image is recoloured by the menu bar as a whole, which would wash out the
        // status dot — so when a dot is shown the monochrome sparkle is drawn by hand instead
        // (resolved against the menu bar's appearance at draw time).
        let isTemplate = !colorize && dotColor == nil
        let sparkleColor: NSColor
        if colorize {
            sparkleColor = color(for: level)
        } else {
            sparkleColor = isTemplate ? .black : .labelColor
        }

        let image = NSImage(size: iconSize, flipped: false) { rect in
            draw(in: rect, sparkleColor: sparkleColor, dotColor: dotColor)
            return true
        }
        image.isTemplate = isTemplate
        image.accessibilityDescription = "Gemini usage"
        return image
    }

    /// " 24%" / " —" depending on style; "" for `.iconOnly`.
    /// (`.percentOnly` drops the leading space, which only separates the text from the icon.)
    static func title(fraction: Double?, style: AppSettings.MenuBarStyle) -> String {
        let text = percentText(fraction)
        switch style {
        case .iconAndPercent: return " " + text
        case .percentOnly: return text
        case .iconOnly: return ""
        }
    }

    // MARK: - Colours

    /// Menu bar colour for a usage level. Slightly deeper than the system colours on light
    /// menu bars so a yellow "24%" stays readable; resolved at draw time.
    static func color(for level: UsageLevel) -> NSColor {
        switch level {
        case .normal:
            return dynamicColor(light: NSColor(srgbRed: 0.13, green: 0.62, blue: 0.27, alpha: 1),
                                dark: NSColor(srgbRed: 0.30, green: 0.84, blue: 0.42, alpha: 1))
        case .warning:
            return dynamicColor(light: NSColor(srgbRed: 0.82, green: 0.57, blue: 0.00, alpha: 1),
                                dark: NSColor(srgbRed: 1.00, green: 0.80, blue: 0.04, alpha: 1))
        case .critical:
            return dynamicColor(light: NSColor(srgbRed: 0.86, green: 0.16, blue: 0.15, alpha: 1),
                                dark: NSColor(srgbRed: 1.00, green: 0.34, blue: 0.31, alpha: 1))
        }
    }

    /// Orange for maintenance / minor / major incidents, red for an outage, nil when operational.
    static func statusDotColor(for severity: StatusSeverity) -> NSColor? {
        switch severity {
        case .operational:
            return nil
        case .maintenance, .minor, .major:
            return dynamicColor(light: NSColor(srgbRed: 0.95, green: 0.48, blue: 0.00, alpha: 1),
                                dark: NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1))
        case .critical:
            return dynamicColor(light: NSColor(srgbRed: 0.90, green: 0.12, blue: 0.12, alpha: 1),
                                dark: NSColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1))
        }
    }

    // MARK: - Drawing

    /// Four-point sparkle with concave, curved edges. The vertical axis is a little longer than the
    /// horizontal one. `pinch` (0…1) pulls the edge control points towards the centre: smaller =
    /// thinner waist and sharper points.
    static func sparklePath(center: NSPoint, verticalRadius: CGFloat, horizontalRadius: CGFloat, pinch: CGFloat = 0.4) -> NSBezierPath {
        let c = center
        let top = NSPoint(x: c.x, y: c.y + verticalRadius)
        let right = NSPoint(x: c.x + horizontalRadius, y: c.y)
        let bottom = NSPoint(x: c.x, y: c.y - verticalRadius)
        let left = NSPoint(x: c.x - horizontalRadius, y: c.y)
        let up = NSPoint(x: c.x, y: c.y + verticalRadius * pinch)
        let down = NSPoint(x: c.x, y: c.y - verticalRadius * pinch)
        let east = NSPoint(x: c.x + horizontalRadius * pinch, y: c.y)
        let west = NSPoint(x: c.x - horizontalRadius * pinch, y: c.y)

        let path = NSBezierPath()
        path.move(to: top)
        path.curve(to: right, controlPoint1: up, controlPoint2: east)
        path.curve(to: bottom, controlPoint1: east, controlPoint2: down)
        path.curve(to: left, controlPoint1: down, controlPoint2: west)
        path.curve(to: top, controlPoint1: west, controlPoint2: up)
        path.close()
        return path
    }

    private static func draw(in rect: NSRect, sparkleColor: NSColor, dotColor: NSColor?) {
        let scale = rect.width / iconSize.width
        let center = NSPoint(x: rect.minX + 9 * scale, y: rect.minY + 9 * scale)
        let sparkle = sparklePath(center: center, verticalRadius: 8 * scale, horizontalRadius: 7 * scale)

        guard let dotColor else {
            sparkleColor.setFill()
            sparkle.fill()
            return
        }

        // 6pt dot in the bottom-right corner, with a thin transparent ring cut out of the sparkle
        // so the dot reads as a separate badge.
        let dotRect = NSRect(x: rect.minX + 12 * scale, y: rect.minY, width: 6 * scale, height: 6 * scale)
        let ringRect = dotRect.insetBy(dx: -1.25 * scale, dy: -1.25 * scale)

        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(rect: rect)
        clip.append(NSBezierPath(ovalIn: ringRect))
        clip.windingRule = .evenOdd
        clip.addClip()
        sparkleColor.setFill()
        sparkle.fill()
        NSGraphicsContext.restoreGraphicsState()

        dotColor.setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }

    // MARK: - Helpers

    private static func percentText(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "—" }
        // Same rounding as the web page / UsageWindow.usedPercent (0.86% -> "1%").
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
        return "\(percent)%"
    }

    private static func dynamicColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }
}
