import AppKit
import SwiftUI

/// An explicit passive mounted-fixture observation port. The production
/// caller leaves it nil; an injected observer receives the real Button's
/// primitive configuration, never a separately reimplemented action.
package struct MountedControlReceiptPort {
    let update: @MainActor (String, NSView, PrimitiveButtonStyleConfiguration?, String?) -> Void

    package init(update: @escaping @MainActor
                 (String, NSView, PrimitiveButtonStyleConfiguration?, String?) -> Void) {
        self.update = update
    }
}

@MainActor
private struct MountedControlReceiptMarker: NSViewRepresentable {
    let id: String
    let port: MountedControlReceiptPort
    let configuration: PrimitiveButtonStyleConfiguration?
    let text: String?

    /// - Input: the observed control configuration and native marker context.
    /// - Output: a native marker associated with the scoped receipt.
    /// - What: creates an inert background marker; it cannot perform actions.
    /// - Dependencies: MountedControlReceiptPort and NSView.
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        port.update(id, view, configuration, text)
        return view
    }

    /// - Input: the same mounted native marker and latest control data.
    /// - Output: an updated observer receipt.
    /// - What: refreshes the actual configuration without creating a replacement action.
    /// - Dependencies: MountedControlReceiptPort.
    func updateNSView(_ view: NSView, context: Context) {
        port.update(id, view, configuration, text)
    }
}

/// Test-only primitive style observes the existing Button's actual trigger
/// and mounts its actual label. The normal style stays untouched without a port.
@MainActor
private struct MountedControlCaptureStyle: PrimitiveButtonStyle {
    let id: String
    let port: MountedControlReceiptPort
    @Environment(\.isEnabled) private var isEnabled

    /// - Input: the actual primitive Button configuration.
    /// - Output: the existing label with an inert native receipt marker.
    /// - What: observes the mounted enabled trigger without a parallel action.
    /// - Dependencies: PrimitiveButtonStyle and MountedControlReceiptMarker.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                MountedControlReceiptMarker(id: id, port: port,
                                            configuration: isEnabled ? configuration : nil, text: nil)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

extension View {
    /// - Input: control identity and optional explicit observation port.
    /// - Output: the same control with production or scoped observation style.
    /// - What: preserves normal hand-cursor behavior unless a fixture injects observation.
    /// - Dependencies: HandCursorButtonStyle and MountedControlCaptureStyle.
    @MainActor @ViewBuilder
    func mountedControlButtonStyle(_ id: String, port: MountedControlReceiptPort?) -> some View {
        if let port {
            buttonStyle(MountedControlCaptureStyle(id: id, port: port))
        } else {
            buttonStyle(HandCursorButtonStyle())
        }
    }

    /// - Input: actual rendered content identity/text and optional observation port.
    /// - Output: the same content, with marker only for explicit observation.
    /// - What: provides a native mounted text witness without changing normal layout.
    /// - Dependencies: MountedControlReceiptMarker.
    @MainActor @ViewBuilder
    func mountedControlReceipt(_ id: String, text: String, port: MountedControlReceiptPort?) -> some View {
        if let port {
            background {
                MountedControlReceiptMarker(id: id, port: port, configuration: nil, text: text)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } else {
            self
        }
    }
}
