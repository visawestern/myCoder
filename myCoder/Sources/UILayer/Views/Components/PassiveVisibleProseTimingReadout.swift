import Foundation
import SwiftUI

/// Deliberately opt-in local diagnostic: read once on explicit button press.
/// No per-frame updates, no telemetry, no chat text/IDs/paths, no feed overlay.
@MainActor
package struct PassiveVisibleProseTimingReadout: View {
    package let timing: PassiveVisibleProseOpeningTiming
    @State private var result: PassiveVisibleProseOpeningTiming.Snapshot?

    package var body: some View {
        HStack(spacing: 4) {
            Button(L.t("Read visible prose timing")) {
                result = timing.snapshot()
            }
            .buttonStyle(.plain)
            #if DEBUG
            if OpeningProbePin.enabled { OpeningProbePin().frame(width: 32, height: 18) }
            #endif
            Spacer(minLength: 0)
            if let result {
                Text(verbatim: label(result))
                    .lineLimit(2)
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    /// - Input: one content-free snapshot read by the user.
    /// - Output: status, number of samples/attempts, last successful milliseconds.
    /// - What: previous elapsed value is explicitly distinguished from pending/failed attempts.
    /// - Dependencies: ContinuousClock Duration and localization.
    private func label(_ result: PassiveVisibleProseOpeningTiming.Snapshot) -> String {
        let status: String
        switch result.status {
        case .idle: status = L.t("Idle")
        case .awaitingProse: status = L.t("Awaiting prose draw")
        case .recorded: status = L.t("Recorded")
        case .cancelled: status = L.t("Cancelled")
        case .timedOut: status = L.t("Timed out")
        case .unverifiedDraw: status = L.t("Unverified initial draw")
        }
        let count = "\(result.samples)/\(result.attempts)"
        guard let elapsed = result.lastSuccessfulElapsed else { return "\(status) · \(count)" }
        let parts = elapsed.components
        let milliseconds = Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
        return "\(status) · \(count) · \(L.t("Last sample")) \(String(format: "%.1f ms", milliseconds))"
    }
}

#if DEBUG
/// Opt-in only for local debug acceptance. The operator chooses whether
/// this one window should remain visible during the native draw run.
private struct OpeningProbePin: NSViewRepresentable {
    static let enabled = ProcessInfo.processInfo.environment["MYCODER_QA_OPENING_METRICS"] == "1"

    final class Pin: NSButton {
        private var prior: (NSWindow.Level, NSWindow.CollectionBehavior)?

        /// - Input: Explicit click in this QA window. - Output: Toggle this window's level.
        /// - What: Keep actual foreground samples available while other apps have focus.
        /// - Dependencies: AppKit. No global window lookup or other window changes.
        @objc func toggleLevel() {
            guard let window else { return }
            if let prior {
                window.level = prior.0
                window.collectionBehavior = prior.1
                self.prior = nil
                title = "↑"
            } else {
                prior = (window.level, window.collectionBehavior)
                window.collectionBehavior.remove(.moveToActiveSpace)
                window.collectionBehavior.insert(.canJoinAllSpaces)
                window.level = .floating
                window.orderFrontRegardless()
                title = "↓"
            }
        }
    }

    /// - Input: Local diagnostic view context. - Output: Manual window pin.
    /// - What: No automatic activation or focus steal. - Dependencies: NSButton.
    func makeNSView(context: Context) -> Pin {
        let pin = Pin()
        pin.title = "↑"
        pin.setAccessibilityIdentifier("openingProbePin")
        pin.bezelStyle = .inline
        pin.target = pin
        pin.action = #selector(Pin.toggleLevel)
        return pin
    }

    /// - Input: Existing button. - Output: None.
    /// - What: Preserve manual selection across body updates. - Dependencies: SwiftUI.
    func updateNSView(_ nsView: Pin, context: Context) {}
}
#endif
