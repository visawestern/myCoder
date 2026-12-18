import SwiftUI

extension SpecWizardContent {
    // MARK: Persistence

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отменяет прошлое сохранение и через 350 мс сохраняет черновик.
    /// - Dependencies: `saveTask`, `saveState`, `Task.sleep`, `@MainActor`.
    package func scheduleSave() {
        saveTask?.cancel()
        saveState = .saving
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            saveState = session.saveDraft() ? .saved : .failed
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отменяет отложенное и сохраняет сразу, выставляя статус saved/failed.
    /// - Dependencies: `session.saveDraft`, `saveState`.
    package func saveNow() {
        saveTask?.cancel()
        saveState = session.saveDraft() ? .saved : .failed
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: принудительно завершает визард и сообщает AppState.
    /// - Dependencies: `session.finishWizard`, `appState.finishSpecWizard`.
    package func forceFinish() {
        guard session.finishWizard(forced: true) else { return }
        appState.finishSpecWizard(for: session.projectPath)
    }
}
