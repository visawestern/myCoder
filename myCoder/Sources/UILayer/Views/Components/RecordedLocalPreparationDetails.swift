import SwiftUI
import MyCoderCore

/// An optional diagnostic in the existing raw-answer inspection, not part of
/// the model request or the ordinary formatted row's first paint.
struct RecordedLocalPreparationDetails: View {
    let attempts: RecordedLocalPreparationAttempts?

    var body: some View {
        let labels = RecordedLocalPreparationLabels(attempts: attempts, language: LocalizationRuntime.currentLanguage)
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: labels.heading)
                .fontWeight(.semibold)
            ForEach(Array(labels.details.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
            }
            Text(verbatim: labels.limitation)
        }
        .interfaceFont(size: 11)
        .foregroundColor(Color.mimo.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
