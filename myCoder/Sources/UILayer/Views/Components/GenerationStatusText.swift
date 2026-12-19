import SwiftUI

/// Временный статус рядом с «Генерация...» (owner 2026-12-15): ошибка
/// запроса и ближайший повтор, ожидание одобрения. Пусто — ничего не видно.
/// Отдельная вью, чтобы перерисовывалась только она, а не вся лента чата.
/// Кнопка «Повторить сейчас» (книга, п. 1.2) прерывает паузу перед следующей
/// попыткой и не ждёт её конца.
package struct GenerationStatusText: View {
    @ObservedObject private var store: GenerationLogStore
    package let sessionID: String?

    package let retrySignal: RetryNowSignal

    package init(sessionID: String?, retrySignal: RetryNowSignal, store: GenerationLogStore) {
        self._store = ObservedObject(wrappedValue: store)
        self.retrySignal = retrySignal
        self.sessionID = sessionID
    }

    package var currentStatus: String? {
        sessionID.flatMap { store.status(sessionID: $0) }
    }

    package var body: some View {
        if let status = currentStatus {
            HStack(spacing: 6) {
                Text(status)
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.warning)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("chatGenerationStatus")
                if retrySignal.isWaiting {
                    Button(L.t("Retry now")) {
                        if retrySignal.isWaiting { retrySignal.request() }
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .interfaceFont(size: 11)
                    .accessibilityIdentifier("chatRetryNowButton")
                }
            }
        }
    }
}

/// Подпись «Генерация…» из единого состояния хода (книга, п. 4.3): фаза
/// (`requesting…`, `streaming…`, `running grep…`, `waiting for approval…`)
/// вместо набора флагов; у терминальных фаз — прежняя строка.
package struct GenerationPhaseText: View {
    /// Сервисы окна; фазы — `@Observable`, смена фазы перерисует подпись.
    /// Без окна приложения фаз нет — показывается прежняя строка.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    package let sessionID: String?

    private var center: TurnPhaseCenter? { environment?.turnPhases }

    package init(sessionID: String?) {
        self.sessionID = sessionID
    }

    package var body: some View {
        if center?.phase(for: sessionID) == nil {
            // Фазы ещё нет (другой маршрут) — прежняя строка.
            Text(L.t(AppLocalizationKey.statusBarGenerating))
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.brand)
                .accessibilityIdentifier("chatGenerationPhase")
        } else if let label = center?.label(for: sessionID) {
            Text(label)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.brand)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("chatGenerationPhase")
        }
        // Терминальная фаза: индикатор уже скрывается флагом стриминга,
        // старая строка «Генерация…» рядом с ошибкой не нужна.
    }
}
