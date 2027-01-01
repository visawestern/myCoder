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
    private let controlReceipt: MountedControlReceiptPort?
    package let text: String
    /// Ключ спойлера в `ChatSpoilerStore` (сообщение + сегмент).
    package let spoilerID: String
    /// Выбор пользователя; nil — по умолчанию (раскрыт, пока модель думает).
    /// Зеркало `ChatSpoilerStore`: строка, выгруженная при прокрутке или
    /// срезе окна, при возврате открывается так же, как её оставили.
    @State private var userExpanded: Bool?

    /// - Input: текст заметки, ключ спойлера и необязательный наблюдатель mounted fixture.
    /// - Output: вью заметки; начальное раскрытие — выбор из `ChatSpoilerStore`.
    /// - What: восстанавливает выбор пользователя при пересоздании строки.
    /// - Dependencies: `ChatSpoilerStore`.
    package init(text: String, spoilerID: String, spoilers: ChatSpoilerStore? = nil,
                 controlReceipt: MountedControlReceiptPort? = nil) {
        self.spoilers = spoilers
        self.controlReceipt = controlReceipt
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
                    .mountedControlReceipt("orchestrator.note.\(spoilerID).header",
                                           text: parts.header, port: controlReceipt)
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
                        .mountedControlReceipt("orchestrator.note.\(spoilerID).detail",
                                               text: parts.details, port: controlReceipt)
                } label: {
                    Text(L.t(AppLocalizationKey.locOrchestratorDetails))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .disclosureGroupStyle(OrchestratorDetailsDisclosureStyle(
                    controlID: "orchestrator.note.\(spoilerID).toggle", port: controlReceipt))
            }
        }
        .padding(.vertical, 2)
    }
}
