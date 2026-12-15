import Foundation

import MyCoderCore
import MyCoderStorage
package struct AppConfigurationBackupBundle: Codable, Equatable {
    package let schemaVersion: Int
    package let exportedAt: Date
    package let registryJSON: Data
    package let settingsJSON: Data

    package init(schemaVersion: Int, exportedAt: Date, registryJSON: Data, settingsJSON: Data) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.registryJSON = registryJSON
        self.settingsJSON = settingsJSON
    }
}

package enum AppConfigurationBackupLogic {
    package static let currentSchemaVersion = 1

    package static func encode(
        registryJSON: Data,
        settingsJSON: Data,
        exportedAt: Date = Date()
    ) -> Data? {
        let bundle = AppConfigurationBackupBundle(
            schemaVersion: currentSchemaVersion,
            exportedAt: exportedAt,
            registryJSON: registryJSON,
            settingsJSON: settingsJSON
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(bundle)
    }

    package static func decode(data: Data) -> AppConfigurationBackupBundle? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let bundle = try? decoder.decode(AppConfigurationBackupBundle.self, from: data),
              bundle.schemaVersion == currentSchemaVersion else { return nil }
        return bundle
    }
}
