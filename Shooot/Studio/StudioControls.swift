import SwiftUI

/// Colours of the studio window (from the approved mockup).
enum StudioColors {
    static let window = Color(red: 0.078, green: 0.078, blue: 0.082)
    static let inspector = Color(red: 0.098, green: 0.098, blue: 0.106)
    static let timeline = Color(red: 0.067, green: 0.067, blue: 0.071)
    static let separator = Color.white.opacity(0.08)
    static let clip = Color(red: 0.169, green: 0.227, blue: 0.333)
    static let clipAlt = Color(red: 0.192, green: 0.278, blue: 0.431)
    static let fastClip = Color(red: 0.227, green: 0.208, blue: 0.314)
}

/// Segmented choice: the selected option in signal yellow on a raised chip.
struct StudioSegmented<Value: Hashable>: View {
    let options: [(value: Value, label: Text)]
    @Binding var selection: Value
    var fill = false
    var readout = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
                    option.label
                        .font(readout ? Theme.readout(11, selected ? .semibold : .medium) : .system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.signal : .white.opacity(0.6))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(selected ? 0.12 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.06)))
    }
}

/// On/off switch: signal yellow when on (the mockup's toggle).
struct StudioSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer(minLength: 8)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? Theme.signal : Color.white.opacity(0.16))
                    Circle()
                        .fill(configuration.isOn ? Color(white: 0.08) : Color.white.opacity(0.85))
                        .frame(width: 14, height: 14)
                        .padding(2)
                }
                .frame(width: 30, height: 18)
                .animation(Motion.reduced ? nil : .snappy(duration: 0.15), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
    }
}

/// Thin slider (4 pt track, white knob) with begin/end callbacks for undo grouping.
struct StudioSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isDragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fraction = CGFloat((value - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9))
            let x = min(max(fraction, 0), 1) * width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12)).frame(height: 4)
                Capsule().fill(.white.opacity(0.7)).frame(width: x, height: 4)
                Circle().fill(.white).frame(width: 14, height: 14).offset(x: x - 7)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let f = min(max(drag.location.x / width, 0), 1)
                        value = range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 16)
        .accessibilityRepresentation {
            Slider(value: $value, in: range) { editing in onEditingChanged(editing) }
        }
    }
}

/// Label + readout above a slider (the mockup's "Scale 1.8×").
struct StudioSliderRow: View {
    let label: LocalizedStringKey
    let readout: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Text(verbatim: readout).font(Theme.readout(11)).foregroundStyle(.white.opacity(0.86))
            }
            StudioSlider(value: $value, range: range, onEditingChanged: onEditingChanged)
                .accessibilityLabel(Text(label))
        }
    }
}

/// A label on the left, a control on the right.
struct StudioRow<Content: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        HStack {
            Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 8)
            content
        }
    }
}

/// Small outlined button (inspector and timeline toolbars).
struct StudioOutlineButtonStyle: ButtonStyle {
    var height: CGFloat = 26
    var fill = false

    func makeBody(configuration: Configuration) -> some View {
        StudioOutlineLabel(configuration: configuration, height: height, fill: fill)
    }

    private struct StudioOutlineLabel: View {
        let configuration: ButtonStyleConfiguration
        let height: CGFloat
        let fill: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(isEnabled ? (configuration.isPressed ? 0.55 : 0.8) : 0.3))
                .padding(.horizontal, 10)
                .frame(maxWidth: fill ? .infinity : nil)
                .frame(height: height)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(configuration.isPressed ? 0.06 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

/// Section title of the inspector.
struct StudioSectionTitle: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.86))
    }
}

/// Hairline between inspector sections.
struct StudioDivider: View {
    var body: some View { Rectangle().fill(StudioColors.separator).frame(height: 1) }
}
