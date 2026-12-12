import SwiftUI

/// Заметка автоответа оркестратора в ленте (F7, owner 2026-12-12).
///
/// Пока внутренняя модель думает — строка с индикатором; после ответа —
/// итог и закрытый по умолчанию спойлер с рассуждением модели.
struct OrchestratorNoteView: View {
    let text: String
    @State private var isExpanded = false

    var body: some View {
        let parts = OrchestratorNoteLogic.parts(text)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if OrchestratorNoteLogic.isThinking(parts.header) {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(parts.header)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !parts.details.isEmpty {
                DisclosureGroup(isExpanded: $isExpanded) {
                    Text(parts.details)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                } label: {
                    Text(L.t(AppLocalizationKey.locOrchestratorDetails))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
