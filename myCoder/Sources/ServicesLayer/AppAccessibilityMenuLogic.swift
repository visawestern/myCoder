import AppKit
import ApplicationServices

import MyCoderCore
import MyCoderStorage
/// Пункты открытого меню (контекстного после правого клика или выпадающего)
/// живут в AX-дереве ПРИЛОЖЕНИЯ, а не окна. Здесь только чистый выбор над
/// уже собранными `AppAccessibilityMatcher.Entry`; AX-обход делает мост.
package enum AppAccessibilityMenuLogic {

    /// - Input: все элементы обхода AX-приложения.
    /// - Output: только пункты меню (`AXMenuItem`) в порядке обхода.
    /// - What: отсекает контейнеры `AXMenu`, кнопки окон и прочие роли.
    /// - Dependencies: нет.
    package static func items(in entries: [AppAccessibilityMatcher.Entry]) -> [AppAccessibilityMatcher.Entry] {
        entries.filter { $0.role == "AXMenuItem" }
    }

    /// - Input: все элементы обхода AX-приложения.
    /// - Output: пункты РЕАЛЬНО открытого меню: `AXMenuItem` с ненулевым кадром.
    /// - What: закрытые меню тоже лежат в AX-дереве, но их пункты имеют
    ///   нулевой кадр; фильтр не даёт `ui.menuClick` нажать скрытый пункт.
    /// - Dependencies: нет.
    package static func visibleItems(in entries: [AppAccessibilityMatcher.Entry]) -> [AppAccessibilityMatcher.Entry] {
        items(in: entries).filter { entry in
            guard let frame = entry.frame else { return false }
            return frame.width > 0 && frame.height > 0
        }
    }

    /// - Input: параметры `ui.menuClick` и пункты открытого меню.
    /// - Output: выбранный пункт или nil.
    /// - What: те же правила, что у `ui.click`; `index` — позиция в списке
    ///   пунктов меню, а не в полном AX-дереве приложения.
    /// - Dependencies: `AppAccessibilityMatcher.match`.
    package static func match(params: [String: Any],
                      items: [AppAccessibilityMatcher.Entry]) -> AppAccessibilityMatcher.Entry? {
        AppAccessibilityMatcher.match(params: params, entries: items)
    }
}
