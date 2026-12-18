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
        guard !isInstalled else { return }
        seedWatch(question: appState.pendingQuestionRequest, loading: appState.isLoading)

        var subscriptions: [AnyCancellable] = []
        appState.$pendingQuestionRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in self?.questionChanged(request) }
            .store(in: &subscriptions)
        appState.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in self?.loadingChanged(loading) }
            .store(in: &subscriptions)

        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("myCoderGoalStoreChanged"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.publishGoalChanged()
        }
        if !adoptSubscriptions(subscriptions, goalObserver: observer) {
            subscriptions.forEach { $0.cancel() }
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
