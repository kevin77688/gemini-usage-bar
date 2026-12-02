import GeminiUsageCore
import SwiftUI

/// Antigravity quotas from the `agy` CLI: one block per model group ("Gemini", "Claude + GPT"),
/// each with compact 5-hour and weekly rows.
struct AntigravitySectionView: View {
    let usage: AntigravityUsage?
    let error: UsageError?
    let resetStyle: ResetTimeStyle
    let showPace: Bool
    let now: Date
    /// The agy path in Settings is set (rather than auto-detected).
    var hasCustomPath = false
    /// An agy was found but can't be used (an Intel-only build): the error already says what to install.
    var agyIsUnusable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Antigravity")
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(usage?.note ?? "Quotas reported by the Antigravity CLI (agy).")

            if let error {
                VStack(alignment: .leading, spacing: 3) {
                    ErrorLine(message: error.errorDescription ?? "Couldn't read Antigravity quotas.")
                    if case .toolMissing = error {
                        Text(hasCustomPath
                             ? "Check the agy path in Settings → Sources, or clear it to auto-detect."
                             : agyIsUnusable
                                ? "Or set the path of an Apple silicon agy in Settings → Sources."
                                : "Install Antigravity, or set the agy path in Settings → Sources.")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 18)
                    }
                }
            }

            if let usage {
                if usage.groups.isEmpty {
                    Text("agy didn't report any quota groups.")
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                } else {
                    ForEach(usage.groups) { group in
                        AntigravityGroupView(group: group, resetStyle: resetStyle, showPace: showPace, now: now)
                    }
                }
            } else if error == nil {
                LoadingLine(text: "Checking Antigravity quotas…")
            }
        }
    }
}

private struct AntigravityGroupView: View {
    let group: AntigravityGroup
    let resetStyle: ResetTimeStyle
    let showPace: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(group.shortName)
                    .font(.caption.weight(.semibold))
                if !group.models.isEmpty {
                    Image(systemName: "info.circle")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.secondaryText)
                }
            }
            .contentShape(Rectangle())
            .hoverTooltip(isEnabled: !group.models.isEmpty) {
                TooltipBubble {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Models sharing these limits")
                            .foregroundStyle(Color.secondaryText)
                        ForEach(group.models, id: \.self) { model in
                            Text(model)
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(group.models.joined(separator: ", "))

            ForEach(group.windows) { window in
                CompactWindowRow(
                    label: label(for: window),
                    window: window,
                    resetStyle: resetStyle,
                    showPace: showPace,
                    now: now
                )
            }
        }
    }

    private func label(for window: UsageWindow) -> String {
        switch window.kind {
        case .fiveHour: return "5-hour"
        case .weekly: return "Weekly"
        case .other: return window.title
        }
    }
}
