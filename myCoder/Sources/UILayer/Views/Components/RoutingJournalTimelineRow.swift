import SwiftUI

/// One already projected record from the existing local routing journal.
/// No new data source, provider lookup, timer, action or model invocation.
package struct RoutingJournalTimelineRow: View {
    package let entry: RoutingJournalTimelinePresentation.Row

    private var outcomeLabel: String {
        switch entry.outcome {
        case .completionRecorded: L.t("Route completion recorded")
        case .errorRecorded: L.t("Route error recorded")
        case .noTerminalRecord: L.t("No terminal route record")
        }
    }

    private var outcomeIcon: String {
        switch entry.outcome {
        case .completionRecorded: "clock"
        case .errorRecorded: "exclamationmark.circle"
        case .noTerminalRecord: "questionmark.circle"
        }
    }

    private var outcomeColor: Color {
        switch entry.outcome {
        case .completionRecorded: Color.mimo.textSecondary
        case .errorRecorded: Color.mimo.warning
        case .noTerminalRecord: Color.mimo.textMuted
        }
    }

    private var unknown: String { L.t(AppLocalizationKey.locSkillCatalogNotRecorded) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: outcomeIcon)
                    .foregroundColor(outcomeColor)
                Text(L.t(entry.role.displayName))
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer(minLength: 4)
                Text(outcomeLabel)
                    .foregroundColor(outcomeColor)
            }
            .interfaceFont(size: 10, weight: .medium)
            Text(verbatim: [entry.providerID ?? unknown, entry.modelID ?? unknown].joined(separator: " · "))
                .foregroundColor(Color.mimo.textSecondary)
                .lineLimit(2)
            line(L.t("Recorded route node ID"), entry.recordedNodeID ?? unknown)
            line(L.t("Recorded start (UTC)"), entry.startUTC ?? unknown)
            line(L.t("Recorded end (UTC)"), entry.finishUTC ?? unknown)
            line(L.t("Recorded wall interval"), entry.recordedIntervalSeconds.map {
                String(format: "%.3f s", $0)
            } ?? unknown)
            if entry.inputTokens != nil || entry.outputTokens != nil {
                Text(verbatim: "↓\(entry.inputTokens.map { String($0) } ?? "—") ↑\(entry.outputTokens.map { String($0) } ?? "—")")
                    .foregroundColor(Color.mimo.textMuted)
            }
            if let reason = entry.errorReason {
                Text(verbatim: reason)
                    .foregroundColor(Color.mimo.warning)
                    .lineLimit(3)
                    .help(Text(verbatim: reason))
            }
            if entry.reasonOmitted {
                Text(L.t("Part of the recorded error reason is omitted"))
                    .foregroundColor(Color.mimo.textMuted)
            }
        }
        .interfaceFont(size: 9)
        .padding(.vertical, 3)
    }

    /// - Input: explicit recorded field and its printable value.
    /// - Output: read-only metadata label, wrapping instead of hiding its source.
    /// - What: no state mutation or interpretation of supplied text.
    /// - Dependencies: existing palette and interface font.
    private func line(_ title: String, _ value: String) -> some View {
        Text(verbatim: title + ": " + value)
            .foregroundColor(Color.mimo.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
