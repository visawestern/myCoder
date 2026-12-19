import Combine
import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension AppEventBus {
    /// - Input: `appState` — состояние приложения-источник событий.
    /// - Output: нет — подписки живут в шине до конца процесса.
    /// - What: подписывается на `pendingQuestionRequest` и `isLoading`
    ///   (diff-публикации), а также на уведомления смены стора целей.
    ///   Повторный вызов — no-op.
    /// - Dependencies: Combine, `GoalStore`, NotificationCenter.
    @MainActor
    package func install(appState: AppState) {
        install(generation: appState.generation,
                initialQuestion: appState.pendingQuestionRequest,
                questions: appState.$pendingQuestionRequest.eraseToAnyPublisher())
    }

    /// - Input: владельцы генерации и вопросов, источник уведомлений.
    /// - Output: нет — шина удерживает подписки.
    /// - What: задаёт начальную точку без события и слушает оба источника.
    /// - Dependencies: Combine, NotificationCenter.
    @MainActor
    func install(generation: GenerationState,
                 initialQuestion: PendingQuestionRequest?,
                 questions: AnyPublisher<PendingQuestionRequest?, Never>,
                 notifications: NotificationCenter = .default) {
        guard !isInstalled else { return }
        seedWatch(question: initialQuestion, loading: generation.isLoading)

        var subscriptions: [AnyCancellable] = []
        questions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in self?.questionChanged(request) }
            .store(in: &subscriptions)
        generation.loadingChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in self?.loadingChanged(loading) }
            .store(in: &subscriptions)

        let observer = notifications.addObserver(
            forName: Notification.Name("myCoderGoalStoreChanged"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.publishGoalChanged()
        }
        if !adoptSubscriptions(subscriptions, goalObserver: observer) {
            subscriptions.forEach { $0.cancel() }
            notifications.removeObserver(observer)
        }
    }
}
