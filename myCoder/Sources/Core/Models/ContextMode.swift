import Foundation

/// Три режима контекста (директива владельца 2026-12-05).
///
/// Режимы НЕ смешаны с Build/Plan/Compose: те описывают манеру работы агента,
/// эти — что происходит с контекстом и кто управляет ходом. Режим влияет и на
/// harness: точечный и оркестратор дают внутренней модели выбирать сущности и
/// инструкции хода (`localPlan`), обычный обходится детерминированным
/// каталогом.
///
/// 1. `normal` — сообщение уходит как есть, сбор контекста не ведётся;
///    остаётся только автосжатие при переполнении окна модели.
/// 2. `pointContext` — точечный контекст, и его собирает внутренняя модель.
///    Это НЕ отдельный переключатель «планировщик»: режим сам включает
///    внутреннюю модель, поэтому без неё он не работает.
/// 3. `orchestrator` — внутренняя модель оркестрирует ход: собирает контекст
///    и после каждого ответа внешней модели разбирает его как адвокат
///    дьявола, придираясь к мелочам, но НЕ предлагая готовых решений.
package enum ContextMode: String, CaseIterable, Codable, Sendable {
    case normal
    case pointContext
    case orchestrator

    /// Ключ UserDefaults, где хранится выбранный режим.
    package static let storageKey = "com.mycoder.contextMode"
}

/// Чистые правила режимов: доступность, отображение на конвейер, миграция.
package enum ContextModeLogic {

    /// - Input: режим.
    /// - Output: true, если нужна назначенная внутренняя модель.
    /// - What: обычный режим модели не требует; два других собирает именно она.
    /// - Dependencies: `ContextMode`.
    package static func requiresInternalModel(_ mode: ContextMode) -> Bool {
        mode != .normal
    }

    /// - Input: режим.
    /// - Output: true, когда перед отправкой собирается точечный контекст.
    /// - What: в обычном режиме сбор не ведётся вовсе.
    /// - Dependencies: `ContextMode`.
    package static func collectsPointContext(_ mode: ContextMode) -> Bool {
        mode != .normal
    }

    /// - Input: режим.
    /// - Output: true, когда сущности и инструкции хода выбирает внутренняя
    ///   модель (локальный планировщик), а не только детерминированный индекс.
    /// - What: точечный режим включает внутреннюю модель сам, отдельного
    ///   переключателя планировщика больше нет.
    /// - Dependencies: `ContextMode`.
    package static func usesInternalPlanner(_ mode: ContextMode) -> Bool {
        mode != .normal
    }

    /// - Input: режим.
    /// - Output: true, когда после ответа внешней модели внутренняя модель
    ///   делает разбор «адвоката дьявола» и возвращает разбор в работу.
    /// - What: отличие оркестратора от точечного режима.
    /// - Dependencies: `ContextMode`.
    package static func runsDevilsAdvocate(_ mode: ContextMode) -> Bool {
        mode == .orchestrator
    }

    /// - Input: `selected` — выбранный режим; `hasInternalModel` — назначена
    ///   ли внутренняя модель.
    /// - Output: режим, который реально будет применён.
    /// - What: без внутренней модели точечный и оркестратор не работают:
    ///   собирать контекст некому, поэтому ход честно идёт как обычный, а UI
    ///   требует назначить модель. Сам выбор пользователя при этом не
    ///   перезаписывается.
    /// - Dependencies: `requiresInternalModel`.
    package static func effectiveMode(selected: ContextMode, hasInternalModel: Bool) -> ContextMode {
        if requiresInternalModel(selected) && !hasInternalModel { return .normal }
        return selected
    }

    /// - Input: `selected` — режим, который просит пользователь;
    ///   `hasInternalModel` — назначена ли внутренняя модель.
    /// - Output: true, если выбор разрешён.
    /// - What: выбрать режим, которому нечем работать, нельзя — вместо тихой
    ///   деградации пользователь сначала назначает модель.
    /// - Dependencies: `requiresInternalModel`.
    package static func canSelect(_ selected: ContextMode, hasInternalModel: Bool) -> Bool {
        !requiresInternalModel(selected) || hasInternalModel
    }

    /// - Input: `stored` — сохранённый rawValue режима (nil у старых
    ///   установок); `legacyPointContext` — прежний переключатель точечного
    ///   контекста.
    /// - Output: ВЫБРАННЫЙ режим для этой установки (не effective).
    /// - What: сохранённый режим возвращается как есть; выбор пользователя
    ///   не перезаписывается отсутствием модели — ход при этом идёт через
    ///   `effectiveMode`. Миграция: точечный контекст был включён →
    ///   точечный режим (он сам включает внутреннюю модель и планировщик),
    ///   выключен → обычный. Прежний отдельный флаг планировщика в режиме
    ///   больше не участвует.
    /// - Dependencies: `ContextMode`.
    package static func migrated(stored: String?,
                         legacyPointContext: Bool) -> ContextMode {
        if let stored, let mode = ContextMode(rawValue: stored) {
            return mode
        }
        return legacyPointContext ? .pointContext : .normal
    }

    /// Режим выбранного чата: сохранённый в сессии — в приоритете.
    ///
    /// - Input: `sessionRaw` — rawValue из объекта выбранной сессии;
    ///   `loadedRaw` — rawValue из свежезагруженного списка сессий (тот же
    ///   id); `stored` — глобальный дефолт; `legacyPointContext` — legacy-флаг.
    /// - Output: режим, который применит `applyContextModeForSelectedSession`.
    /// - What: выбранная сессия могла быть stale-копией без raw (восстановление
    ///   при запуске до загрузки списка) — тогда берём raw из загруженной
    ///   копии того же id, и только потом глобальную миграцию. Битый raw
    ///   игнорируется на каждой ступени.
    /// - Dependencies: `migrated`.
    package static func resolved(sessionRaw: String?, loadedRaw: String?,
                         stored: String?, legacyPointContext: Bool) -> ContextMode {
        if let sessionRaw, let mode = ContextMode(rawValue: sessionRaw) {
            return mode
        }
        if let loadedRaw, let mode = ContextMode(rawValue: loadedRaw) {
            return mode
        }
        return migrated(stored: stored, legacyPointContext: legacyPointContext)
    }
}
