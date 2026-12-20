import SwiftUI

/// Заметка автоответа оркестратора в ленте (F7, owner 2026-12-12).
///
/// Пока внутренняя модель думает — строка с индикатором и раскрытый
/// спойлер, где рассуждение пишется на глазах (как у основной модели);
/// после ответа спойлер закрывается, если пользователь его не трогал.
package struct OrchestratorNoteView: View {
    /// Выборы пользователя по спойлерам окна (книга, п. 3.4); nil — без памяти
    /// (вью вне окна приложения).
    private let spoilers: ChatSpoilerStore?
    package let text: String
    /// Ключ спойлера в `ChatSpoilerStore` (сообщение + сегмент).
    package let spoilerID: String
    /// Выбор пользователя; nil — по умолчанию (раскрыт, пока модель думает).
    /// Зеркало `ChatSpoilerStore`: строка, выгруженная при прокрутке или
    /// срезе окна, при возврате открывается так же, как её оставили.
    @State private var userExpanded: Bool?

    /// - Input: текст заметки, ключ спойлера.
    /// - Output: вью заметки; начальное раскрытие — выбор из `ChatSpoilerStore`.
    /// - What: восстанавливает выбор пользователя при пересоздании строки.
    /// - Dependencies: `ChatSpoilerStore`.
    package init(text: String, spoilerID: String, spoilers: ChatSpoilerStore? = nil) {
        self.spoilers = spoilers
        self.text = text
        self.spoilerID = spoilerID
        _userExpanded = State(initialValue: spoilers?.userValue(for: spoilerID))
    }

    package var body: some View {
        let parts = OrchestratorNoteLogic.parts(text)
        let thinking = OrchestratorNoteLogic.isThinking(parts.header)
        let expanded = Binding(
            get: { userExpanded ?? thinking },
            set: { newValue in
                userExpanded = newValue
                spoilers?.setExpanded(newValue, spoilerID: spoilerID)
            }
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
