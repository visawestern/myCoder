import Foundation

import MyCoderCore
import MyCoderStorage
package enum AppConfigurationTransferLogic {
    package enum Operation: Equatable {
        case export
        case `import`
    }

    package enum Outcome: Equatable {
        case success
        case failure
    }

    package struct Notice: Equatable, Identifiable {
        package let outcome: Outcome
        package let title: String
        package let message: String

        package var id: String { "\(title)|\(message)" }
    }

    package static let importRequiresConfirmation = true

    /// - Input: `operation` — экспорт/импорт; `succeeded` — итог.
    /// - Output: уведомление с заголовком и текстом для UI.
    /// - What: выбирает сообщение об успехе или ошибке по операции.
    /// - Dependencies: `Operation`, `Notice`.
    package static func notice(operation: Operation, succeeded: Bool) -> Notice {
        switch (operation, succeeded) {
        case (.export, true):
            return Notice(
                outcome: .success,
                title: "Configuration exported",
                message: "Your registry and settings were exported successfully."
            )
        case (.export, false):
            return Notice(
                outcome: .failure,
                title: "Configuration export failed",
                message: "myCoder could not write the configuration bundle. Check the selected location and try again."
            )
        case (.import, true):
            return Notice(
                outcome: .success,
                title: "Configuration imported",
                message: "Your registry and settings were imported successfully."
            )
        case (.import, false):
            return Notice(
                outcome: .failure,
                title: "Configuration import failed",
                message: "The bundle was rejected or could not be saved. Your current configuration was not refreshed."
            )
        }
    }
}
