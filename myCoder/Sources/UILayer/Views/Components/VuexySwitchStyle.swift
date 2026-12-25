import SwiftUI

/// Vuexy-style switch: a green capsule with a white knob. Sized ~30% larger
/// than the system macOS switch so it reads as the primary row control.
package struct VuexySwitchStyle: ToggleStyle {
    package var onColor: Color
    package var offColor: Color
    package var width: CGFloat = 44
    package var height: CGFloat = 26
    /// Gap between the label and the switch. Icon-only switches use 0 so the
    /// control stays exactly the size of its capsule.
    package var labelSpacing: CGFloat = 7
    private let capturePress: (@MainActor (PrimitiveButtonStyleConfiguration) -> Void)?

    package init(onColor: Color = Color.mimo.success, offColor: Color = Color.mimo.textMuted.opacity(0.28),
                 width: CGFloat = 44, height: CGFloat = 26, labelSpacing: CGFloat = 7,
                 capturePress: (@MainActor (PrimitiveButtonStyleConfiguration) -> Void)? = nil) {
        self.onColor = onColor
        self.offColor = offColor
        self.width = width
        self.height = height
        self.labelSpacing = labelSpacing
        self.capturePress = capturePress
    }

    /// - Input: `configuration` — состояние тумблера и label.
    /// - Output: вью тумблера с подписью.
    /// - What: рисует капсулу с кружком и переключает isOn по нажатию.
    /// - Dependencies: `labelSpacing`, `width`, `height`, `onColor`, `offColor`.
    package func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: labelSpacing) {
            if labelSpacing > 0 {
                configuration.label
            }
            switchButton(configuration)
        }
        .animation(.easeInOut(duration: 0.16), value: configuration.isOn)
        // Keep a single native accessibility toggle rather than an unlabeled
        // visual button with a numeric string. Both use the same binding.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
            .toggleStyle(.switch)
        }
    }

    /// - Input: the actual toggle configuration and optional isolated capture.
    /// - Output: the existing visual switch button.
    /// - What: keeps the production plain style and captures only an explicitly supplied fixture action.
    /// - Dependencies: SwiftUI ToggleStyle and PrimitiveButtonStyle.
    @ViewBuilder
    private func switchButton(_ configuration: Configuration) -> some View {
        let control = Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? onColor : offColor)
                    .frame(width: width, height: height)
                Circle()
                    .fill(Color.white)
                    .frame(width: height - 4, height: height - 4)
                    .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 1)
                    .padding(2)
            }
            .contentShape(Capsule())
        }
        if let capturePress {
            control.buttonStyle(PassivePressCaptureStyle(capture: capturePress))
        } else {
            control.buttonStyle(.plain)
        }
    }

    private struct PassivePressCaptureStyle: PrimitiveButtonStyle {
        let capture: @MainActor (Configuration) -> Void

        /// - Input: SwiftUI's actual visual button configuration.
        /// - Output: its label with a passive observation callback.
        /// - What: makes the existing action available without triggering it on mount.
        /// - Dependencies: SwiftUI PrimitiveButtonStyle.
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { capture(configuration) }
        }
    }
}

extension ToggleStyle where Self == VuexySwitchStyle {
    /// Switch rendered at the size of the old status dot (user directive:
    /// one single control everywhere, no dots next to a bigger switch).
    package static var dotSized: VuexySwitchStyle {
        VuexySwitchStyle(width: 20, height: 12, labelSpacing: 0)
    }
}
