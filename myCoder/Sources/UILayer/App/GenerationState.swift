import Combine
import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Состояние генерации по чатам: идёт ли ход, сборка контекста, этапы подготовки, журнал сборки, шаги выполнения.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class GenerationState {
    package var isStreaming: Bool = false
    @ObservationIgnored private let loadingSubject = PassthroughSubject<Bool, Never>()

    package var isLoading: Bool = false {
        didSet {
            if oldValue != isLoading { loadingSubject.send(isLoading) }
        }
    }

    /// Actual changes, without replaying the initial value. The bus seeds its own diff.
    package var loadingChanges: AnyPublisher<Bool, Never> {
        loadingSubject.eraseToAnyPublisher()
    }
    /// Sessions with a live model turn (streaming or waiting for a plan
    /// question); the sidebar shows an activity indicator on those rows.
    package var streamingSessionIDs: Set<String> = []
    /// Session whose chat history load is currently in flight. The composer
    /// shows the loading line while this is non-nil (mirrors
    /// `MessageStore.loadingSessionID`).
    package var loadingChatSessionID: String? = nil
    /// Sessions with a context-assembly run in flight (C1). The composer line
    /// and the send guard read the SELECTED session's entry only, so a run in
    /// one chat never paints or blocks another chat.
    package var contextCompilingSessionIDs: Set<String> = []
    /// Current stage line per session (C1).
    package var contextPreparationStages: [String: String] = [:]
    /// Complete context-assembly journal per session (C1). The composer status
    /// line is a spoiler over the selected chat's journal.
    package var contextAssemblyLogs: [String: ContextAssemblyLogLogic.Log] = [:]
    /// Compaction that follows a model switch into a smaller context window.
    /// The chat compacts before it continues; the user can stop the
    /// compaction, roll it back, or pick a model with a larger window
    /// (user directive 2026-11-08).
    package var modelSwitchCompactionNotice: ModelSwitchCompactionNotice? = nil
    /// Кнопка «все инструменты на этот ход» (книга, п. 2.3): без сужения классификатором.
    package var forceAllToolsForTurn: Bool = false
    /// Execution steps per chat (C2). The header badge and the right panel
    /// read the SELECTED chat's steps, so a plan from chat A never appears in
    /// chat B.
    package var stepsBySessionID: [String: [TaskStep]] = [:]

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: значения задаёт `AppState` и его расширения.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var isStreaming: Bool {
        get { generation.isStreaming }
        set { generation.isStreaming = newValue }
    }
    package var isLoading: Bool {
        get { generation.isLoading }
        set { generation.isLoading = newValue }
    }
    package var streamingSessionIDs: Set<String> {
        get { generation.streamingSessionIDs }
        set { generation.streamingSessionIDs = newValue }
    }
    package var loadingChatSessionID: String? {
        get { generation.loadingChatSessionID }
        set { generation.loadingChatSessionID = newValue }
    }
    package var contextCompilingSessionIDs: Set<String> {
        get { generation.contextCompilingSessionIDs }
        set { generation.contextCompilingSessionIDs = newValue }
    }
    package var contextPreparationStages: [String: String] {
        get { generation.contextPreparationStages }
        set { generation.contextPreparationStages = newValue }
    }
    package var contextAssemblyLogs: [String: ContextAssemblyLogLogic.Log] {
        get { generation.contextAssemblyLogs }
        set { generation.contextAssemblyLogs = newValue }
    }
    package var modelSwitchCompactionNotice: ModelSwitchCompactionNotice? {
        get { generation.modelSwitchCompactionNotice }
        set { generation.modelSwitchCompactionNotice = newValue }
    }
    package var forceAllToolsForTurn: Bool {
        get { generation.forceAllToolsForTurn }
        set { generation.forceAllToolsForTurn = newValue }
    }
    package var stepsBySessionID: [String: [TaskStep]] {
        get { generation.stepsBySessionID }
        set { generation.stepsBySessionID = newValue }
    }
}
