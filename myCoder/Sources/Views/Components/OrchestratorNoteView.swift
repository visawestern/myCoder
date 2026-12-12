import SwiftUI

/// Заметка автоответа оркестратора в ленте (F7, owner 2026-12-12).
///
/// Пока внутренняя модель думает — строка с индикатором и раскрытый
/// спойлер, где рассуждение пишется на глазах (как у основной модели);
/// после ответа спойлер закрывается, если пользователь его не трогал.
struct OrchestratorNoteView: View {
    let text: String
    /// Выбор пользователя; nil — по умолчанию (раскрыт, пока модель думает).
    @State private var userExpanded: Bool?

    var body: some View {
        let parts = OrchestratorNoteLogic.parts(text)
        let thinking = OrchestratorNoteLogic.isThinking(parts.header)
        let expanded = Binding(
            get: { userExpanded ?? thinking },
            set: { userExpanded = $0 }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if thinking {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(parts.header)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !parts.details.isEmpty {
                DisclosureGroup(isExpanded: expanded) {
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
