import SwiftUI
import MyCoderCore

/// Metadata-only status of a recorded report, not a verdict for the model output.
package struct ContextAssemblyRecordedStatusBadge: View {
    package let summary: ContextAssemblyRecordedSummary
    package let language: AppLanguage

    /// - Input: the metadata-only summary and explicit language.
    /// - Output: recorded status with presentation-only styling.
    /// - What: never turns a recorded stage into proof of execution.
    /// - Dependencies: ContextAssemblyRecordedSummary.
    package init(summary: ContextAssemblyRecordedSummary, language: AppLanguage) {
        self.summary = summary
        self.language = language
    }

    package var label: String { summary.statusLabel(language: language) }

    package var symbolName: String {
        switch summary.state {
        case .noRecordedStages: return "questionmark.circle"
        case .recordedIssues: return "exclamationmark.triangle.fill"
        case .unfinished: return "clock"
        case .recordedSkips: return "minus.circle"
        case .allRecordedDone: return "checkmark.circle.fill"
        }
    }

    private var tint: Color {
        switch summary.state {
        case .recordedIssues: return Color.mimo.warning
        case .allRecordedDone: return Color.mimo.success
        case .noRecordedStages, .unfinished, .recordedSkips: return Color.mimo.textMuted
        }
    }

    package var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: label)
                .interfaceFont(size: 10)
                .lineLimit(1)
            Image(systemName: symbolName)
                .interfaceFont(size: 10)
                .accessibilityHidden(true)
        }
        .foregroundColor(tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .layoutPriority(1)
    }
}

/// The recorded totals are displayed only with the existing expanded report.
package struct ContextAssemblyRecordedDetails: View {
    package let summary: ContextAssemblyRecordedSummary
    package let language: AppLanguage

    /// - Input: the metadata-only report summary and language.
    /// - Output: recorded counts, duration and source notice.
    /// - What: does not access stage payload or model/provider state.
    /// - Dependencies: ContextAssemblyRecordedSummary.
    package init(summary: ContextAssemblyRecordedSummary, language: AppLanguage) {
        self.summary = summary
        self.language = language
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: summary.countsLabel(language: language))
            Text(verbatim: summary.durationLabel(language: language))
            Text(verbatim: ContextAssemblyRecordedSummary.sourceNotice(language: language))
        }
        .interfaceFont(size: 11)
        .foregroundColor(Color.mimo.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
