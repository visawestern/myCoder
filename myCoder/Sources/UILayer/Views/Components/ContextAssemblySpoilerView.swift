import SwiftUI

/// Спойлер сборки контекста в чате: те же этапы, что видны в журнале
/// композера, но внутри сообщения ассистента и с сохранением выбора
/// раскрытия в `ChatSpoilerStore` (как у reasoning/tool спойлеров).
package struct ContextAssemblySpoilerView: View {
    /// Выборы пользователя по спойлерам окна (книга, п. 3.4); nil — без памяти
    /// (вью вне окна приложения).
    private let spoilers: ChatSpoilerStore?
    package let report: ContextAssemblyReport
    /// Стабильный ключ выбора пользователя (сообщение + сегмент).
    package let spoilerID: String
    @State private var isExpanded: Bool
    @State private var expandedEntryID: String?

    /// - Input: `report` — отчёт сборки контекста из части сообщения;
    ///   `spoilerID` — стабильный ключ спойлера.
    /// - Output: вью спойлера; в истории закрыт, явный выбор пользователя
    ///   берётся из `ChatSpoilerStore`.
    /// - What: переиспользует строки `ContextAssemblyEntryRow` (запрос →
    ///   обработка → результат), ничего не синтезирует.
    /// - Dependencies: `ContextAssemblyLogLogic`, `ContextAssemblyEntryRow`,
    ///   `ChatSpoilerStore`.
    package init(report: ContextAssemblyReport, spoilerID: String, spoilers: ChatSpoilerStore? = nil) {
        self.spoilers = spoilers
        self.report = report
        self.spoilerID = spoilerID
        _isExpanded = State(initialValue: ChatSpoilerStateLogic.isExpanded(
            userValue: spoilers?.userValue(for: spoilerID),
            isActiveDefault: false
        ))
    }

    private var entries: [ContextAssemblyLogLogic.Entry] {
        ContextAssemblyLogLogic.displayEntries(from: report)
    }

    private var headerTitle: String {
        let title = L.t(AppLocalizationKey.locContextAssemblyLog)
        guard !report.summary.isEmpty else { return title }
        return "\(title) · \(report.summary)"
    }

    /// - Input: `toggle` — нет входов.
    /// - Output: нет.
    /// - What: переключает раскрытие и фиксирует выбор в ChatSpoilerStore.
    /// - Dependencies: ChatSpoilerStore.
    private func toggle() {
        let newValue = !isExpanded
        spoilers?.setExpanded(newValue, spoilerID: spoilerID)
        withAnimation(SpoilerExpandLogic.animation) { isExpanded = newValue }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .interfaceFont(size: 10, weight: .semibold)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)
                    Image(systemName: "square.stack.3d.up")
                        .interfaceFont(size: 11)
                    Text(headerTitle)
                        .interfaceFont(size: 12, weight: .medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if report.hasProblems {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.warning)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.success)
                    }
                }
                .foregroundColor(Color.mimo.thinking)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        ContextAssemblyEntryRow(
                            entry: entry,
                            isExpanded: expandedEntryID == entry.id.uuidString
                        ) {
                            expandedEntryID = expandedEntryID == entry.id.uuidString
                                ? nil
                                : entry.id.uuidString
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(Color.mimo.thinking.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.mimo.thinking.opacity(0.35), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
