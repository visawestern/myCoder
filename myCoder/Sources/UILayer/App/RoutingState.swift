import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Маршрутизация моделей по ролям: настройка, область (чат или проект), журнал выполненного маршрута.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class RoutingState {
    /// M1 model router: active routing configuration for the current
    /// project/chat. Loaded from `ModelRoutingStore` whenever the project or
    /// the open chat changes; assignments survive switching back to single
    /// mode (they are kept as an inactive configuration).
    package var modelRoutingConfiguration: ModelRoutingConfiguration = ModelRoutingConfiguration()
    /// Whether the routing editor edits a chat override (true) or the project
    /// default (false).
    package var modelRoutingScopeIsChat: Bool = false
    /// Actually executed route nodes of the open chat — the panel only ever
    /// shows real runs, never promised ones. Mutated only through the routing
    /// APIs in `AppState+Routing.swift` (the setter must stay reachable from
    /// that extension file, so it is internal, not private(set)).
    package var modelRouteJournal: [TurnRouteJournalEntry] = []
    /// Bumped on every routing save so the composer label re-renders.
    package var modelRoutingRevision: Int = 0

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: значения задаёт `AppState` и его расширения.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var modelRoutingConfiguration: ModelRoutingConfiguration {
        get { routing.modelRoutingConfiguration }
        set { routing.modelRoutingConfiguration = newValue }
    }
    package var modelRoutingScopeIsChat: Bool {
        get { routing.modelRoutingScopeIsChat }
        set { routing.modelRoutingScopeIsChat = newValue }
    }
    package var modelRouteJournal: [TurnRouteJournalEntry] {
        get { routing.modelRouteJournal }
        set { routing.modelRouteJournal = newValue }
    }
    package var modelRoutingRevision: Int {
        get { routing.modelRoutingRevision }
        set { routing.modelRoutingRevision = newValue }
    }
}
