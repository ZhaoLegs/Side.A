import SwiftUI

/// A quick press and soft release shared by transport controls and album covers.
struct PressShrinkButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressedScale: CGFloat = 0.85

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        let animation: Animation = isPressed
            ? .easeOut(duration: 0.07)
            : .spring(response: 0.24, dampingFraction: 0.82)
        configuration.label
            .animation(reduceMotion ? nil : animation) { label in
                label.scaleEffect(isPressed && !reduceMotion ? pressedScale : 1)
            }
            .preference(key: GlassCapsulePressPreferenceKey.self, value: isPressed)
    }
}

extension ButtonStyle where Self == PressShrinkButtonStyle {
    static var pressShrink: PressShrinkButtonStyle { PressShrinkButtonStyle() }
}

struct GlassCapsulePressPreferenceKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

func musicTime(_ seconds: TimeInterval) -> String {
    let value = seconds.isFinite ? Int(max(0, seconds)) : 0
    return String(format: "%d:%02d", value / 60, value % 60)
}
