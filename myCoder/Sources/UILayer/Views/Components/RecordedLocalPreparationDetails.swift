import SwiftUI
import MyCoderCore

/// An optional diagnostic in the existing raw-answer inspection, not part of
/// the model request or the ordinary formatted row's first paint.
struct RecordedLocalPreparationDetails: View {
    let attempts: RecordedLocalPreparationAttempts?

    var body: some View {
        RecordedLocalPreparationDetailsContent(attempts: attempts,
            language: LocalizationRuntime.currentLanguage, textSecondary: Color.mimo.textSecondary)
    }
}

/// The existing passive detail content with exactly the same production
/// appearance. Explicit inputs avoid consulting global appearance or prefs
/// when rendering an isolated synthetic row.
struct RecordedLocalPreparationDetailsContent: View {
    let attempts: RecordedLocalPreparationAttempts?
    let language: AppLanguage
    let textSecondary: Color

    var body: some View {
        let labels = RecordedLocalPreparationLabels(attempts: attempts, language: language)
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: labels.heading)
                .fontWeight(.semibold)
            ForEach(Array(labels.details.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
            }
            Text(verbatim: labels.limitation)
        }
        .interfaceFont(size: 11)
        .foregroundColor(textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
