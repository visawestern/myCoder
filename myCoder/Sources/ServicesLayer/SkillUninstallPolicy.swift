import Foundation

import MyCoderCore
import MyCoderStorage
package enum SkillUninstallPolicy {
    package static func confirmationTitle(for skillName: String) -> String {
        "Uninstall \(skillName)?"
    }

    package static func confirmationMessage(for skillName: String) -> String {
        "This removes \"\(skillName)\" from the installed skills directory and registry. This cannot be undone."
    }
}
