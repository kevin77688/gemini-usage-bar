import SwiftUI

/// One option of a `ChoicePills` / `TogglePills` control.
struct ChoiceOption<Value: Hashable>: Identifiable {
    let label: String
    let value: Value

    var id: Value { value }

    init(_ label: String, _ value: Value) {
        self.label = label
        self.value = value
    }
}

/// Compact single-choice control with the accent-blue selection of ClaudeUsageBar. Native
/// segmented pickers only tint while their window is key, which the popover often isn't, so they
/// read as flat gray.
struct ChoicePills<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [ChoiceOption<Value>]
    /// Minimum width of each segment's label; lower it for many short options.
    var minWidth: CGFloat = 64

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                PillSegment(label: option.label, isSelected: option.value == selection, minWidth: minWidth) {
                    selection = option.value
                }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.secondary.opacity(0.15)))
        .fixedSize()
    }
}

/// Multi-select variant (e.g. notification thresholds): separate chips that each toggle on their
/// own, so adjacent selections don't read as a range.
struct TogglePills<Value: Hashable>: View {
    let options: [ChoiceOption<Value>]
    let isSelected: (Value) -> Bool
    let toggle: (Value) -> Void
    var minWidth: CGFloat = 36

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                PillSegment(
                    label: option.label,
                    isSelected: isSelected(option.value),
                    minWidth: minWidth,
                    idleOpacity: 0.07
                ) {
                    toggle(option.value)
                }
            }
        }
        .fixedSize()
    }
}

private struct PillSegment: View {
    let label: String
    let isSelected: Bool
    let minWidth: CGFloat
    /// Fill of an unselected segment (0 inside a segmented track, faint for free-standing chips).
    var idleOpacity: Double = 0
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @ViewLocal.State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.white : (isHovering ? Color.primary : Color.secondaryText))
                .frame(minWidth: minWidth)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(isHovering ? idleOpacity + 0.07 : idleOpacity))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovering = $0 && isEnabled }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
