import Foundation

import MyCoderCore
import MyCoderStorage
package enum SkillUninstallPolicy {
    /// - Input: `skillName`.
    /// - Output: заголовок подтверждения удаления.
    /// - What: подставляет имя навыка в «Uninstall …?».
    /// - Dependencies: нет.
    package static func confirmationTitle(for skillName: String) -> String {
        "Uninstall \(skillName)?"
    }

    /// - Input: `skillName`.
    /// - Output: текст подтверждения с предупреждением о необратимости.
    /// - What: объясняет, что удалятся каталог и запись реестра.
    /// - Dependencies: нет.
    package static func confirmationMessage(for skillName: String) -> String {
        "This removes \"\(skillName)\" from the installed skills directory and registry. This cannot be undone."
    }
}
