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
