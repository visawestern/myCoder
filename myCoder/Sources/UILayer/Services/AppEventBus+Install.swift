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
        lock.lock()
        let already = !cancellables.isEmpty
        lock.unlock()
        guard !already else { return }
        questionTracker.last = appState.pendingQuestionRequest
        loadingTracker.last = appState.isLoading

        appState.$pendingQuestionRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in self?.questionChanged(request) }
            .store(in: &cancellables)
        appState.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in self?.loadingChanged(loading) }
            .store(in: &cancellables)

        goalObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("myCoderGoalStoreChanged"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.publishGoalChanged()
        }
    }
}
