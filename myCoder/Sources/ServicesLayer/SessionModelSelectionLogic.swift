import Foundation

import MyCoderCore
import MyCoderStorage
/// Which provider and model a chat opens with.
package enum SessionModelSelectionLogic {
    package struct Selection: Equatable {
        package let providerID: String
        package let modelID: String

        package init(providerID: String, modelID: String) {
            self.providerID = providerID
            self.modelID = modelID
        }
    }

    /// A chat keeps its own model. When it has none yet, the last selection
    /// the user made (kept outside any chat) is used instead.
    /// - Input: `sessionProviderID` — String?, `sessionModelID` — String?, `preferredProviderID` — String?, `preferredModelID` — String?
    /// - Output: Selection
    /// - What: A chat keeps its own model. When it has none yet, the last selection the user made (kept outside any chat) is used instead.
    /// - Dependencies: `Selection`
    package static func resolve(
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
    /// - Input: `modelID` — String, `availableModels` — [String]
    /// - Output: String?
    /// - What: A stored model is applied only when the provider still offers it.
    /// - Dependencies: нет
    package static func applyableModel(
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
    package static func modelToRestore(_ modelID: String, availableModels: [String]) -> String? {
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
