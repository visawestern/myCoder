import Foundation

import MyCoderCore
import MyCoderStorage
package enum LocalModelSelectionLogic {
    /// - Input: модель, выбранный и активный провайдеры, выбранная модель.
    /// - Output: true, если модель выбрана у активного провайдера.
    /// - What: сравнивает провайдера и модель.
    /// - Dependencies: нет.
    package static func isSelected(
        _ model: String,
        selectedProviderID: String,
        activeProviderID: String,
        selectedModel: String?
    ) -> Bool {
        selectedProviderID == activeProviderID && selectedModel == model
    }

    /// - Input: нажатая модель, каталог, текущая модель.
    /// - Output: нажатая модель, если она есть в каталоге, иначе текущая.
    /// - What: защищает от выбора несуществующей модели.
    /// - Dependencies: нет.
    package static func modelAfterTap(
        _ model: String,
        catalog: [String],
        current: String?
    ) -> String? {
        catalog.contains(model) ? model : current
    }

    /// - Input: активный и нажатый провайдеры.
    /// - Output: true, если они различаются.
    /// - What: решает, переключать ли провайдера.
    /// - Dependencies: нет.
    package static func shouldSwitchProvider(activeProviderID: String, tappedProviderID: String) -> Bool {
        activeProviderID != tappedProviderID
    }
}
