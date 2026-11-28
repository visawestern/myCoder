import Foundation

/// Which provider and model a chat opens with.
enum SessionModelSelectionLogic {
    struct Selection: Equatable {
        let providerID: String
        let modelID: String
    }

    /// A chat keeps its own model. When it has none yet, the last selection
    /// the user made (kept outside any chat) is used instead.
    static func resolve(
        sessionProviderID: String?,
        sessionModelID: String?,
        preferredProviderID: String?,
        preferredModelID: String?
    ) -> Selection {
        let sessionProvider = trimmed(sessionProviderID)
        if !sessionProvider.isEmpty {
            return Selection(providerID: sessionProvider, modelID: trimmed(sessionModelID))
        }
        return Selection(
            providerID: trimmed(preferredProviderID),
            modelID: trimmed(preferredModelID)
        )
    }

    /// A stored model is applied only when the provider still offers it.
    static func applyableModel(
        _ modelID: String,
        availableModels: [String]
    ) -> String? {
        let model = trimmed(modelID)
        guard !model.isEmpty else { return nil }
        return availableModels.contains(model) ? model : nil
    }

    /// Какую модель чата восстановить при его открытии.
    ///
    /// - Input: сохранённая модель чата и список моделей текущего провайдера.
    /// - Output: модель для применения или nil (оставить то, что выбрал провайдер).
    /// - What: пустой список означает «ещё не загружен» (сервер не подключён),
    ///   а не «модели нет» — тогда модель чата сохраняется, иначе её затёр бы
    ///   откат провайдера на пустую модель. Загруженный список проверяется
    ///   как в `applyableModel`.
    /// - Dependencies: нет (чистая функция).
    static func modelToRestore(_ modelID: String, availableModels: [String]) -> String? {
        let model = trimmed(modelID)
        guard !model.isEmpty else { return nil }
        if availableModels.isEmpty { return model }
        return availableModels.contains(model) ? model : nil
    }

    /// Обрезает пробелы и переводы строк.
    ///
    /// - Input: `value` — строка или nil.
    /// - Output: обрезанная строка (пустая для nil).
    /// - What: nil приводится к пустой строке.
    /// - Dependencies: нет.
    private static func trimmed(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
