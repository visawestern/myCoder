import SwiftUI

/// Временный статус рядом с «Генерация...» (owner 2026-12-15): ошибка
/// запроса и ближайший повтор, ожидание одобрения. Пусто — ничего не видно.
/// Отдельная вью, чтобы перерисовывалась только она, а не вся лента чата.
package struct GenerationStatusText: View {
    @ObservedObject private var store = GenerationLogStore.shared
    package let sessionID: String?

    package init(sessionID: String?) {
        self.sessionID = sessionID
    }

    package var body: some View {
        if let sessionID, let status = store.status(sessionID: sessionID) {
            Text(status)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.warning)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .accessibilityIdentifier("chatGenerationStatus")
        }
    }
}
