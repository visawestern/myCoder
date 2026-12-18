import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure classification for the stuck-I-beam cursor fix. AppKit exposes
/// SwiftUI buttons through accessibility roles/actions rather than NSButton,
/// so both signals are checked.
package enum CursorHitLogic {
    /// - Input: `role` — AX-роль элемента; `actionNames` — доступные AX-действия.
    /// - Output: true, если элемент — интерактивный контрол.
    /// - What: считает действие по роли кнопки/ссылки/меню или по AXPress/AXShowMenu.
    /// - Dependencies: нет.
    package static func isAction(role: String?, actionNames: [String]) -> Bool {
        if let role {
            switch role {
            case "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton":
                return true
            default:
                break
            }
        }
        return actionNames.contains("AXPress") || actionNames.contains("AXShowMenu")
    }
}
