import SwiftUI
import MyCoderCore

/// Read-only details scoped to the physical assistant selected by the caller.
struct RecordedAPIAttemptDetails: View {
    let message: Message
    var language: AppLanguage? = nil
    var textSecondary: Color? = nil

    var body: some View {
        let selectedLanguage = language ?? LocalizationRuntime.currentLanguage
        let labels = RecordedAPIAttemptLabels(message: message, language: selectedLanguage)
        VStack(alignment: .leading, spacing: 6) {
            Text(labels.title).fontWeight(.semibold)
            if labels.rows.isEmpty {
                Text(PointCopy.usageUnknown.localized(selectedLanguage))
            } else {
                Text(labels.note)
                ForEach(Array(labels.rows.enumerated()), id: \.offset) { _, row in
                    Text(row.title).fontWeight(.medium)
                    Text(row.timing).monospacedDigit()
                    if row.reports.isEmpty {
                        Text(PointCopy.usageUnknown.localized(selectedLanguage))
                    }
                    ForEach(row.reports, id: \.self) { report in
                        Text(report).monospacedDigit()
                    }
                }
            }
        }
        .interfaceFont(size: 11)
        .foregroundColor(textSecondary ?? Color.mimo.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}
