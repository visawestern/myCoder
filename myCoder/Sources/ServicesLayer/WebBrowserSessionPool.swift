import Foundation

import MyCoderCore
import MyCoderStorage
/// Stable identity for one hidden browser conversation. The same provider can
/// have independent browser pages for different projects and chats while
/// sharing the vendor cookie store.
package struct WebBrowserInstanceKey: Codable, Equatable, Hashable, Sendable {
    package let projectID: String
    package let chatID: String
    package let providerID: String
    package let activeSessionID: String

    package init(projectID: String, chatID: String, providerID: String, activeSessionID: String = "default") {
        self.projectID = projectID
        self.chatID = chatID
        self.providerID = providerID
        self.activeSessionID = activeSessionID
    }

    package var storageKey: String {
        [projectID, chatID, providerID, activeSessionID]
            .map { $0.isEmpty ? "-" : $0 }
            .joined(separator: "::")
    }
}

/// Audit record for a browser-driven action. This is intentionally plain Codable
/// so it can be persisted and inspected without importing WebKit or SwiftUI.
package struct WebBrowserActionRecord: Codable, Equatable, Identifiable, Sendable {
    package let id: String
    package let timestamp: Date
    package let action: String
    package let projectID: String
    package let chatID: String
    package let providerID: String
    package let providerName: String
    package let modelID: String
    package let effort: WebEffort?
    package let remoteChatID: String?
    package let detail: String?

    package init(id: String = UUID().uuidString,
         timestamp: Date = Date(),
         action: String,
         projectID: String,
         chatID: String,
         providerID: String,
         providerName: String,
         modelID: String,
         effort: WebEffort?,
         remoteChatID: String? = nil,
         detail: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.projectID = projectID
        self.chatID = chatID
        self.providerID = providerID
        self.providerName = providerName
        self.modelID = modelID
        self.effort = effort
        self.remoteChatID = remoteChatID
        self.detail = detail
    }
}

package enum WebBrowserActionJournal {
    package static let storageKey = "com.mycoder.webBrowserActionJournal"
    package static let maxRecords = 500

    /// - Input: `defaults`.
    /// - Output: сохранённые записи действий или пустой массив.
    /// - What: декодирует JSON по ключу хранилища, молча отдавая пусто.
    /// - Dependencies: `storageKey`, `JSONDecoder`, `WebBrowserActionRecord`.
    package static func load(defaults: UserDefaults = .standard) -> [WebBrowserActionRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let records = try? JSONDecoder().decode([WebBrowserActionRecord].self, from: data) else {
            return []
        }
        return records
    }

    /// - Input: `record`; `defaults`.
    /// - Output: обновлённый список записей.
    /// - What: добавляет запись и обрезает хвост до `maxRecords`.
    /// - Dependencies: `load`, `maxRecords`.
    package static func append(_ record: WebBrowserActionRecord,
                       defaults: UserDefaults = .standard) -> [WebBrowserActionRecord] {
        var records = load(defaults: defaults)
        records.append(record)
        if records.count > maxRecords {
            records.removeFirst(records.count - maxRecords)
        }
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: storageKey)
        }
        return records
    }
}
