import AppKit
import GeminiUsageCore

// CONTRACT (owned by the "app-shell" agent): keep signatures; implement. See docs/DESIGN.md §5.1.

enum MenuBarIconRenderer {
    /// 18pt-tall image: a four-point sparkle (green/yellow/red by `level` when `colorize`,
    /// otherwise a template image), with a small orange/red status dot in the corner when
    /// `severity >= .minor`.
    static func image(level: UsageLevel, severity: StatusSeverity, colorize: Bool) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18))
    }

    /// " 24%" / " —" depending on style; "" for `.iconOnly`.
    static func title(fraction: Double?, style: AppSettings.MenuBarStyle) -> String {
        ""
    }
}
