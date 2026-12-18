import Foundation
import MyCoderCore

/// Чистая логика ленивой загрузки результатов тулов. Отвечает за три
/// вопроса: какие шаги нужно догрузить, как подмешать загруженные
/// результаты в список шагов и в каком состоянии находится каждый шаг
/// (загружен / ожидает загрузки / недоступен). Не зависит от БД и UI —
/// переносима и тестируема отдельно.
package enum ToolCallRequestLogic {
    /// Ключ хранилища для шага: callID, если он есть, иначе id шага.
    /// Именно по этому ключу результат лежит в `ToolResultStore` и БД.
    ///
    /// Вход: `step`.
    /// Выход: строка-ключ.
    /// Зависимости: нет (чистая функция).
    /// - Input: `step` — ToolCallInspectorStep
    /// - Output: String
    /// - What: Ключ хранилища для шага: callID, если он есть, иначе id шага. Именно по этому ключу результат лежит в `ToolResultStore` и БД.
    /// - Dependencies: `ToolCallInspectorStep`
    package static func storageKey(for step: ToolCallInspectorStep) -> String {
        if let callID = step.callID, !callID.isEmpty { return callID }
        return step.id
    }

    /// CallID/ключи шагов, у которых результат существует в хранилище, но
    /// ещё не загружен в память, — ровно их нужно запросить одной пачкой.
    ///
    /// Вход: `steps` — шаги вызовов инструментов.
    /// Выход: массив ключей в порядке появления шагов.
    /// Зависимости: нет (чистая функция).
    /// - Input: `steps` — [ToolCallInspectorStep]
    /// - Output: [String]
    /// - What: CallID/ключи шагов, у которых результат существует в хранилище, но ещё не загружен в память, — ровно их нужно запросить одной пачкой.
    /// - Dependencies: `ToolCallInspectorStep`
    package static func keysToLoad(_ steps: [ToolCallInspectorStep]) -> [String] {
        steps.filter { $0.result == nil && $0.hasStoredResult }.map(storageKey)
    }

    /// Подмешать загруженные результаты в список шагов. Шаги, у которых
    /// результат уже в памяти, не перетираются; отсутствующие в
    /// `results` ключи пропускаются (шаг остаётся как был).
    ///
    /// Вход: `results` — словарь «ключ хранилища → текст результата»;
    /// `steps` — исходные шаги.
    /// Выход: новые шаги с заполненными `result`.
    /// Зависимости: нет (чистая функция).
    /// - Input: `results` — [String: String], `steps` — [ToolCallInspectorStep]
    /// - Output: [ToolCallInspectorStep]
    /// - What: Подмешать загруженные результаты в список шагов. Шаги, у которых результат уже в памяти, не перетираются; отсутствующие в `results` ключи пропускаются (шаг остаётся как был).
    /// - Dependencies: `ToolCallInspectorStep`
    package static func merge(
        results: [String: String],
        into steps: [ToolCallInspectorStep]
    ) -> [ToolCallInspectorStep] {
        steps.map { step in
            guard step.result == nil, let value = results[storageKey(for: step)] else { return step }
            return ToolCallInspectorStep(
                id: step.id,
                name: step.name,
                args: step.args,
                result: value,
                callID: step.callID,
                hasStoredResult: step.hasStoredResult
            )
        }
    }

    /// Итоговый текст результата шага для отображения: сначала уже
    /// загруженный `result`, затем подгруженный из `results`.
    ///
    /// Вход: `step` — шаг; `results` — подгруженные результаты.
    /// Выход: текст результата или nil, если нигде нет.
    /// Зависимости: нет (чистая функция).
    /// - Input: `step` — ToolCallInspectorStep, `results` — [String: String]
    /// - Output: String?
    /// - What: Итоговый текст результата шага для отображения: сначала уже загруженный `result`, затем подгруженный из `results`.
    /// - Dependencies: `ToolCallInspectorStep`, `ToolProtocolStripping.containsSpecialTokenProtocol`, `ToolProtocolStripping.removeSpecialTokenBlocks`
    package static func displayResult(
        for step: ToolCallInspectorStep,
        results: [String: String]
    ) -> String? {
        let raw = step.result ?? results[storageKey(for: step)]
        // Служебные токены протокола вызова не должны попадать в результат:
        // модель иногда возвращает вызов текстом (owner report 2026-12-03).
        guard let raw, ToolProtocolStripping.containsSpecialTokenProtocol(raw) else { return raw }
        return ToolProtocolStripping.removeSpecialTokenBlocks(raw)
    }

    /// Шаг ожидает загрузки: результат существует в хранилище
    /// (`hasStoredResult`), но ни в `result`, ни в `results` его ещё нет.
    ///
    /// Вход: `step`, `results`.
    /// Выход: true — нужно показать состояние загрузки.
    /// Зависимости: нет (чистая функция).
    /// - Input: `step` — ToolCallInspectorStep, `results` — [String: String]
    /// - Output: Bool
    /// - What: Шаг ожидает загрузки: результат существует в хранилище (`hasStoredResult`), но ни в `result`, ни в `results` его ещё нет.
    /// - Dependencies: `ToolCallInspectorStep`
    package static func isPending(
        _ step: ToolCallInspectorStep,
        results: [String: String]
    ) -> Bool {
        step.result == nil && results[storageKey(for: step)] == nil && step.hasStoredResult
    }

    /// Результат недоступен: его нет ни в памяти, ни в хранилище.
    ///
    /// Вход: `step`, `results`.
    /// Выход: true — показываем честное «результат недоступен».
    /// Зависимости: нет (чистая функция).
    /// - Input: `step` — ToolCallInspectorStep, `results` — [String: String]
    /// - Output: Bool
    /// - What: Результат недоступен: его нет ни в памяти, ни в хранилище.
    /// - Dependencies: `ToolCallInspectorStep`
    package static func isUnavailable(
        _ step: ToolCallInspectorStep,
        results: [String: String]
    ) -> Bool {
        step.result == nil && results[storageKey(for: step)] == nil && !step.hasStoredResult
    }
}
